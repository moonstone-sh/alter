-- Commits: one document or several as one transaction.
--
-- A commit runs in phases so that nothing is written unless every document can
-- be written:
--   1. render every document (no I/O); a conflict aborts everything;
--   2. for documents opened from a file, re-read it and compare with the text
--      the document was parsed from. A difference means another writer changed
--      the file: the commit fails with a "stale" error, or with
--      on_stale = "rebase" the staged mutations are replayed on the new text;
--   3. write every new text to a sibling temporary file (and every backup);
--   4. replace the files in order. If a replacement fails, the files already
--      replaced get their previous text back (a file that did not exist is
--      removed), the remaining temporary files are deleted, and the error says
--      whether the restore succeeded.
--
-- The stale check narrows the lost-update window to the moment between the
-- re-read and the replacement; it is not a lock. A process that rewrites the
-- file after the commit (Minecraft rewrites options.txt when it exits) still
-- wins: callers must not edit files their owner is about to rewrite.

local errors = require("alter.errors")
local fs_mod = require("alter.fs")

local commit = {}

local MAX_REBASES = 3

local function backup_path(doc, opts)
    local backup = opts.backup
    if backup == nil then backup = doc._backup end
    if not backup then return nil end
    if backup == true then return doc._filepath .. ".bak" end
    return doc._filepath .. tostring(backup)
end

local function on_stale(doc, opts)
    return opts.on_stale or doc._on_stale or "error"
end

-- Phase 2 for one document: returns the plan, possibly rebased.
local function check_disk(doc, plan, opts, ops)
    if not doc._base_known then return plan end
    for _ = 1, MAX_REBASES do
        local disk, _ = ops.read_file(doc._filepath)
        if disk == doc._base_text then return plan end
        if on_stale(doc, opts) ~= "rebase" then
            return nil, errors.error(
                "stale",
                "File changed on disk since it was read: " .. tostring(doc._filepath),
                nil,
                { file = doc._filepath, exists = disk ~= nil }
            )
        end
        local text, render_result, working_doc = doc:_rebase(disk)
        if not text then return nil, render_result end
        plan.text, plan.render_result, plan.working_doc = text, render_result, working_doc
        plan.rebased = true
        plan.changed = render_result.changed or (disk == nil and #render_result.mutations > 0)
        if not plan.changed then return plan end
    end
    return nil, errors.error("stale", "File kept changing while committing: " .. tostring(doc._filepath), nil,
        { file = doc._filepath })
end

local function cleanup(ops, plans)
    for _, plan in ipairs(plans) do
        if plan.tmp then ops.remove(plan.tmp) end
        plan.tmp = nil
    end
end

local function restore(ops, plan)
    if plan.previous == nil then
        return ops.remove(plan.doc._filepath)
    end
    return fs_mod.write_atomic(ops, plan.doc._filepath, plan.previous)
end

---@param docs alter.Document[]
---@param opts? alter.CommitOptions
---@return alter.CommitResult[]|nil results one per document, in order
---@return alter.Error|alter.Conflict|nil err
function commit.all(docs, opts)
    opts = opts or {}
    local plans = {}

    -- 1. Render.
    for i, doc in ipairs(docs) do
        local text, render_result, working_doc = doc:render()
        if not text then
            if type(render_result) == "table" then render_result.document = i end
            return nil, render_result
        end
        plans[i] = {
            doc = doc,
            text = text,
            render_result = render_result,
            working_doc = working_doc,
            changed = render_result.changed,
            ops = fs_mod.resolve(opts.fs or doc._fs),
        }
    end

    -- 2. Stale check (only documents that will be written).
    local writes = {}
    for i, plan in ipairs(plans) do
        local doc = plan.doc
        -- A document opened on a missing file (create = true) with staged
        -- mutations creates it, even when the result equals the default text.
        if doc._filepath and doc._base_known and doc._base_text == nil and #doc._mutations > 0 then
            plan.changed = true
        end
        if doc._filepath and plan.changed then
            local checked, err = check_disk(doc, plan, opts, plan.ops)
            if not checked then
                err.document = i
                return nil, err
            end
        end
        if plan.changed and doc._filepath then
            plan.previous = doc._base_known and doc._base_text or nil
            plan.backup = plan.previous ~= nil and backup_path(doc, opts) or nil
            writes[#writes + 1] = plan
        end
    end

    -- 3. Temporary files and backups.
    for _, plan in ipairs(writes) do
        local ops = plan.ops
        if plan.backup then
            local ok, err = fs_mod.write_atomic(ops, plan.backup, plan.previous)
            if not ok then
                cleanup(ops, writes)
                return nil, errors.error("io_error", "Failed to write backup " .. plan.backup .. ": " .. tostring(err),
                    nil, { file = plan.backup })
            end
        end
        if not ops.write_file_atomic then
            plan.tmp = ops.temp_path(plan.doc._filepath)
            local ok, err = ops.write_file(plan.tmp, plan.text)
            if not ok then
                cleanup(ops, writes)
                return nil, errors.error("io_error",
                    "Failed to write temporary file for " .. plan.doc._filepath .. ": " .. tostring(err), nil,
                    { file = plan.doc._filepath })
            end
        end
    end

    -- 4. Replace, restoring on failure.
    for i, plan in ipairs(writes) do
        local ops = plan.ops
        local ok, err
        if ops.write_file_atomic then
            ok, err = ops.write_file_atomic(plan.doc._filepath, plan.text)
        else
            ok, err = ops.replace(plan.tmp, plan.doc._filepath)
            if ok then plan.tmp = nil end
        end
        if not ok then
            cleanup(ops, writes)
            local restore_failures = {}
            for j = i - 1, 1, -1 do
                local done = writes[j]
                local restored, restore_err = restore(done.ops, done)
                if not restored then
                    restore_failures[#restore_failures + 1] = { file = done.doc._filepath, error = restore_err }
                end
            end
            return nil, errors.error("io_error",
                "Failed to replace " .. plan.doc._filepath .. ": " .. tostring(err)
                .. (#restore_failures > 0 and " (restoring earlier files also failed)" or ""),
                nil,
                {
                    file = plan.doc._filepath,
                    rolled_back = #restore_failures == 0,
                    restore_failures = restore_failures,
                })
        end
    end

    -- Success: every document now reflects its committed text.
    local results = {}
    for i, plan in ipairs(plans) do
        local doc = plan.doc
        local written = plan.changed and doc._filepath ~= nil
        doc._original_text = plan.text
        doc._backend_doc = plan.working_doc
        doc._mutations = {}
        if written then
            doc._base_known = true
            doc._base_text = plan.text
        end
        results[i] = {
            changed = plan.changed,
            mutations = plan.render_result.mutations or {},
            text = plan.text,
            bytes_written = written and #plan.text or 0,
            rebased = plan.rebased or nil,
            backup = (written and plan.backup) or nil,
        }
    end
    return results
end

return commit
