# Alter JSON backend

`moonstone/alter-json` implements Alter’s backend protocol for strict JSON.

```sh
moon add moonstone/alter moonstone/alter-json
```

```lua
local alter = require("alter")
local json = require("alter_json")

local doc = assert(alter.parse('{"workspace":{"library":[]}}', json))
doc:at("workspace", "library"):append_unique("./lua")
print(assert(doc:render()))
```

The backend supports objects, arrays, scalars, nested mutations, deterministic staged operations, idempotent `append_unique`, and structured wrong-kind conflicts.

It accepts strict JSON only (trailing commas are tolerated and kept); malformed input is a `parse_error`. JSON comments are unsupported, duplicate keys are not preserved (the first one is read), and input using JSONC syntax should use `moonstone/alter-jsonc` instead.

Edits splice the original text: untouched values keep their bytes, including separators such as `"key" : value`, indentation, `\u` escapes (decoded to UTF-8 when read) and number spellings such as `1e3`. New entries copy the indentation and separator of their siblings; new objects are written in the file's style with keys in sorted order. Setting a value equal to the current one changes nothing. NaN and infinities are written as `null`.
