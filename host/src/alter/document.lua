local Cursor = require("alter.cursor")
local path_mod = require("alter.path")
local mutation_mod = require("alter.mutation")
local errors = require("alter.errors")

local Document = {}
Document.__index = Document

function Document.new(opts)
    local self = setmetatable({}, Document)
    self._filepath = opts.filepath
    self._backend = opts.backend
    self._backend_doc = opts.backend_doc
    self._original_text = opts.original_text or ""
    self._mutations = {}
    self._fs = opts.fs
    self._parse_opts = opts.parse_opts
    -- What the file held when it was read (nil: it did not exist). Only
    -- documents from alter.open know it; commits compare it with the disk.
    self._base_known = opts.base_known or false
    self._base_text = opts.base_text
    self._default_text = opts.default_text or ""
    self._backup = opts.backup
    self._on_stale = opts.on_stale
    return self
end

function Document:at(...)
    local target_path = path_mod.normalize(...)
    return Cursor.new(self, target_path)
end

function Document:kind_at(path)
    local p = path_mod.normalize(path)
    return self._backend_doc:kind_at(p) or "none"
end

function Document:value_at(path)
    local p = path_mod.normalize(path)
    return self._backend_doc:value_at(p)
end

function Document:stage(mutation)
    table.insert(self._mutations, mutation)
    return self
end

function Document:mutations()
    local res = {}
    for i, mut in ipairs(self._mutations) do
        res[i] = mutation_mod.clone(mut)
    end
    return res
end

function Document:clear_mutations()
    self._mutations = {}
    return self
end

function Document:rollback()
    self._mutations = {}
    return self
end

function Document:changed()
    if #self._mutations == 0 then
        return false
    end
    local _, res = self:render()
    return res and res.changed or false
end

function Document:render()
    if #self._mutations == 0 then
        local render_result = {
            changed = false,
            mutations = {},
            text = self._original_text,
        }
        return self._original_text, render_result, self._backend_doc
    end

    local working_doc = self._backend_doc:clone()
    for _, mut in ipairs(self._mutations) do
        local ok, err = working_doc:apply(mut)
        if not ok then
            return nil, err
        end
    end

    local rendered_text = working_doc:render()
    local is_changed = (rendered_text ~= self._original_text)

    local mutations_copy = self:mutations()
    local render_result = {
        changed = is_changed,
        mutations = mutations_copy,
        text = rendered_text,
    }

    return rendered_text, render_result, working_doc
end

---Re-parses the document from `disk` (nil: the file is gone, so the default
---text) and replays the staged mutations on it.
function Document:_rebase(disk)
    local text = disk or self._default_text
    local backend_doc, err = self._backend.parse(text, self._parse_opts)
    if not backend_doc then
        return nil, err or errors.error("parse_error", "Failed to parse the file's new text")
    end
    self._backend_doc = backend_doc
    self._original_text = text
    self._base_text = disk
    return self:render()
end

---The file this document writes to, if any.
function Document:filepath()
    return self._filepath
end

---@param opts? alter.CommitOptions
function Document:commit(opts)
    local results, err = require("alter.commit").all({ self }, opts)
    if not results then return nil, err end
    return results[1]
end

return Document
