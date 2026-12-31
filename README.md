# Alter

Alter is a small Lua host for semantic, transactional edits to structured documents. It separates document intent from format-specific syntax: the host stages a deterministic mutation IR, while a selected backend parses, applies, and renders it.

## Packages

| Package | Lua module | Purpose |
| --- | --- | --- |
| `moonstone/alter` | `alter` | Host API, mutation IR, transactions, LuaCATS protocols, and backend conformance tools. |
| `moonstone/alter-json` | `alter_json` | Strict JSON backend. |
| `moonstone/alter-jsonc` | `alter_jsonc` | JSON-with-comments backend. |
| `moonstone/alter-toml` | `alter_toml` | TOML backend. |
| `moonstone/alter-mcoptions` | `alter_mcoptions` | Minecraft `options.txt` (`key:value` lines) backend. |

Install the host and only the backend you need:

```sh
moon add moonstone/alter moonstone/alter-jsonc
```

## Example

```lua
local alter = require("alter")
local jsonc = require("alter_jsonc")

local doc = assert(alter.open(".luarc.json", {
    backend = jsonc,
    create = true,
    default_text = "{}\n",
}))

doc:at("runtime")
   :ensure_object()
   :at("plugin")
   :ensure_array()
   :append_unique(".moonstone/env/share/lua/5.4/valua/tooling/luals/plugin.lua")

local result = assert(doc:commit())
print(result.changed)
```

Navigation never creates data. `at(...)` only creates a cursor; `ensure_*`, `set`, `merge`, `append`, and `append_unique` stage explicit mutations. `render()` produces text without writing, while `commit()` writes atomically when a change is required. Repeating an idempotent edit does not rewrite the file.

## Safe commits

A document from `alter.open` remembers the text it read. `commit()` reads the
file again first: if another writer changed it in between, the commit fails
with an error of kind `"stale"` and writes nothing (the staged mutations stay,
so the caller can retry). With `on_stale = "rebase"` the staged mutations are
replayed on the new text instead, and the result says `rebased = true`. This
narrows the lost-update window to the moment between that re-read and the
replacement; it is not a lock, and a program that rewrites the file after the
commit (Minecraft rewrites `options.txt` when it exits) still wins.

```lua
local result, err = alter.edit(launcher_dir .. "/launcher_profiles.json", {
    backend = json,
    backup = ".modman-bak",   -- keep the previous file beside it
    on_stale = "rebase",
}, function(doc)
    doc:at("profiles", "modman-" .. slug):merge({ name = name, lastVersionId = version_id })
end)
```

`backup = true` keeps `<path>.bak`; a string is used as the suffix. A backup is
written only when the file existed and its text changes.

`alter.commit_all({ doc_a, doc_b, ... })` commits several documents as one
transaction: every document is rendered and checked first, then each new text
goes to a sibling temporary file, and only then are the files replaced in
order. If a replacement fails, the files already replaced get their previous
text back (files the transaction created are removed), temporary files are
deleted, and the `io_error` says whether that restore succeeded
(`err.cause.rolled_back`). A crash in the middle of the replacements can still
leave some files new and some old; each file on its own is always whole.

Filesystem access goes through `opts.fs` (`read_file`, `write_file`, `replace`,
`remove`, `temp_path`; any subset), which tests use to inject failures.

## Architecture and contracts

The host is format-neutral. JSON, JSONC, and TOML syntax, comments, formatting, ordering, and concrete rendering belong to their backends.

Alter publishes LuaCATS for the host and backend protocols. Its protocol data—paths, mutations, capabilities, errors, conflicts, and commit/render results—has Valua schemas used by contract tests and backend conformance. Valua is development and test tooling only: requiring Alter or any backend does not require or load Valua in production.

Third-party backends implement `alter.Backend` and can run the reusable suite:

```lua
local conformance = require("alter.testing.backend_conformance")

conformance.run({
    backend = require("my_backend"),
    fixtures = fixtures,
})
```

## Backend guarantees

| Backend | Comments | Ordering / formatting | Minimal edits |
| --- | --- | --- | --- |
| JSON | Unsupported | Supported | Supported |
| JSONC | Kept in place | Supported | Supported |
| TOML | Kept in place | Supported | Supported |
| Minecraft options | Non-setting lines kept | Supported | Supported (line-local) |

Minimal edits means untouched bytes stay as they were: an edit replaces the
value it changes (and, for a new key, inserts one entry in the surrounding
style). Separators such as the Minecraft launcher's `"key" : value`, escapes
such as `\u00e9`, number spellings such as `1e3` or `7_746`, TOML dates and
multi-line values, and CRLF line endings survive. Setting a value equal to the
current one changes nothing. See each package’s registry README for precise
format notes.

### Native Windows validation

The default file-backed commit uses a Windows flavor helper to replace existing
files through .NET `File.Replace`, invoked with Windows PowerShell. Paths are
encoded as data, including spaces and command metacharacters. Filename encoding
follows the Lua runtime's narrow filesystem APIs. A failed
replacement leaves the destination intact. An injected
`fs.write_file_atomic` implementation still takes precedence.

`tests/platform/native_lifecycle.py` tests a disposable checkout, including edits
and all four Ballad source exports. For local runs, set `MOONSTONE_BIN`,
`BALLAD_SOURCE`, and `VALUA_SOURCE`. The Windows workflow pins the pending
Moonstone and Ballad framework changes. Source archives include the Windows
flavor; the current host determines file replacement behavior.

## Lua flavors

The editing core and all four backends run on Lua 5.1–5.5 and LuaJIT 2.1. File replacement has a Windows host variant, with an untagged POSIX implementation; see Moonstone's `docs/PROJECT_ENVIRONMENT.md`, "Flavors". Version differences are handled with neutral idioms such as `local unpack = table.unpack or unpack`. Run `lua test_all.lua` under each interpreter before a release; add a variant (always beside a working untagged file) only for code that cannot be written once for every Lua.

## Working from source with Moonstone Next

Use a Ballad build with `moonstone.child` support. Each backend has its own manifest and lock. The root partiture collects five packages under `dist/suite`.

```sh
moon sync
sh scripts/sync-local-packages.sh
moon run test_all.lua
moon exec -- ballad play partiture.lua
```
