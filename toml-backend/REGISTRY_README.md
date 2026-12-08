# Alter TOML backend

`moonstone/alter-toml` implements Alter’s backend protocol for TOML documents.

```sh
moon add moonstone/alter moonstone/alter-toml
```

```lua
local alter = require("alter")
local toml = require("alter_toml")

local doc = assert(alter.open("tool.toml", { backend = toml }))
doc:at("workspace", "library"):ensure_array():append_unique("./lua")
assert(doc:commit())
```

Edits splice the original text: comments, spacing, quoting (literal strings stay literal), number and date spellings, multi-line strings and arrays, and CRLF line endings survive. Strings are read with their escapes decoded, dotted and quoted keys and arrays of tables are understood, and keys that are not bare are written quoted.

Where new things go: a new key follows the last key of its table (with that key's indentation); under a dotted table (`node.name = ...`) it extends the dotted key; a key under a missing table is written as a dotted key in the nearest existing table; `ensure_object` on a missing table appends a `[header]` section after its parent's block; appending to an array follows its layout (one line, or one element per line); appending a table to an array of tables adds a `[[header]]` item after the last one. Edits inside inline tables re-render that inline value only. Removing a table removes its section and its sub-tables.

Invalid TOML (duplicate keys or tables, unterminated strings, stray text) is a `parse_error`; TOML has no null, so `alter.NULL` is refused. Wrong-kind operations return structured conflicts rather than silently replacing data.
