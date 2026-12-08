local alter = require("alter")
local errors = require("alter.errors")
local mutation_mod = require("alter.mutation")
local unpack = table.unpack or unpack -- Lua 5.2+ / Lua 5.1 and LuaJIT

---Applies Alter mutations to the lossless tree built by `alter_json.parser`.
---Nodes created here carry no source span, so the serializer writes them in
---the document's style; every container on a mutated path is marked `dirty`
---so it is rebuilt from its recorded gaps while untouched siblings stay
---verbatim.
local mutator = {}

local function key_order(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then
        return ta < tb
    end
    return a < b
end

local function value_to_ast(val)
    if val == nil or val == alter.NULL then
        return { kind = "null", value = alter.NULL }
    end
    local t = type(val)
    if t == "string" then
        return { kind = "string", value = val }
    elseif t == "number" then
        return { kind = "number", value = val }
    elseif t == "boolean" then
        return { kind = "boolean", value = val }
    elseif t == "table" then
        local is_arr = true
        local count = 0
        for k in pairs(val) do
            if k ~= "_is_array" then
                count = count + 1
                if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
                    is_arr = false
                end
            end
        end
        if count > 0 and is_arr then
            local elements = {}
            for i = 1, count do
                elements[i] = value_to_ast(val[i])
            end
            return { kind = "array", elements = elements }
        elseif count == 0 and val._is_array then
            return { kind = "array", elements = {} }
        end
        -- Keys in a stable order, so the same data always gives the same text.
        local keys = {}
        for k in pairs(val) do
            if k ~= "_is_array" then
                keys[#keys + 1] = k
            end
        end
        table.sort(keys, key_order)
        local entries = {}
        for i, k in ipairs(keys) do
            entries[i] = { key = tostring(k), value = value_to_ast(val[k]) }
        end
        return { kind = "object", entries = entries }
    end
    return { kind = "null", value = alter.NULL }
end

local function ast_to_lua_value(node)
    if not node then return nil end
    if node.kind == "string" or node.kind == "number" or node.kind == "boolean" then
        return node.value
    elseif node.kind == "null" then
        return alter.NULL
    elseif node.kind == "array" then
        local res = {}
        for i, el in ipairs(node.elements) do
            res[i] = ast_to_lua_value(el)
        end
        return res
    elseif node.kind == "object" then
        local res = {}
        for _, entry in ipairs(node.entries) do
            res[entry.key] = ast_to_lua_value(entry.value)
        end
        return res
    end
    return nil
end

local function clone_node(node)
    local c = {}
    for k, v in pairs(node) do
        c[k] = v
    end
    if node.elements then
        c.elements = {}
        for i, el in ipairs(node.elements) do
            c.elements[i] = clone_node(el)
        end
    end
    if node.entries then
        c.entries = {}
        for i, entry in ipairs(node.entries) do
            local ce = {}
            for k, v in pairs(entry) do
                ce[k] = v
            end
            ce.value = clone_node(entry.value)
            c.entries[i] = ce
        end
    end
    return c
end

---Clones a parsed document wrapper (the source text is shared).
local function clone_ast(doc)
    local style = {}
    for k, v in pairs(doc.style) do
        style[k] = v
    end
    return {
        root = clone_node(doc.root),
        src = doc.src,
        prefix = doc.prefix,
        suffix = doc.suffix,
        style = style,
        empty = doc.empty,
    }
end

mutator.value_to_ast = value_to_ast
mutator.ast_to_lua_value = ast_to_lua_value
mutator.clone_ast = clone_ast

local function find_entry(obj, key)
    for idx, entry in ipairs(obj.entries) do
        if entry.key == key then
            return entry, idx
        end
    end
end

function mutator.resolve_node(root_node, path)
    local cur = root_node
    for _, seg in ipairs(path or {}) do
        if not cur then return nil end
        if type(seg) == "string" then
            if cur.kind ~= "object" then return nil end
            local entry = find_entry(cur, seg)
            cur = entry and entry.value
        elseif type(seg) == "number" then
            if cur.kind ~= "array" then return nil end
            cur = cur.elements[seg]
        else
            return nil
        end
    end
    return cur
end

---Marks every container from the root along `path` as edited.
local function mark_path(root, path)
    local cur = root
    cur.dirty = true
    for _, seg in ipairs(path) do
        cur = mutator.resolve_node(cur, { seg })
        if not cur then return end
        cur.dirty = true
    end
end

---Whether `value` is what `node` already holds (so the node, and its
---spelling, can stay).
local function holds(node, value)
    if not node then return false end
    local fresh = value_to_ast(value)
    if fresh.kind ~= node.kind then return false end
    return mutation_mod.deep_equal(ast_to_lua_value(node), ast_to_lua_value(fresh))
end

local function new_container(kind)
    if kind == "array" then
        return { kind = "array", elements = {} }
    end
    return { kind = "object", entries = {} }
end

local apply

local function set_child(doc, cur, path, value)
    local last_seg = path[#path]
    if type(last_seg) == "string" then
        if cur.kind ~= "object" then
            return false, errors.conflict(path, "object", cur.kind)
        end
        local entry = find_entry(cur, last_seg)
        if entry then
            if not holds(entry.value, value) then
                entry.value = value_to_ast(value)
            end
        else
            table.insert(cur.entries, { key = last_seg, value = value_to_ast(value) })
        end
        return true
    end
    if cur.kind ~= "array" then
        return false, errors.conflict(path, "array", cur.kind)
    end
    local old = cur.elements[last_seg]
    if old then
        if not holds(old, value) then
            local fresh = value_to_ast(value)
            fresh.lead, fresh.trail = old.lead, old.trail
            cur.elements[last_seg] = fresh
        end
        return true
    end
    if last_seg == #cur.elements + 1 then
        table.insert(cur.elements, value_to_ast(value))
        return true
    end
    return false, errors.error("index_out_of_bounds", "Array index out of bounds: " .. tostring(last_seg), path)
end

---Returns the array at `path`, creating it under an object parent when missing.
local function array_at(cur, path)
    local last_seg = path[#path]
    local target = mutator.resolve_node(cur, { last_seg })
    if not target then
        if type(last_seg) ~= "string" or cur.kind ~= "object" then
            return nil, errors.conflict(path, "object", cur.kind)
        end
        target = new_container("array")
        table.insert(cur.entries, { key = last_seg, value = target })
    end
    if target.kind ~= "array" then
        return nil, errors.conflict(path, "array", target.kind)
    end
    return target
end

local function apply_inner(doc, mut)
    local root_node = doc.root
    local path = mut.path or {}
    local kind = mut.kind

    if #path == 0 then
        if kind == "set" then
            if not holds(root_node, mut.value) then
                doc.root = value_to_ast(mut.value)
            end
            return true
        elseif kind == "ensure_object" or kind == "ensure_array" then
            local want = kind == "ensure_object" and "object" or "array"
            if root_node.kind ~= want then
                return false, errors.conflict(path, want, root_node.kind)
            end
            return true
        elseif kind == "merge" then
            if root_node.kind ~= "object" then
                return false, errors.conflict(path, "object", root_node.kind)
            end
        elseif kind == "append" or kind == "append_unique" then
            if root_node.kind ~= "array" then
                return false, errors.conflict(path, "array", root_node.kind)
            end
        elseif kind == "ensure" then
            return true
        end
    end

    -- Navigate to the parent, creating missing containers.
    local cur = root_node
    for i = 1, #path - 1 do
        local seg = path[i]
        local next_seg = path[i + 1]
        if type(seg) == "string" then
            if cur.kind ~= "object" then
                return false, errors.conflict({ unpack(path, 1, i) }, "object", cur.kind)
            end
            local entry = find_entry(cur, seg)
            if not entry then
                local container = new_container(type(next_seg) == "number" and "array" or "object")
                table.insert(cur.entries, { key = seg, value = container })
                cur = container
            else
                cur = entry.value
            end
        else
            if cur.kind ~= "array" then
                return false, errors.conflict({ unpack(path, 1, i) }, "array", cur.kind)
            end
            local el = cur.elements[seg]
            if not el then
                return false, errors.error("index_out_of_bounds", "Array index out of bounds: " .. tostring(seg), path)
            end
            cur = el
        end
    end

    local last_seg = path[#path]

    if kind == "set" then
        return set_child(doc, cur, path, mut.value)
    elseif kind == "remove" then
        if type(last_seg) == "string" then
            if cur.kind == "object" then
                local _, idx = find_entry(cur, last_seg)
                if idx then table.remove(cur.entries, idx) end
            end
        elseif cur.kind == "array" and cur.elements[last_seg] then
            table.remove(cur.elements, last_seg)
        end
        return true
    elseif kind == "ensure" then
        if #path == 0 or mutator.resolve_node(cur, { last_seg }) then
            return true
        end
        return set_child(doc, cur, path, mut.value)
    elseif kind == "ensure_object" then
        local existing = mutator.resolve_node(cur, { last_seg })
        if not existing then
            return set_child(doc, cur, path, {})
        elseif existing.kind ~= "object" then
            return false, errors.conflict(path, "object", existing.kind)
        end
        return true
    elseif kind == "ensure_array" then
        local _, err = array_at(cur, path)
        if err then return false, err end
        return true
    elseif kind == "merge" then
        local target = #path == 0 and root_node or mutator.resolve_node(cur, { last_seg })
        if not target then
            local ok, err = set_child(doc, cur, path, {})
            if not ok then return false, err end
            target = mutator.resolve_node(cur, { last_seg })
        end
        if target.kind ~= "object" then
            return false, errors.conflict(path, "object", target.kind)
        end
        if type(mut.value) == "table" then
            local keys = {}
            for k in pairs(mut.value) do
                keys[#keys + 1] = k
            end
            table.sort(keys, key_order)
            for _, k in ipairs(keys) do
                local v = mut.value[k]
                local sub_path = { unpack(path) }
                sub_path[#sub_path + 1] = tostring(k)
                local child = mutator.resolve_node(target, { tostring(k) })
                local sub_kind = "set"
                if mut.deep and type(v) == "table" and child and child.kind == "object"
                    and value_to_ast(v).kind == "object" then
                    sub_kind = "merge"
                end
                local ok, err = apply(doc, { kind = sub_kind, path = sub_path, value = v, deep = mut.deep })
                if not ok then return false, err end
            end
        end
        return true
    elseif kind == "append" or kind == "append_unique" then
        local target = root_node
        if #path > 0 then
            local err
            target, err = array_at(cur, path)
            if not target then return false, err end
        end
        local val = mut.value
        if kind == "append_unique" then
            for _, el in ipairs(target.elements) do
                local el_val = ast_to_lua_value(el)
                if mut.key and type(el_val) == "table" and type(val) == "table" then
                    if val[mut.key] ~= nil and el_val[mut.key] == val[mut.key] then
                        return true
                    end
                elseif mutation_mod.deep_equal(el_val, val) then
                    return true
                end
            end
        end
        table.insert(target.elements, value_to_ast(val))
        return true
    end

    return false, errors.error("unsupported_mutation", "Unsupported mutation: " .. tostring(kind), path)
end

---@param doc table parser document wrapper
---@param mut alter.Mutation
apply = function(doc, mut)
    local ok, err = apply_inner(doc, mut)
    if ok then
        mark_path(doc.root, mut.path or {})
    end
    return ok, err
end

mutator.apply = apply

return mutator
