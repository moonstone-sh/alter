local alter = require("alter")
local errors = require("alter.errors")

---Lossless JSON parser. Every node records its byte span (`s`, `e`) in the
---source, and every container records the text between its tokens (`lead`
---before an entry, `sep` between a key and its value, `trail` before the
---comma, `tail` before the closing bracket), so the renderer can emit
---untouched parts verbatim and splice only what changed.
local parser = {}

local byte, sub, char = string.byte, string.sub, string.char

local B_SPACE, B_TAB, B_CR, B_LF = 32, 9, 13, 10
local B_QUOTE, B_BACKSLASH = 34, 92

local function skip_ws(text, pos)
    local len = #text
    while pos <= len do
        local b = byte(text, pos)
        if b == B_SPACE or b == B_TAB or b == B_CR or b == B_LF then
            pos = pos + 1
        else
            break
        end
    end
    return pos
end

local function fail(msg, pos)
    error({ json_parse_error = msg .. " at byte " .. tostring(pos) }, 0)
end

---@param code integer
---@return string
local function utf8_encode(code)
    if code < 0x80 then
        return char(code)
    elseif code < 0x800 then
        return char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
    elseif code < 0x10000 then
        return char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
    end
    return char(
        0xF0 + math.floor(code / 0x40000),
        0x80 + math.floor(code / 0x1000) % 0x40,
        0x80 + math.floor(code / 0x40) % 0x40,
        0x80 + code % 0x40
    )
end
parser.utf8_encode = utf8_encode

local SIMPLE_ESCAPES = {
    ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t",
}

local function read_hex4(text, pos)
    local hex = sub(text, pos, pos + 3)
    if not hex:match("^%x%x%x%x$") then
        fail("Invalid \\u escape", pos)
    end
    return tonumber(hex, 16)
end

