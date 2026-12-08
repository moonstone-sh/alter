# Alter Minecraft options backend

`moonstone/alter-mcoptions` implements Alter’s backend protocol for Minecraft's
`options.txt`: one `key:value` setting per line.

```sh
moon add moonstone/alter moonstone/alter-mcoptions
```

```lua
local alter = require("alter")
local mcoptions = require("alter_mcoptions")

local result, err = alter.edit(game_dir .. "/options.txt", {
    backend = mcoptions,
    create = true,
}, function(doc)
    doc:at("renderDistance"):set(12)
    doc:at("renderClouds"):set('"fast"') -- values are the file's text, quotes included
end)
```

The document is flat: a path is one key (`key_key.attack` is a key, not a
path), and every value is the text after the first `:` on its line, exactly as
written (`lastServer:mc.example.org:25565` reads `mc.example.org:25565`).
Encoding decisions such as Minecraft 1.19+ quoting some values as JSON strings
stay with the caller. Numbers and booleans are written as text (`12`, `0.5`,
`true`); tables are refused.

Edits are line-local. A changed key keeps its line, position and line ending;
lines that are not settings, and repeated keys after the first, are kept byte
for byte and never read; new keys go at the end with the file's line ending
(CRLF is kept); `remove` drops every line of the key. Nesting and arrays are
structured conflicts. The backend passes the flat variant of the conformance
suite (`conformance.run({ backend = ..., flat = true, ... })`).
