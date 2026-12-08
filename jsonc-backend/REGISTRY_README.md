# Alter JSONC backend

`moonstone/alter-jsonc` implements Alter’s backend protocol for JSON with line and block comments. It is the appropriate backend for project files such as `.luarc.json` when comment text must survive a semantic update.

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

doc:at("runtime", "plugin"):ensure_array():append_unique("plugin.lua")
assert(doc:commit())
```

Since 0.3 the backend edits by splicing, like `moonstone/alter-json`: comments stay where they are and untouched bytes are kept (`minimal_edits = true`). A comment inside a value that is replaced as a whole goes with it, and a new entry appended to an object or array lands before a comment that follows its last element. Duplicate keys are unsupported.
