-- A TOML document edited by splicing its text. Each mutation becomes one or
-- more replacements of byte ranges recorded by the parser; the text is parsed
-- again after each one, so the tree always matches the text. Untouched bytes
-- (comments, spacing, quoting, number and date spellings, CRLF) never change.
local parser = require("alter_toml.parser")
local serializer = require("alter_toml.serializer")
local errors = require("alter.errors")
local mutation_mod = require("alter.mutation")

local TomlDocument = {}
TomlDocument.__index = TomlDocument

local EMPTY_ARRAY_MT = { __alter_array = true }
local function empty_array() return setmetatable({}, EMPTY_ARRAY_MT) end

local function kind_of(node)
    if node == nil then return "none" end
    return node.kind
end

local function to_lua(node)
    if node.kind == "object" then
        local out = {}
        for _, k in ipairs(node.order) do out[k] = to_lua(node.children[k]) end
        return out
    elseif node.aot then
        local out = {}
        for i, item in ipairs(node.items) do out[i] = to_lua(item) end
        return out
    elseif node.kind == "array" then
        local out = {}
        for i, el in ipairs(node.elements) do out[i] = to_lua(el) end
        return out
    end
    return node.value
end

local function child_of(node, seg)
    if node == nil then return nil end
    if node.kind == "object" then
        return type(seg) == "string" and node.children[seg] or nil
    elseif node.aot then
        return type(seg) == "number" and node.items[seg] or nil
    elseif node.kind == "array" then
        return type(seg) == "number" and node.elements[seg] or nil
    end
    return nil
end

function TomlDocument.new(parsed)
    return setmetatable({ _doc = parsed }, TomlDocument)
end

function TomlDocument:resolve(path)
    local node = self._doc.root
    for _, seg in ipairs(path) do
        node = child_of(node, seg)
        if node == nil then return nil end
    end
    return node
end

function TomlDocument:kind_at(path)
    return kind_of(self:resolve(path))
end

function TomlDocument:value_at(path)
    local node = self:resolve(path)
    if node == nil then return nil end
    return to_lua(node)
end

function TomlDocument:render()
    return self._doc.src
end

function TomlDocument:clone()
    return TomlDocument.new(parser.parse(self._doc.src))
end

-- Text edits ------------------------------------------------------------------

-- Applies non-overlapping replacements { start, finish, text } (finish
-- exclusive) and re-parses.
function TomlDocument:_splice(edits)
    table.sort(edits, function(a, b) return a[1] > b[1] end)
    local src = self._doc.src
    for _, e in ipairs(edits) do
        src = src:sub(1, e[1] - 1) .. e[3] .. src:sub(e[2])
    end
    local ok, parsed = pcall(parser.parse, src)
    if not ok then
        local msg = type(parsed) == "table" and parsed.message or tostring(parsed)
        return nil, errors.error("internal_error", "TOML edit produced invalid text: " .. msg)
    end
    self._doc = parsed
    return true
end

function TomlDocument:_nl()
    return self._doc.newline
end

-- Text to put before an insertion at `pos` so it starts on its own line.
function TomlDocument:_line_break_before(pos)
    local src = self._doc.src
    if pos > 1 and src:sub(pos - 1, pos - 1) ~= "\n" then return self:_nl() end
    return ""
end

-- Walks `path`, returning the deepest existing node, its index, and the
-- path prefix to it. A scalar in the way is a conflict.
function TomlDocument:_deepest(path)
    local node = self._doc.root
    local nodes = { [0] = node }
    for i, seg in ipairs(path) do
        local child = child_of(node, seg)
        if child == nil then
            if node.kind ~= "object" and not (node.kind == "array" and type(seg) == "number") then
                local sub = {}
                for j = 1, i - 1 do sub[j] = path[j] end
                return nil, errors.conflict(sub, "object", node.kind)
            end
            return node, i - 1, nodes
        end
        node = child
        nodes[i] = node
    end
    return node, #path, nodes
