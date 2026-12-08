-- TOML text for values and keys written by edits. Untouched text never goes
-- through here: the document splices only what changed.
local serializer = {}

local NULL = require("alter").NULL

local function is_sequence(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    if n == 0 then return getmetatable(t) and getmetatable(t).__alter_array or false end
    for i = 1, n do
        if t[i] == nil then return false end
    end
    return true
end
serializer.is_sequence = is_sequence

function serializer.key(k)
    k = tostring(k)
    if k:match("^[A-Za-z0-9_%-]+$") then return k end
    return serializer.basic_string(k)
end

function serializer.key_path(parts, from, to)
    local out = {}
    for i = from or 1, to or #parts do
        out[#out + 1] = serializer.key(parts[i])
    end
    return table.concat(out, ".")
end

function serializer.basic_string(s)
    local out = s:gsub('[%c"\\]', function(c)
        if c == '"' then return '\\"' end
        if c == "\\" then return "\\\\" end
        if c == "\n" then return "\\n" end
        if c == "\t" then return "\\t" end
        if c == "\r" then return "\\r" end
        if c == "\b" then return "\\b" end
        if c == "\f" then return "\\f" end
        return string.format("\\u%04X", c:byte())
    end)
    return '"' .. out .. '"'
end

local function number(n, like_float)
    if n ~= n then return "nan" end
    if n == math.huge then return "inf" end
    if n == -math.huge then return "-inf" end
    local integral = n == math.floor(n) and n > -2 ^ 63 and n < 2 ^ 63
    local float_type = math.type and math.type(n) == "float"
    if integral and not float_type and not like_float then
        return string.format("%d", n)
    end
    if integral and math.abs(n) < 2 ^ 53 then
        return string.format("%.1f", n)
    end
    local s = string.format("%.15g", n)
    if tonumber(s) ~= n then s = string.format("%.17g", n) end
    if not s:find("[%.eEn]") then s = s .. ".0" end
    return s
end

---TOML text for a Lua value. `like` is the node being replaced, if any: its
---string style (literal) and float-ness are kept when the new value allows.
---@return string|nil text
---@return string|nil err
function serializer.value(v, like)
    local t = type(v)
    if t == "string" then
        if like and (like.style == "literal") and not v:find("['%c]") then
            return "'" .. v .. "'"
        end
        return serializer.basic_string(v)
    elseif t == "boolean" then
        return tostring(v)
    elseif t == "number" then
        return number(v, like and like.float)
    elseif t == "table" then
        if v == NULL then return nil, "TOML has no null" end
        if is_sequence(v) then
            local parts = {}
            for i, item in ipairs(v) do
                local text, err = serializer.value(item)
                if not text then return nil, err end
                parts[i] = text
            end
            return "[" .. table.concat(parts, ", ") .. "]"
        end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        if #keys == 0 then return "{}" end
        local parts = {}
        for i, k in ipairs(keys) do
            local text, err = serializer.value(v[k])
            if not text then return nil, err end
            parts[i] = serializer.key(k) .. " = " .. text
        end
        return "{ " .. table.concat(parts, ", ") .. " }"
    end
    return nil, "TOML cannot hold a " .. t
end

return serializer
