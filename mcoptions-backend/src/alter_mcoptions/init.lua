-- Alter backend for Minecraft's options.txt: one `key:value` setting per line.
--
-- The document is flat: every path is a single key, every value a string (the
-- text after the first ':' on its line, kept exactly as written, including
-- JSON quoting such as renderClouds:"fast"). Edits are line-local:
--   * a changed key keeps its line position and line ending; only the value
--     text after the first ':' is replaced;
--   * lines that are not key:value (empty, '#' notes, garbage) and repeated
--     keys after the first occurrence are kept byte for byte, and never read;
--   * a new key is appended after the last line, with the file's line ending;
--   * a removed key removes every line of that key (duplicates included).
-- Values given as numbers or booleans are written with tostring-like text
-- (12, 0.5, true); tables are refused, since the format has no nesting.
local errors = require("alter.errors")

---@type alter.Backend
local backend = {
    name = "mcoptions",
    capabilities = {
        comments = false,
        ordering = true,
        formatting = true,
        duplicate_keys = true,
        minimal_edits = true,
    },
}

local Document = {}
Document.__index = Document

-- Splits text into lines that keep their own terminator ("\n", "\r\n" or "").
local function split_lines(text)
    local lines = {}
    local pos = 1
    local len = #text
    while pos <= len do
        local nl = text:find("\n", pos, true)
        local body, ending
        if nl then
            body = text:sub(pos, nl - 1)
            ending = "\n"
            if body:sub(-1) == "\r" then
                body = body:sub(1, -2)
                ending = "\r\n"
            end
            pos = nl + 1
        else
            body = text:sub(pos)
            ending = ""
            pos = len + 1
        end
        local key, value = body:match("^([^:]+):(.*)$")
        lines[#lines + 1] = { body = body, ending = ending, key = key, value = value }
    end
    return lines
end

local function reindex(lines)
    local index = {}
    for i, line in ipairs(lines) do
        if line.key and not index[line.key] then
            index[line.key] = i
            line.live = true
        else
            line.live = nil
        end
    end
    return index
end

local function newline_of(lines)
    for _, line in ipairs(lines) do
        if line.ending ~= "" then return line.ending end
    end
    return "\n"
end

function Document.new(lines)
    local self = setmetatable({ _lines = lines }, Document)
    self._index = reindex(lines)
    return self
end

function Document:clone()
    local copy = {}
    for i, line in ipairs(self._lines) do
        copy[i] = { body = line.body, ending = line.ending, key = line.key, value = line.value }
    end
    return Document.new(copy)
end

function Document:render()
    local out = {}
    for i, line in ipairs(self._lines) do
        out[i] = line.body .. line.ending
    end
    return table.concat(out)
end

function Document:resolve(path)
    if #path == 0 then return self end
    if #path > 1 then return nil end
    local i = self._index[path[1]]
    return i and self._lines[i] or nil
end

function Document:kind_at(path)
    if #path == 0 then return "object" end
    return self:resolve(path) and "string" or "none"
end

function Document:value_at(path)
    if #path == 0 then
        local all = {}
        for key, i in pairs(self._index) do all[key] = self._lines[i].value end
        return all
    end
    local line = self:resolve(path)
    return line and line.value or nil
end

---Settings in file order: { key, value } for the first occurrence of each key.
---@return { key: string, value: string }[]
function Document:entries()
    local out = {}
    for _, line in ipairs(self._lines) do
        if line.live then out[#out + 1] = { key = line.key, value = line.value } end
    end
    return out
end

local function text_of(value, path)
    local t = type(value)
    if t == "string" then
        if value:find("[\r\n]") then
            return nil, errors.error("invalid_value", "options.txt values cannot contain line breaks", path)
        end
        return value
    elseif t == "boolean" then
        return tostring(value)
    elseif t == "number" then
        if value == math.floor(value) and value > -2 ^ 53 and value < 2 ^ 53 then
            return string.format("%d", value)
        end
        local short = string.format("%.15g", value)
        if tonumber(short) == value then return short end
        return string.format("%.17g", value)
    end
    return nil, errors.error("invalid_value", "options.txt values are text, numbers or booleans, got " .. t, path)
end

local function check_key(key, path)
    if type(key) ~= "string" or key == "" or key:find("[:\r\n]") then
        return nil, errors.error("invalid_key", "options.txt keys are non-empty text without ':' or line breaks", path)
    end
    return true
end

function Document:_set(key, value, path, only_if_missing)
    local ok, err = check_key(key, path)
    if not ok then return nil, err end
    local text
    text, err = text_of(value, path)
    if not text then return nil, err end
    local i = self._index[key]
    if i then
        if only_if_missing then return true end
        local line = self._lines[i]
        if line.value ~= text then
            line.value = text
            line.body = key .. ":" .. text
        end
        return true
    end
    local lines = self._lines
    local last = lines[#lines]
    local nl = newline_of(lines)
    if last and last.ending == "" then
        -- The file did not end with a line break: give its last line one.
        last.ending = nl
    end
    lines[#lines + 1] = { body = key .. ":" .. text, ending = nl, key = key, value = text, live = true }
    self._index[key] = #lines
    return true
end

local function not_nested(path, kind, actual)
    return nil, errors.conflict(path, kind, actual,
        "options.txt is flat: '" .. table.concat(path, ".") .. "' cannot be " .. (kind == "array" and "an array" or "an object"))
end

function Document:apply(mutation)
    local path = mutation.path
    local kind = mutation.kind
    if #path > 1 then
        local head = self:resolve({ path[1] })
        return not_nested(path, "object", head and "string" or "none")
    end

    if #path == 0 then
        if kind == "ensure_object" then return true end
        if kind == "merge" then
            if type(mutation.value) ~= "table" then
                return nil, errors.error("invalid_value", "merge into options.txt needs a table of key -> value", path)
            end
            local keys = {}
            for k in pairs(mutation.value) do keys[#keys + 1] = k end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            for _, k in ipairs(keys) do
                local ok, err = self:_set(k, mutation.value[k], { k })
                if not ok then return nil, err end
            end
            return true
        end
        if kind == "append" or kind == "append_unique" or kind == "ensure_array" then
            return not_nested(path, "array", "object")
        end
        return nil, errors.error("unsupported_mutation", "options.txt cannot " .. kind .. " the whole document", path)
    end

    local key = path[1]
    if kind == "set" then
        return self:_set(key, mutation.value, path)
    elseif kind == "ensure" then
        return self:_set(key, mutation.value, path, true)
    elseif kind == "remove" then
        if self._index[key] then
            -- Every line of the key goes, or a later duplicate would surface.
            for i = #self._lines, 1, -1 do
                if self._lines[i].key == key then table.remove(self._lines, i) end
            end
            self._index = reindex(self._lines)
        end
        return true
    elseif kind == "ensure_object" or kind == "merge" then
        return not_nested(path, "object", self._index[key] and "string" or "none")
    elseif kind == "ensure_array" or kind == "append" or kind == "append_unique" then
        return not_nested(path, "array", self._index[key] and "string" or "none")
    end
    return nil, errors.error("unsupported_mutation", "Unknown mutation kind: " .. tostring(kind), path)
end

---@param text string
---@param opts? table
---@return alter.BackendDocument|nil document
---@return alter.Error|nil err
function backend.parse(text, opts)
    if type(text) ~= "string" then text = "" end
    return Document.new(split_lines(text))
end

return backend