local function parse_string(text, pos)
    local start_pos = pos
    local len = #text
    pos = pos + 1
    local buf = {}
    local chunk_start = pos
    while pos <= len do
        local b = byte(text, pos)
        if b == B_QUOTE then
            buf[#buf + 1] = sub(text, chunk_start, pos - 1)
            return {
                kind = "string",
                value = table.concat(buf),
                raw = sub(text, start_pos, pos),
                s = start_pos,
                e = pos,
            }, pos + 1
        elseif b == B_BACKSLASH then
            buf[#buf + 1] = sub(text, chunk_start, pos - 1)
            local c = sub(text, pos + 1, pos + 1)
            if c == "u" then
                local code = read_hex4(text, pos + 2)
                pos = pos + 6
                if code >= 0xD800 and code <= 0xDBFF and sub(text, pos, pos + 1) == "\\u" then
                    local low = read_hex4(text, pos + 2)
                    if low >= 0xDC00 and low <= 0xDFFF then
                        code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                        pos = pos + 6
                    end
                end
                buf[#buf + 1] = utf8_encode(code)
            elseif SIMPLE_ESCAPES[c] then
                buf[#buf + 1] = SIMPLE_ESCAPES[c]
                pos = pos + 2
            else
                fail("Invalid escape '\\" .. c .. "'", pos)
            end
            chunk_start = pos
        else
            pos = pos + 1
        end
    end
    fail("Unterminated string", start_pos)
end

local function parse_number(text, pos)
    local raw = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
    if not raw or raw == "" or raw == "-" then
        fail("Invalid number", pos)
    end
    local num = tonumber(raw)
    if not num then
        fail("Invalid number '" .. raw .. "'", pos)
    end
    return { kind = "number", value = num, raw = raw, s = pos, e = pos + #raw - 1 }, pos + #raw
end

---Leading whitespace of the line holding byte `pos`.
local function line_indent(text, pos)
    local line_start = pos
    while line_start > 1 and byte(text, line_start - 1) ~= B_LF do
        line_start = line_start - 1
    end
    return text:match("^[ \t]*", line_start)
end

local parse_value

---Parses the members of an object or array starting after its opening
---bracket. `read_member(pos)` parses one member and returns it with the
---next position.
local function parse_container(text, src, node, pos, close, read_member, members)
    local after_open = pos
    pos = skip_ws(text, pos)
    if byte(text, pos) == close then
        node.tail = sub(src, after_open, pos - 1)
        node.e = pos
        return node, pos + 1
    end
    local gap_start = after_open
    while true do
        pos = skip_ws(text, pos)
        local member, next_pos = read_member(pos)
        member.lead = sub(src, gap_start, pos - 1)
        members[#members + 1] = member
        node.had_members = true
        local value_end = next_pos
        pos = skip_ws(text, next_pos)
        local b = byte(text, pos)
        if b == 44 then -- ','
            member.trail = sub(src, value_end, pos - 1)
            gap_start = pos + 1
            pos = skip_ws(text, pos + 1)
            if byte(text, pos) == close then
                -- Trailing comma (JSONC): kept as it was.
                node.trailing_comma = true
                node.tail = sub(src, gap_start, pos - 1)
                node.e = pos
                return node, pos + 1
            end
        elseif b == close then
            member.trail = ""
            node.tail = sub(src, value_end, pos - 1)
            node.e = pos
            return node, pos + 1
        else
            fail("Expected ',' or '" .. char(close) .. "'", pos)
        end
    end
end

local function parse_object(text, src, pos, style)
    local node = { kind = "object", entries = {}, s = pos, line_indent = line_indent(src, pos) }
    return parse_container(text, src, node, pos + 1, 125, function(p)
        if byte(text, p) ~= B_QUOTE then
            fail("Expected string key in object", p)
        end
        local key_node, after_key = parse_string(text, p)
        local colon = skip_ws(text, after_key)
        if byte(text, colon) ~= 58 then
            fail("Expected ':' after key in object", colon)
        end
        local value_start = skip_ws(text, colon + 1)
        local sep = sub(src, after_key, value_start - 1)
        if not style.sep and sep:match("^[ \t]*:[ \t]*$") then
            style.sep = sep
        end
        local value, after_value = parse_value(text, src, value_start, style)
        return { key = key_node.value, raw_key = key_node.raw, sep = sep, value = value }, after_value
    end, node.entries)
end

local function parse_array(text, src, pos, style)
    local node = { kind = "array", elements = {}, s = pos, line_indent = line_indent(src, pos) }
    return parse_container(text, src, node, pos + 1, 93, function(p)
        return parse_value(text, src, p, style)
    end, node.elements)
end

parse_value = function(text, src, pos, style)
    local b = byte(text, pos)
    if b == 123 then
        return parse_object(text, src, pos, style)
    elseif b == 91 then
        return parse_array(text, src, pos, style)
    elseif b == B_QUOTE then
        return parse_string(text, pos)
    elseif b == 45 or (b and b >= 48 and b <= 57) then
        return parse_number(text, pos)
    elseif sub(text, pos, pos + 3) == "true" then
        return { kind = "boolean", value = true, raw = "true", s = pos, e = pos + 3 }, pos + 4
    elseif sub(text, pos, pos + 4) == "false" then
        return { kind = "boolean", value = false, raw = "false", s = pos, e = pos + 4 }, pos + 5
    elseif sub(text, pos, pos + 3) == "null" then
        return { kind = "null", value = alter.NULL, raw = "null", s = pos, e = pos + 3 }, pos + 4
    elseif b == nil then
        fail("Unexpected end of JSON input", pos)
    end
    fail("Unexpected character '" .. char(b) .. "'", pos)
end

---Indentation step: the indent of the first indented line, else two spaces.
local function detect_step(src)
    return src:match("\n([ \t]+)[^ \t\r\n]") or "  "
end

---Parses `text` into a document wrapper `{ root, src, prefix, suffix, style }`.
---`opts.source`, when given, is the text to keep for verbatim output; it must
---have the same byte positions as `text` (JSONC passes its original text and
---parses a copy with comments blanked out).
---@param text string
---@param opts? { source?: string }
---@return table|nil document
---@return alter.Error|nil err
function parser.parse(text, opts)
    text = text or ""
    local src = (opts and opts.source) or text
    local newline = src:find("\r\n", 1, true) and "\r\n" or "\n"
    local style = { step = detect_step(src), newline = newline }

    if text:match("^%s*$") then
        style.multiline = true
        style.sep = ": "
        return {
            root = { kind = "object", entries = {} },
            src = src,
            prefix = "",
            suffix = "\n",
            style = style,
            empty = true,
        }
    end

    local ok, res = pcall(function()
        local start = skip_ws(text, 1)
        local root, after = parse_value(text, src, start, style)
        local rest = skip_ws(text, after)
        if rest <= #text then
            fail("Unexpected trailing content", rest)
        end
        return {
            root = root,
            src = src,
            prefix = sub(src, 1, start - 1),
            suffix = sub(src, after),
        }
    end)
    if not ok then
        local msg = type(res) == "table" and res.json_parse_error or tostring(res)
        return nil, errors.error("parse_error", "Invalid JSON: " .. msg)
    end
    style.sep = style.sep or ": "
    -- Compact only when the text shows it: a bare `{}` or `[]` grows multi-line.
    style.multiline = sub(src, res.root.s, res.root.e):find("\n", 1, true) ~= nil
        or ((res.root.kind == "object" or res.root.kind == "array") and not res.root.had_members)
    res.style = style
    return res
end

return parser
