# Alter

`moonstone/alter` is the format-neutral host for transactional structured-document edits in Lua. Install it with one backend, for example:

```sh
moon add moonstone/alter moonstone/alter-jsonc
```

```lua
local alter = require("alter")
local jsonc = require("alter_jsonc")

local doc = assert(alter.open(".luarc.json", {
    backend = jsonc,
    create = true,
    default_text = "{}\n",
}))

doc:at("runtime", "plugin")
   :ensure_array()
   :append_unique("plugin.lua")

local result = assert(doc:commit())
```

`at(...)` only navigates. Mutators stage ordered, inspectable data such as `{ kind = "append_unique", path = { "runtime", "plugin" }, value = "plugin.lua" }`. Use `doc:mutations()` for dry runs or logging, `doc:render()` to obtain text without writing, and `doc:rollback()` to discard staged work.

The public LuaCATS contract includes `alter.Backend`, `alter.BackendDocument`, capability data, mutations, conflicts, errors, and commit results. Backend authors can use the dynamic conformance suite:

```lua
require("alter.testing.backend_conformance").run({
    backend = require("my_backend"),
    fixtures = fixtures,
})
```

`alter.open` documents refuse to overwrite a file another writer changed since it was read (error kind `"stale"`), or replay their mutations on the new text with `on_stale = "rebase"`. `backup = true` (or a suffix such as `".modman-bak"`) keeps the previous file. `alter.commit_all(docs)` commits several documents as one transaction and restores already-replaced files when a later replacement fails. `alter.edit(path, opts, fn)` opens, edits and commits in one call.

Valua schemas are used for development-time contract validation and conformance; Alter does not require Valua at runtime.
