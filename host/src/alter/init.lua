local Document = require("alter.document")
local backend_mod = require("alter.backend")
local errors = require("alter.errors")
local path_mod = require("alter.path")
local mutation_mod = require("alter.mutation")
local fs_mod = require("alter.fs")

---@type alter.Module
local alter = {
    _VERSION = "0.3.0",
    NULL = setmetatable({}, {
        __tostring = function() return "null" end,
    }),
    errors = errors,
    path = path_mod,
    mutation = mutation_mod,
}

---@param text string
---@param backend alter.Backend
---@param opts? alter.ParseOptions
---@return alter.Document|nil document
---@return alter.Error|nil err
function alter.parse(text, backend, opts)
    local valid, err = backend_mod.validate_backend(backend)
    if not valid then return nil, err end

    local backend_doc, parse_err = backend.parse(text, opts)
    if not backend_doc then
        return nil, parse_err or errors.error("parse_error", "Failed to parse document")
    end

    opts = opts or {}
    return Document.new({
        filepath = opts.filepath,
        backend = backend,
        backend_doc = backend_doc,
        original_text = text or "",
        fs = opts.fs,
        parse_opts = opts,
        base_known = opts._base_known,
        base_text = opts._base_text,
        default_text = opts.default_text,
        backup = opts.backup,
        on_stale = opts.on_stale,
    })
end

---@param backend alter.Backend
---@param opts? alter.ParseOptions
---@return alter.Document|nil document
---@return alter.Error|nil err
function alter.create(backend, opts)
    return alter.parse("", backend, opts)
end

---Reads `filepath` and parses it. The document remembers the text it read:
---a later commit refuses to overwrite the file if someone else changed it in
---between (or rebases, with `on_stale = "rebase"`).
---@param filepath string
---@param opts alter.OpenOptions
---@return alter.Document|nil document
---@return alter.Error|nil err
function alter.open(filepath, opts)
    opts = opts or {}
    local backend = opts.backend
    if not backend then
        return nil, errors.error("invalid_options", "alter.open requires a 'backend' option")
    end

    local disk = fs_mod.resolve(opts.fs).read_file(filepath)
    local text = disk
    if disk == nil then
        if not opts.create then
            return nil, errors.error("file_not_found", "File not found: " .. tostring(filepath))
        end
        text = opts.default_text or ""
    end

    return alter.parse(text, backend, {
        filepath = filepath,
        fs = opts.fs,
        default_text = opts.default_text,
        backup = opts.backup,
        on_stale = opts.on_stale,
        _base_known = true,
        _base_text = disk,
    })
end

---Commits several documents as one transaction: nothing is written unless
---every document renders and passes its stale check, and a failed
---replacement restores the files already replaced.
---@param docs alter.Document[]
---@param opts? alter.CommitOptions
---@return alter.CommitResult[]|nil results
---@return alter.Error|alter.Conflict|nil err
function alter.commit_all(docs, opts)
    return require("alter.commit").all(docs, opts)
end

---Opens `filepath`, lets `fn` stage mutations, and commits. `fn` may return
---false to discard its edits without writing; an error it raises is returned
---as an "edit_failed" error and nothing is written.
---@param filepath string
---@param opts alter.OpenOptions
---@param fn fun(doc: alter.Document): boolean|nil
---@return alter.CommitResult|nil result
---@return alter.Error|alter.Conflict|nil err
function alter.edit(filepath, opts, fn)
    local doc, err = alter.open(filepath, opts)
    if not doc then return nil, err end
    local ok, keep = pcall(fn, doc)
    if not ok then
        return nil, errors.error("edit_failed", tostring(keep), nil, keep)
    end
    if keep == false then
        doc:rollback()
    end
    return doc:commit()
end

return alter
