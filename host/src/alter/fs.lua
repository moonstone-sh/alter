-- The filesystem seam used by commits. Every operation returns `true` (or the
-- value read) on success and `nil, message` on failure; none raises. Callers
-- may inject any subset through `opts.fs` (tests use it to simulate failures);
-- missing operations fall back to the defaults below.

local fs = {}

local counter = 0

---@param path string
---@return string|nil text nil when the file does not exist or cannot be read
---@return string|nil err
function fs.read_file(path)
    local f, err = io.open(path, "rb")
    if not f then return nil, err end
    local text = f:read("*a")
    f:close()
    return text
end

---@param path string
---@param text string
---@return true|nil ok
---@return string|nil err
function fs.write_file(path, text)
    local f, err = io.open(path, "wb")
    if not f then return nil, err end
    local written, write_err = f:write(text)
    local closed, close_err = f:close()
    if not written or not closed then
        os.remove(path)
        return nil, tostring(write_err or close_err)
    end
    return true
end

---Replaces `destination` with `source` (both in the same directory) without a
---window where `destination` is missing.
---@param source string
---@param destination string
---@return true|nil ok
---@return string|nil err
function fs.replace(source, destination)
    local ok, err = require("alter.file_replace")(source, destination)
    if not ok then return nil, tostring(err) end
    return true
end

---@param path string
---@return true|nil ok
---@return string|nil err
function fs.remove(path)
    local ok, err = os.remove(path)
    if not ok then return nil, tostring(err) end
    return true
end

---A sibling temporary path for `path`, unique within this process.
---@param path string
---@return string
function fs.temp_path(path)
    counter = counter + 1
    return string.format("%s.alter-tmp.%d.%d.%d", path, os.time(), math.random(100000, 999999), counter)
end

---Fills the operations `custom` lacks with the defaults.
---@param custom? alter.FileSystem
---@return alter.FileSystem
function fs.resolve(custom)
    if not custom then return fs end
    local resolved = {}
    for _, name in ipairs({ "read_file", "write_file", "replace", "remove", "temp_path" }) do
        resolved[name] = custom[name] or fs[name]
    end
    resolved.write_file_atomic = custom.write_file_atomic
    return resolved
end

---Writes `text` to `path` atomically: a sibling temporary file, then a
---replacement. An injected `write_file_atomic` takes precedence.
---@param ops alter.FileSystem resolved
---@param path string
---@param text string
---@return true|nil ok
---@return string|nil err
function fs.write_atomic(ops, path, text)
    if ops.write_file_atomic then
        local ok, err = ops.write_file_atomic(path, text)
        if not ok then return nil, tostring(err) end
        return true
    end
    local tmp = ops.temp_path(path)
    local ok, err = ops.write_file(tmp, text)
    if not ok then
        ops.remove(tmp)
        return nil, err
    end
    ok, err = ops.replace(tmp, path)
    if not ok then
        ops.remove(tmp)
        return nil, err
    end
    return true
end

return fs
