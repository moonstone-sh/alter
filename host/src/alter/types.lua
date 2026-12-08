---@meta

---The serialisable path used by Alter's mutation protocol. Array indexes are
---one-based, matching Lua arrays.
---@alias alter.PathSegment string|integer
---@alias alter.Path alter.PathSegment[]

---@alias alter.MutationKind
---| '"set"'
---| '"remove"'
---| '"ensure"'
---| '"ensure_object"'
---| '"ensure_array"'
---| '"merge"'
---| '"append"'
---| '"append_unique"'

---@class alter.Mutation
---@field kind alter.MutationKind
---@field path alter.Path
---@field value? any
---@field deep? boolean
---@field key? string

---@class alter.BackendCapabilities
---@field comments boolean
---@field ordering boolean
---@field formatting boolean
---@field duplicate_keys boolean
---@field minimal_edits boolean

---@class alter.BackendDescriptor
---@field name string
---@field capabilities alter.BackendCapabilities

---@class alter.Conflict
---@field kind '"conflict"'
---@field path alter.Path
---@field expected string
---@field actual string
---@field message string

---@class alter.Error
---@field kind string
---@field message string
---@field path? alter.Path
---@field cause? any

---@class alter.CommitResult
---@field changed boolean
---@field mutations alter.Mutation[]
---@field text string
---@field bytes_written integer
---@field rebased? boolean true when staged mutations were replayed on text another writer left on disk
---@field backup? string path of the backup written before replacing the file

---@class alter.RenderResult
---@field changed boolean
---@field mutations alter.Mutation[]
---@field text string

---@class alter.BackendDocument
---@field resolve fun(self: alter.BackendDocument, path: alter.Path): any|nil
---@field kind_at fun(self: alter.BackendDocument, path: alter.Path): string|nil
---@field value_at fun(self: alter.BackendDocument, path: alter.Path): any
---@field apply fun(self: alter.BackendDocument, mutation: alter.Mutation): true|nil, alter.Error|alter.Conflict|nil
---@field render fun(self: alter.BackendDocument): string
---@field clone fun(self: alter.BackendDocument): alter.BackendDocument

---@class alter.Backend: alter.BackendDescriptor
---@field name string
---@field capabilities alter.BackendCapabilities
---@field parse fun(text: string, opts?: table): alter.BackendDocument|nil, alter.Error|nil

---Filesystem operations used by alter.open and commits. Inject any subset
---through `fs`; missing operations use the defaults. None of them raises.
---@class alter.FileSystem
---@field read_file? fun(path: string): string|nil, string|nil nil when the file does not exist
---@field write_file? fun(path: string, text: string): true|nil, string|nil
---@field replace? fun(source: string, destination: string): true|nil, string|nil replace without a missing-file gap
---@field remove? fun(path: string): true|nil, string|nil
---@field temp_path? fun(path: string): string sibling temporary path
---@field write_file_atomic? fun(path: string, text: string): boolean|nil, string|nil replaces write_file + replace when given

---@alias alter.OnStale
---| '"error"' # refuse the commit with a "stale" error (default)
---| '"rebase"' # replay the staged mutations on the file's new text

---@class alter.CommitOptions
---@field backup? boolean|string keep the previous file: true for "<path>.bak", or a suffix such as ".modman-bak"
---@field on_stale? alter.OnStale what to do when the file changed since it was read
---@field fs? alter.FileSystem

---@class alter.ParseOptions
---@field filepath? string
---@field fs? alter.FileSystem
---@field default_text? string
---@field backup? boolean|string default for commits, see alter.CommitOptions
---@field on_stale? alter.OnStale default for commits, see alter.CommitOptions

---@class alter.OpenOptions: alter.ParseOptions
---@field backend alter.Backend
---@field create? boolean

---@class alter.Document
---@field at fun(self: alter.Document, ...: alter.PathSegment): alter.Cursor
---@field kind_at fun(self: alter.Document, path: alter.Path): string
---@field value_at fun(self: alter.Document, path: alter.Path): any
---@field stage fun(self: alter.Document, mutation: alter.Mutation): alter.Document
---@field mutations fun(self: alter.Document): alter.Mutation[]
---@field clear_mutations fun(self: alter.Document): alter.Document
---@field rollback fun(self: alter.Document): alter.Document
---@field changed fun(self: alter.Document): boolean
---@field render fun(self: alter.Document): string|nil, alter.RenderResult|alter.Error, alter.BackendDocument|nil
---@field filepath fun(self: alter.Document): string|nil
---@field commit fun(self: alter.Document, opts?: alter.CommitOptions): alter.CommitResult|nil, alter.Error|alter.Conflict|nil

---@class alter.Cursor
---@field at fun(self: alter.Cursor, ...: alter.PathSegment): alter.Cursor
---@field path fun(self: alter.Cursor): alter.Path
---@field doc fun(self: alter.Cursor): alter.Document
---@field exists fun(self: alter.Cursor): boolean
---@field kind fun(self: alter.Cursor): string
---@field get fun(self: alter.Cursor): any
---@field set fun(self: alter.Cursor, value: any): alter.Cursor
---@field remove fun(self: alter.Cursor): alter.Cursor
---@field ensure fun(self: alter.Cursor, value: any): alter.Cursor
---@field ensure_object fun(self: alter.Cursor): alter.Cursor
---@field ensure_array fun(self: alter.Cursor): alter.Cursor
---@field merge fun(self: alter.Cursor, value: table, opts?: { deep?: boolean }): alter.Cursor
---@field append fun(self: alter.Cursor, value: any): alter.Cursor
---@field append_unique fun(self: alter.Cursor, value: any, key?: string): alter.Cursor

---@class alter.Module
---@field _VERSION string
---@field NULL table
---@field parse fun(text: string, backend: alter.Backend, opts?: alter.ParseOptions): alter.Document|nil, alter.Error|nil
---@field create fun(backend: alter.Backend, opts?: alter.ParseOptions): alter.Document|nil, alter.Error|nil
---@field open fun(filepath: string, opts: alter.OpenOptions): alter.Document|nil, alter.Error|nil
---@field commit_all fun(docs: alter.Document[], opts?: alter.CommitOptions): alter.CommitResult[]|nil, alter.Error|alter.Conflict|nil
---@field edit fun(filepath: string, opts: alter.OpenOptions, fn: fun(doc: alter.Document): boolean|nil): alter.CommitResult|nil, alter.Error|alter.Conflict|nil

return {}
