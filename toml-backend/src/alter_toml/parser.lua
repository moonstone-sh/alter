-- A lossless TOML reader: it builds the document tree and remembers, for
-- every statement and value, the byte range it came from, so edits can splice
-- the original text instead of re-printing it.
--
-- Tree nodes:
--   table  { kind = "object", children = { [key] = node }, order = { key... }, origin = ... }
--   array  { kind = "array", elements = { node... }, start, finish, ... }  (inline array)
--   aot    { kind = "array", aot = true, items = { table... } }            (array of tables)
--   scalar { kind = "string"|"number"|"boolean"|"datetime", value, start, finish, ... }
-- Value nodes read from `key = value` carry `stmt` (the statement) and `start`
-- / `finish` (byte range of the value text, finish exclusive).
--
-- Table origins:
--   { type = "root" }
--   { type = "header", section = sec }    [a.b] or one [[a.b]] item
--   { type = "implicit" }                 named only by a longer header path
--   { type = "dotted", section = sec, stmts = { stmt... } }   made by a.b = 1
--   { type = "inline", node = value }     { ... } value

local parser = {}

local function fail(src, pos, message)
    local line = 1
    for _ in src:sub(1, pos - 1):gmatch("\n") do line = line + 1 end
    error({ toml_error = true, message = string.format("line %d: %s", line, message) }, 0)
end

