local parser = require("alter_toml.parser")
local TomlDocument = require("alter_toml.document")
local errors = require("alter.errors")

---@type alter.Backend
local TomlBackend = {
    name = "toml",
    capabilities = {
        comments = true,
        ordering = true,
        formatting = true,
        duplicate_keys = false,
        minimal_edits = true,
    },
}

---@param text string
---@param opts? table
---@return alter.BackendDocument|nil document
---@return alter.Error|nil err
function TomlBackend.parse(text, opts)
    local ok, parsed = pcall(parser.parse, text or "")
    if not ok then
        local message = type(parsed) == "table" and parsed.message or tostring(parsed)
        return nil, errors.error("parse_error", "Failed to parse TOML: " .. message)
    end
    return TomlDocument.new(parsed), nil
end

return TomlBackend