end

-- The kv value node a path runs through, if any (for edits inside values).
local function owning_value(nodes, depth)
    for i = 0, depth do
        local n = nodes[i]
        if n and n.stmt then return n, i end
    end
    return nil
end

local function slice(path, from, to)
    local out = {}
    for i = from, to do out[#out + 1] = path[i] end
    return out
end

-- Generic Lua-side mutation, used to re-render an inline value.
local function lua_apply(value, rel, mutation)
    if #rel == 0 then
        return nil, "cannot apply at the value root"
    end
    local parent = value
    for i = 1, #rel - 1 do
        local nxt = parent[rel[i]]
        if nxt == nil then
            nxt = {}
            parent[rel[i]] = nxt
        end
        parent = nxt
    end
    local key = rel[#rel]
    local kind = mutation.kind
    local current = parent[key]
    if kind == "set" then
        parent[key] = mutation_mod.clone_value(mutation.value)
    elseif kind == "ensure" then
        if current == nil then parent[key] = mutation_mod.clone_value(mutation.value) end
    elseif kind == "remove" then
        if type(key) == "number" then table.remove(parent, key) else parent[key] = nil end
    elseif kind == "ensure_object" then
        if current == nil then parent[key] = {} end
    elseif kind == "ensure_array" then
        if current == nil then parent[key] = empty_array() end
    elseif kind == "merge" then
        if current == nil then
            current = {}
            parent[key] = current
        end
        local function merge_into(dst, src)
            for k, v in pairs(src) do
                if mutation.deep and type(v) == "table" and type(dst[k]) == "table" and not serializer.is_sequence(v) then
                    merge_into(dst[k], v)
                else
                    dst[k] = mutation_mod.clone_value(v)
                end
            end
        end
        merge_into(current, mutation.value)
    end
    return true
end

-- Re-renders the whole kv value `owner` after applying `mutation` at `rel`.
function TomlDocument:_rerender(owner, rel, mutation)
    local value = to_lua(owner)
    local ok, err = lua_apply(value, rel, mutation)
    if not ok then return nil, errors.error("unsupported_mutation", err, mutation.path) end
    local text
    text, err = serializer.value(value, owner)
    if not text then return nil, errors.error("invalid_value", err, mutation.path) end
    return self:_splice({ { owner.start, owner.finish, text } })
end

-- Inserts `key = text` (rel: key parts relative to table `t`) into a
-- table that has a place in the text.
function TomlDocument:_insert_kv(t, t_path, rel, text)
    local origin = t.origin
    local nl = self:_nl()
    local src = self._doc.src
    if origin.type == "root" or origin.type == "header" then
        local sec = origin.section
        local last = sec.kvs[#sec.kvs]
        if last then
            local line = last.indent .. serializer.key_path(rel) .. " = " .. text .. nl
            return self:_splice({ { last.finish, last.finish, self:_line_break_before(last.finish) .. line } })
        end
        local line = serializer.key_path(rel) .. " = " .. text .. nl
        if origin.type == "header" then
            return self:_splice({ { sec.body, sec.body, self:_line_break_before(sec.body) .. line } })
        end
        -- Root without keys: before the first header and the comment lines
        -- directly above it, or at the end.
        local next_sec = self._doc.sections[2]
        if not next_sec then
            return self:_splice({ { #src + 1, #src + 1, self:_line_break_before(#src + 1) .. line } })
        end
        local pos = next_sec.start
        while pos > 1 do
            local prev_end = pos - 1
            local prev_start = prev_end
            while prev_start > 1 and src:sub(prev_start - 1, prev_start - 1) ~= "\n" do prev_start = prev_start - 1 end
            local prev_line = src:sub(prev_start, prev_end)
            if prev_line:match("^[ \t]*#") then pos = prev_start else break end
        end
        return self:_splice({ { pos, pos, line .. nl } })
    elseif origin.type == "dotted" then
        local last = origin.stmts[#origin.stmts]
        local prefix = serializer.key_path(last.key_parts, 1, origin.prefix)
        local line = last.indent .. prefix .. "." .. serializer.key_path(rel) .. " = " .. text .. nl
        return self:_splice({ { last.finish, last.finish, self:_line_break_before(last.finish) .. line } })
    end
    -- An implicit table (only named by a longer header): give it a header.
    return self:_insert_section(t_path, false, { serializer.key_path(rel) .. " = " .. text })
end

-- Position after the block of the nearest ancestor with a section.
function TomlDocument:_section_anchor(path)
    local node = self._doc.root
    local anchor = #self._doc.src + 1
    for _, seg in ipairs(path) do
        node = child_of(node, seg)
        if node == nil then break end
        if node.aot then
            local last = node.items[#node.items]
            if last then anchor = last.origin.section.block_end end
        elseif node.kind == "object" and node.origin and node.origin.type == "header" then
            anchor = node.origin.section.block_end
        end
    end
    return anchor
end

function TomlDocument:_insert_section(path, aot, lines, anchor)
    local nl = self:_nl()
    local src = self._doc.src
    local pos = anchor or self:_section_anchor(path)
    local before = ""
    if pos > 1 then
        before = self:_line_break_before(pos)
        local prev = src:sub(1, pos - 1) .. before
        if not prev:match("\n[ \t]*\r?\n$") and prev ~= "" then before = before .. nl end
    end
    -- Headers name array-of-tables items implicitly: [a.b] after [[a]] is in
    -- the last item, so only paths through last items can get a header.
    local names = {}
    local node = self._doc.root
    for _, seg in ipairs(path) do
        if type(seg) == "number" then
            if not (node and node.aot and seg == #node.items) then
                return nil, errors.error("unsupported_mutation",
                    "a table header can only reach the last item of an array of tables", path)
            end
        else
            names[#names + 1] = seg
        end
        node = child_of(node, seg)
    end
    local header = aot and ("[[" .. serializer.key_path(names) .. "]]") or ("[" .. serializer.key_path(names) .. "]")
    local out = { header }
    for _, l in ipairs(lines) do out[#out + 1] = l end
    local text = before .. table.concat(out, nl) .. nl
    if pos <= #src then text = text .. nl end
    return self:_splice({ { pos, pos, text } })
end

-- Byte ranges that hold a node (for removal).
local function spans_of(node, out)
    if node.stmt then
        out[#out + 1] = { node.stmt.start, node.stmt.finish }
    elseif node.aot then
        for _, item in ipairs(node.items) do spans_of(item, out) end
    elseif node.kind == "object" then
        local origin = node.origin
        if origin.type == "header" then
            out[#out + 1] = { origin.section.start, origin.section.block_end }
        elseif origin.type == "dotted" then
            for _, stmt in ipairs(origin.stmts) do out[#out + 1] = { stmt.start, stmt.finish } end
        else
            for _, k in ipairs(node.order) do spans_of(node.children[k], out) end
        end
    end
    return out
end

function TomlDocument:_remove_spans(spans)
    table.sort(spans, function(a, b) return a[1] < b[1] end)
    local merged = {}
    for _, s in ipairs(spans) do
        local last = merged[#merged]
        if last and s[1] < last[2] then
            if s[2] > last[2] then last[2] = s[2] end
        else
            merged[#merged + 1] = { s[1], s[2], "" }
        end
    end
    if #merged == 0 then return true end
    return self:_splice(merged)
end

-- Mutations ---------------------------------------------------------------------

function TomlDocument:_set(path, value)
    if #path == 0 then
        return nil, errors.error("unsupported_mutation", "set on the document root is not supported; use merge", path)
    end
    local node, depth, nodes = self:_deepest(path)
    if not node then return nil, depth end
    if depth == #path then
        if mutation_mod.deep_equal(to_lua(node), value) and (node.kind ~= "object" or type(value) == "table") then
            return true
        end
        if node.start then
            local text, err = serializer.value(value, node)
            if not text then return nil, errors.error("invalid_value", err, path) end
            return self:_splice({ { node.start, node.finish, text } })
        end
        -- A table with its own section (or an array of tables): replace it.
        local ok, err = self:_remove(path)
        if not ok then return nil, err end
        return self:_set(path, value)
    end
    local owner, owner_depth = owning_value(nodes, depth)
    if owner then
        local parent = node
        if parent.kind == "array" and not parent.aot and depth == #path - 1 then
            local index = path[#path]
            if index == #parent.elements + 1 then return self:_append_element(parent, value, path) end
            return nil, errors.error("invalid_path", "array index out of range", path)
        end
        return self:_rerender(owner, slice(path, owner_depth + 1, #path), { kind = "set", path = path, value = value })
    end
    if node.kind ~= "object" then
        return nil, errors.conflict(slice(path, 1, depth), "object", kind_of(node))
    end
    local text, err = serializer.value(value)
    if not text then return nil, errors.error("invalid_value", err, path) end
    return self:_insert_kv(node, slice(path, 1, depth), slice(path, depth + 1, #path), text)
end

function TomlDocument:_append_element(array, value, path)
    local text, err = serializer.value(value)
    if not text then return nil, errors.error("invalid_value", err, path) end
    local src = self._doc.src
    local els = array.elements
    if #els == 0 then
        return self:_splice({ { array.start, array.finish, "[" .. text .. "]" } })
    end
    local last = els[#els]
    local between = src:sub(last.finish, array.close - 1)
    local multiline = between:find("\n") ~= nil
    if not multiline then
        return self:_splice({ { last.finish, last.finish, ", " .. text } })
    end
    local line_start = last.start
    while line_start > 1 and src:sub(line_start - 1, line_start - 1) ~= "\n" do line_start = line_start - 1 end
    local indent = src:sub(line_start, last.start - 1)
    if not indent:match("^[ \t]*$") then indent = "  " end
    local line_end = src:find("\n", last.finish, true) + 1
    local comma = between:match("^[ \t]*,") ~= nil
    local edits = { { line_end, line_end, indent .. text .. "," .. self:_nl() } }
    if not comma then edits[#edits + 1] = { last.finish, last.finish, "," } end
    return self:_splice(edits)
end

function TomlDocument:_append(path, value, unique_key, unique)
    local node, depth, nodes = self:_deepest(path)
    if not node then return nil, depth end
    if depth < #path then
        if node.kind ~= "object" and node.kind ~= "array" then
            return nil, errors.conflict(slice(path, 1, depth), "object", kind_of(node))
        end
        return self:_set(path, { value })
    end
    if node.kind ~= "array" then
        return nil, errors.conflict(path, "array", kind_of(node))
    end
    if unique then
        for _, existing in ipairs(to_lua(node)) do
            if unique_key and type(value) == "table" and type(existing) == "table" then
                if existing[unique_key] ~= nil and existing[unique_key] == value[unique_key] then return true end
            elseif mutation_mod.deep_equal(existing, value) then
                return true
            end
        end
    end
    if node.aot then
        if type(value) ~= "table" or serializer.is_sequence(value) then
            return nil, errors.conflict(path, "object", type(value) == "table" and "array" or type(value))
        end
        local keys = {}
        for k in pairs(value) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local lines = {}
        for _, k in ipairs(keys) do
            local text, err = serializer.value(value[k])
            if not text then return nil, errors.error("invalid_value", err, path) end
            lines[#lines + 1] = serializer.key(k) .. " = " .. text
        end
        local last = node.items[#node.items]
        return self:_insert_section(path, true, lines, last and last.origin.section.block_end)
    end
    return self:_append_element(node, value, path)
end

function TomlDocument:_remove(path)
    local node, depth, nodes = self:_deepest(path)
    if not node then return nil, depth end
    if depth < #path or #path == 0 then return true end
    local parent = nodes[depth - 1]
    if parent.kind == "array" and not parent.aot then
        local els = parent.elements
        local i = path[#path]
        local src_edit
        if #els == 1 then
            src_edit = { parent.start, parent.finish, "[]" }
        elseif i < #els then
            src_edit = { els[i].start, els[i + 1].start, "" }
        else
            src_edit = { els[i - 1].finish, els[i].finish, "" }
        end
        return self:_splice({ src_edit })
    end
    if parent.kind == "object" and parent.inline then
        local owner, owner_depth = owning_value(nodes, depth)
        return self:_rerender(owner, slice(path, owner_depth + 1, #path), { kind = "remove", path = path })
    end
    return self:_remove_spans(spans_of(node, {}))
end

function TomlDocument:_ensure_object(path)
    local node, depth, nodes = self:_deepest(path)
    if not node then return nil, depth end
    if depth == #path then
        if node.kind == "object" then return true end
        return nil, errors.conflict(path, "object", kind_of(node))
    end
    if node.kind ~= "object" then
        if node.kind == "array" and not node.aot then
            return self:_set(path, {})
        end
        return nil, errors.conflict(slice(path, 1, depth), "object", kind_of(node))
    end
    local owner = owning_value(nodes, depth)
    if owner or node.inline then
        return self:_set(path, {})
    end
    local origin = node.origin.type
    if origin == "dotted" then
        return self:_insert_kv(node, slice(path, 1, depth), slice(path, depth + 1, #path), "{}")
    end
    -- Keys inside a dotted table cannot get a header; a header is fine
    -- under the root, a header table or an implicit table.
    return self:_insert_section(path, false, {})
end

function TomlDocument:_merge(path, value, deep)
    if type(value) ~= "table" then
        return nil, errors.error("invalid_value", "merge needs a table", path)
    end
    local node = self:resolve(path)
    if node == nil then
        local ok, err = self:_ensure_object(path)
        if not ok then return nil, err end
    elseif node.kind ~= "object" then
        return nil, errors.conflict(path, "object", kind_of(node))
    end
    local keys = {}
    for k in pairs(value) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
        local child_path = slice(path, 1, #path)
        child_path[#child_path + 1] = k
        local v = value[k]
        local ok, err
        local existing = self:resolve(child_path)
        if deep and type(v) == "table" and not serializer.is_sequence(v) and existing and existing.kind == "object" then
            ok, err = self:_merge(child_path, v, true)
        else
            ok, err = self:_set(child_path, v)
        end
        if not ok then return nil, err end
    end
    return true
end

function TomlDocument:apply(mutation)
    local kind, path = mutation.kind, mutation.path
    if kind == "set" then
        return self:_set(path, mutation.value)
    elseif kind == "ensure" then
        if self:resolve(path) ~= nil then return true end
        return self:_set(path, mutation.value)
    elseif kind == "remove" then
        return self:_remove(path)
    elseif kind == "ensure_object" then
        if #path == 0 then return true end
        return self:_ensure_object(path)
    elseif kind == "ensure_array" then
        local node = self:resolve(path)
        if node ~= nil then
            if node.kind == "array" then return true end
            return nil, errors.conflict(path, "array", kind_of(node))
        end
        return self:_set(path, empty_array())
    elseif kind == "merge" then
        return self:_merge(path, mutation.value, mutation.deep)
    elseif kind == "append" then
        return self:_append(path, mutation.value)
    elseif kind == "append_unique" then
        return self:_append(path, mutation.value, mutation.key, true)
    end
    return nil, errors.error("unsupported_mutation", "Unknown mutation kind: " .. tostring(kind), path)
end

return TomlDocument