local function utf8_char(code)
    if code < 0x80 then return string.char(code) end
    if code < 0x800 then
        return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
    end
    if code < 0x10000 then
        return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
    end
    return string.char(0xF0 + math.floor(code / 0x40000), 0x80 + math.floor(code / 0x1000) % 0x40,
        0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
end
parser.utf8_char = utf8_char

local ESCAPES = { b = "\b", t = "\t", n = "\n", f = "\f", r = "\r", e = "\27", ['"'] = '"', ["\\"] = "\\" }

-- Reader state: src and pos.
local R = {}
R.__index = R

local function reader(src)
    return setmetatable({ src = src, pos = 1, len = #src }, R)
end

function R:peek(n)
    return self.src:sub(self.pos, self.pos + (n or 1) - 1)
end

function R:skip_ws()
    local _, e = self.src:find("^[ \t]*", self.pos)
    self.pos = e + 1
end

-- Whitespace, newlines and comments (inside arrays and inline tables).
function R:skip_ws_nl()
    while true do
        local _, e = self.src:find("^[ \t\r\n]*", self.pos)
        self.pos = e + 1
        if self:peek() == "#" then
            local nl = self.src:find("\n", self.pos, true)
            self.pos = nl and nl or self.len + 1
        else
            return
        end
    end
end

-- Optional comment, then a line end (or end of text). Returns the position
-- after the line terminator.
function R:end_of_line()
    self:skip_ws()
    if self:peek() == "#" then
        local nl = self.src:find("\n", self.pos, true)
        self.pos = nl and nl or self.len + 1
    end
    if self.pos > self.len then return self.pos end
    if self:peek(2) == "\r\n" then
        self.pos = self.pos + 2
    elseif self:peek() == "\n" then
        self.pos = self.pos + 1
    else
        fail(self.src, self.pos, "expected the end of the line, found '" .. self:peek() .. "'")
    end
    return self.pos
end

function R:basic_string()
    local src = self.src
    local buf = {}
    local pos = self.pos + 1
    while true do
        local c = src:sub(pos, pos)
        if c == "" or c == "\n" then fail(src, pos, "unterminated string") end
        if c == '"' then
            self.pos = pos + 1
            return table.concat(buf)
        elseif c == "\\" then
            local e = src:sub(pos + 1, pos + 1)
            if ESCAPES[e] then
                buf[#buf + 1] = ESCAPES[e]
                pos = pos + 2
            elseif e == "u" or e == "U" then
                local n = e == "u" and 4 or 8
                local hex = src:sub(pos + 2, pos + 1 + n)
                if not hex:match("^%x+$") or #hex ~= n then fail(src, pos, "bad unicode escape") end
                buf[#buf + 1] = utf8_char(tonumber(hex, 16))
                pos = pos + 2 + n
            elseif e == "x" then
                local hex = src:sub(pos + 2, pos + 3)
                if not hex:match("^%x%x$") then fail(src, pos, "bad \\x escape") end
                buf[#buf + 1] = utf8_char(tonumber(hex, 16))
                pos = pos + 4
            else
                fail(src, pos, "bad escape '\\" .. e .. "'")
            end
        else
            buf[#buf + 1] = c
            pos = pos + 1
        end
    end
end

function R:literal_string()
    local close = self.src:find("'", self.pos + 1, true)
    local nl = self.src:find("\n", self.pos + 1, true)
    if not close or (nl and nl < close) then fail(self.src, self.pos, "unterminated literal string") end
    local s = self.src:sub(self.pos + 1, close - 1)
    self.pos = close + 1
    return s
end

local function strip_first_newline(s)
    if s:sub(1, 2) == "\r\n" then return s:sub(3) end
    if s:sub(1, 1) == "\n" then return s:sub(2) end
    return s
end

function R:multiline(quote)
    local src = self.src
    local delim = quote:rep(3)
    local start = self.pos + 3
    local pos = start
    local close
    while true do
        local i = src:find(delim, pos, true)
        if not i then fail(src, self.pos, "unterminated multi-line string") end
        if quote == '"' then
            -- A quote preceded by an odd number of backslashes is escaped.
            local j, slashes = i - 1, 0
            while j >= start and src:sub(j, j) == "\\" do
                slashes = slashes + 1
                j = j - 1
            end
            if slashes % 2 == 1 then
                pos = i + 1
            else
                close = i
                break
            end
        else
            close = i
            break
        end
    end
    -- Up to two extra quotes belong to the content: """a"""" is 'a"'.
    local extra = 0
    while extra < 2 and src:sub(close + 3, close + 3) == quote do
        close = close + 1
        extra = extra + 1
    end
    local body = src:sub(start, close - 1)
    self.pos = close + 3
    body = strip_first_newline(body)
    if quote == "'" then return body end
    -- Line-ending backslash: trims the newline and following whitespace.
    body = body:gsub("\\[ \t]*\r?\n[ \t\r\n]*", "")
    local out = {}
    local i = 1
    while i <= #body do
        local c = body:sub(i, i)
        if c == "\\" then
            local e = body:sub(i + 1, i + 1)
            if ESCAPES[e] then
                out[#out + 1] = ESCAPES[e]
                i = i + 2
            elseif e == "u" or e == "U" then
                local n = e == "u" and 4 or 8
                out[#out + 1] = utf8_char(tonumber(body:sub(i + 2, i + 1 + n), 16) or 0xFFFD)
                i = i + 2 + n
            else
                fail(src, start + i, "bad escape '\\" .. e .. "'")
            end
        else
            out[#out + 1] = c
            i = i + 1
        end
    end
    return table.concat(out)
end

-- One key segment: bare, "basic" or 'literal'.
function R:key_part()
    local c = self:peek()
    if c == '"' then return self:basic_string() end
    if c == "'" then return self:literal_string() end
    local s, e = self.src:find("^[A-Za-z0-9_%-]+", self.pos)
    if not s then fail(self.src, self.pos, "expected a key") end
    self.pos = e + 1
    return self.src:sub(s, e)
end

-- A dotted key. Returns the parts and the raw text.
function R:key()
    local start = self.pos
    local parts = { self:key_part() }
    while true do
        local save = self.pos
        self:skip_ws()
        if self:peek() == "." then
            self.pos = self.pos + 1
            self:skip_ws()
            parts[#parts + 1] = self:key_part()
        else
            self.pos = save
            break
        end
    end
    return parts, self.src:sub(start, self.pos - 1)
end

local function to_integer(n)
    if math.tointeger then return math.tointeger(n) or n end
    return n
end

function R:scalar_token()
    local src = self.src
    local start = self.pos
    -- Date and time: 1979-05-27, 07:32:00, 1979-05-27T07:32:00Z, 1979-05-27 07:32:00
    if src:find("^%d%d%d%d%-%d%d%-%d%d", start) or src:find("^%d%d:%d%d", start) then
        local _, e = src:find("^[0-9TtZz:%.%+%-]+", start)
        if src:find("^ %d%d:%d%d", e + 1) then
            _, e = src:find("^ [0-9Zz:%.%+%-]+", e + 1)
        end
        self.pos = e + 1
        local raw = src:sub(start, e)
        return { kind = "datetime", value = raw }
    end
    local _, e = src:find("^[0-9A-Za-z_%+%-%.]+", start)
    if not e then fail(src, start, "expected a value") end
    local raw = src:sub(start, e)
    self.pos = e + 1
    if raw == "true" then return { kind = "boolean", value = true } end
    if raw == "false" then return { kind = "boolean", value = false } end
    local sign, rest = raw:match("^([%+%-]?)(.*)$")
    if rest == "inf" then return { kind = "number", float = true, value = sign == "-" and -math.huge or math.huge } end
    if rest == "nan" then return { kind = "number", float = true, value = 0 / 0 } end
    local prefix, digits = rest:match("^0([xob])([%x_]+)$")
    if prefix then
        local base = ({ x = 16, o = 8, b = 2 })[prefix]
        local n = tonumber((digits:gsub("_", "")), base)
        if not n or sign ~= "" then fail(src, start, "invalid number '" .. raw .. "'") end
        return { kind = "number", value = to_integer(n) }
    end
    local clean = raw:gsub("_", "")
    if not raw:match("^[%+%-]?%d[%d_]*%.?[%d_]*[eE]?[%+%-]?[%d_]*$") then
        fail(src, start, "invalid value '" .. raw .. "'")
    end
    local n = tonumber(clean)
    if not n then fail(src, start, "invalid number '" .. raw .. "'") end
    local is_float = clean:find("[%.eE]") ~= nil
    if is_float then
        if math.type then n = n + 0.0 end
        return { kind = "number", float = true, value = n }
    end
    return { kind = "number", value = to_integer(n) }
end

-- Parses a value at the current position; returns a node with start/finish.
function R:value()
    local src = self.src
    local start = self.pos
    local node
    local three = self:peek(3)
    local c = self:peek()
    if three == '"""' then
        node = { kind = "string", value = self:multiline('"'), style = "multiline" }
    elseif three == "'''" then
        node = { kind = "string", value = self:multiline("'"), style = "multiline_literal" }
    elseif c == '"' then
        node = { kind = "string", value = self:basic_string(), style = "basic" }
    elseif c == "'" then
        node = { kind = "string", value = self:literal_string(), style = "literal" }
    elseif c == "[" then
        node = { kind = "array", elements = {} }
        self.pos = self.pos + 1
        while true do
            self:skip_ws_nl()
            if self:peek() == "]" then break end
            local el = self:value()
            node.elements[#node.elements + 1] = el
            self:skip_ws_nl()
            local sep = self:peek()
            if sep == "," then
                self.pos = self.pos + 1
            elseif sep ~= "]" then
                fail(src, self.pos, "expected ',' or ']' in array")
            end
        end
        node.close = self.pos
        self.pos = self.pos + 1
    elseif c == "{" then
        node = { kind = "object", children = {}, order = {}, inline = true }
        node.origin = { type = "inline", node = node }
        self.pos = self.pos + 1
        self:skip_ws_nl()
        if self:peek() == "}" then
            self.pos = self.pos + 1
        else
            while true do
                self:skip_ws_nl()
                local parts = self:key()
                self:skip_ws()
                if self:peek() ~= "=" then fail(src, self.pos, "expected '=' in inline table") end
                self.pos = self.pos + 1
                self:skip_ws()
                local v = self:value()
                local t = node
                for i = 1, #parts - 1 do
                    local child = t.children[parts[i]]
                    if not child then
                        child = { kind = "object", children = {}, order = {}, inline = true, origin = { type = "inline", node = node } }
                        t.children[parts[i]] = child
                        t.order[#t.order + 1] = parts[i]
                    elseif child.kind ~= "object" then
                        fail(src, start, "key '" .. parts[i] .. "' is not a table")
                    end
                    t = child
                end
                local last = parts[#parts]
                if t.children[last] ~= nil then fail(src, start, "duplicate key '" .. last .. "'") end
                t.children[last] = v
                t.order[#t.order + 1] = last
                self:skip_ws_nl()
                local sep = self:peek()
                if sep == "," then
                    self.pos = self.pos + 1
                    self:skip_ws_nl()
                    if self:peek() == "}" then
                        self.pos = self.pos + 1
                        break
                    end
                elseif sep == "}" then
                    self.pos = self.pos + 1
                    break
                else
                    fail(src, self.pos, "expected ',' or '}' in inline table")
                end
            end
        end
    else
        node = self:scalar_token()
    end
    node.start = start
    node.finish = self.pos
    return node
end

local function new_table(origin)
    return { kind = "object", children = {}, order = {}, origin = origin }
end

local function add_child(t, key, node)
    t.children[key] = node
    t.order[#t.order + 1] = key
end

---@param src string
---@return table doc { src, root, statements, sections, newline }
function parser.parse(src)
    local r = reader(src)
    local root = new_table({ type = "root" })
    local root_section = { start = 1, body = 1, finish = nil, table = root, path = {}, kvs = {} }
    root.origin.section = root_section
    local sections = { root_section }
    local current = root
    local section = root_section
    local newline = src:find("\r\n", 1, true) and "\r\n" or "\n"
    local first_nl = src:find("\n", 1, true)
    if first_nl then newline = src:sub(first_nl - 1, first_nl - 1) == "\r" and "\r\n" or "\n" end

    -- Walks (and creates) tables for a header path.
    local function header_target(parts, is_aot, at)
        local t = root
        for i = 1, #parts - 1 do
            local key = parts[i]
            local child = t.children[key]
            if child == nil then
                child = new_table({ type = "implicit" })
                add_child(t, key, child)
            elseif child.aot then
                child = child.items[#child.items]
            elseif child.kind ~= "object" or child.inline then
                fail(src, at, "key '" .. key .. "' is not a table")
            end
            t = child
        end
        return t, parts[#parts]
    end

    while r.pos <= r.len do
        local line_start = r.pos
        r:skip_ws()
        local c = r:peek()
        if c == "" or c == "#" or c == "\n" or r:peek(2) == "\r\n" then
            r:end_of_line()
        elseif c == "[" then
            local is_aot = r:peek(2) == "[["
            r.pos = r.pos + (is_aot and 2 or 1)
            r:skip_ws()
            local parts = r:key()
            r:skip_ws()
            if is_aot then
                if r:peek(2) ~= "]]" then fail(src, r.pos, "expected ']]'") end
                r.pos = r.pos + 2
            else
                if r:peek() ~= "]" then fail(src, r.pos, "expected ']'") end
                r.pos = r.pos + 1
            end
            local body = r:end_of_line()
            section.finish = line_start
            section = { start = line_start, body = body, path = parts, aot = is_aot, kvs = {} }
            sections[#sections + 1] = section
            local parent, key = header_target(parts, is_aot, line_start)
            local existing = parent.children[key]
            local t = new_table({ type = "header", section = section })
            if is_aot then
                if existing == nil then
                    existing = { kind = "array", aot = true, items = {} }
                    add_child(parent, key, existing)
                elseif not existing.aot then
                    fail(src, line_start, "'" .. key .. "' is already defined and is not an array of tables")
                end
                existing.items[#existing.items + 1] = t
            else
                if existing == nil then
                    add_child(parent, key, t)
                elseif existing.kind == "object" and existing.origin.type == "implicit" then
                    existing.origin = t.origin
                    t = existing
                else
                    fail(src, line_start, "table '" .. table.concat(parts, ".") .. "' is defined twice")
                end
            end
            section.table = t
            current = t
        else
            local parts, raw_key = r:key()
            r:skip_ws()
            if r:peek() ~= "=" then fail(src, r.pos, "expected '=' after a key") end
            r.pos = r.pos + 1
            r:skip_ws()
            local value_start = r.pos
            local node = r:value()
            local value_end = r.pos
            local stmt_end = r:end_of_line()
            local stmt = {
                start = line_start,
                finish = stmt_end,
                value_start = value_start,
                value_end = value_end,
                key_parts = parts,
                raw_key = raw_key,
                indent = src:match("^[ \t]*", line_start),
                section = section,
                node = node,
            }
            node.stmt = stmt
            section.kvs[#section.kvs + 1] = stmt
            local t = current
            for i = 1, #parts - 1 do
                local key = parts[i]
                local child = t.children[key]
                if child == nil then
                    child = new_table({ type = "dotted", section = section, stmts = {}, prefix = i })
                    add_child(t, key, child)
                elseif child.kind ~= "object" or child.inline or child.origin.type ~= "dotted" then
                    fail(src, line_start, "key '" .. key .. "' is already defined")
                end
                child.origin.stmts[#child.origin.stmts + 1] = stmt
                t = child
            end
            local last = parts[#parts]
            if t.children[last] ~= nil then fail(src, line_start, "duplicate key '" .. last .. "'") end
            add_child(t, last, node)
        end
    end
    section.finish = r.len + 1

    -- A section's block also covers the sections nested under it ([a] then [a.b]).
    for i, sec in ipairs(sections) do
        sec.block_end = sec.finish
        if i > 1 then
            for j = i + 1, #sections do
                local other = sections[j]
                local nested = #other.path > #sec.path
                for k = 1, #sec.path do
                    if other.path[k] ~= sec.path[k] then
                        nested = false
                        break
                    end
                end
                if not nested then break end
                sec.block_end = other.finish
            end
        else
            sec.block_end = r.len + 1
        end
    end

    return { src = src, root = root, sections = sections, newline = newline }
end

return parser
