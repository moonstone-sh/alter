-- The modman fixture follows modman's tests/config_spec.lua (its settings
-- file), not a real user's file.
local alter = require("alter")
local toml = require("alter_toml")

local function fixture(name)
    for _, dir in ipairs({ "tests/fixtures/", "toml-backend/tests/fixtures/" }) do
        local f = io.open(dir .. name, "rb")
        if f then
            local text = f:read("*a")
            f:close()
            return text
        end
    end
    error("fixture not found: " .. name)
end

local function edit(text, fn)
    local doc = assert(alter.parse(text, toml))
    fn(doc)
    local out, res = doc:render()
    assert(out, res and res.message)
    -- Whatever we write must parse again.
    assert(alter.parse(out, toml), "rendered TOML must parse")
    return out, res
end

local function replace_once(text, old, new)
    local i = assert(text:find(old, 1, true), "fixture lacks " .. old)
    return text:sub(1, i - 1) .. new .. text:sub(i + #old)
end

describe("TOML: reading", function()
    it("reads modman's settings file", function()
        local doc = assert(alter.parse(fixture("modman-config.toml"), toml))
        assert_equal(doc:at("node", "name"):get(), "desk", "dotted key, literal string")
        assert_equal(doc:at("peer", "port"):get(), 7746, "underscores in numbers")
        assert_equal(doc:at("desktop", "sound"):get(), false)
        assert_equal(doc:at("desktop", "resource_pack"):get(), "C:\\packs\\x.zip", "escapes decoded")
        assert_equal(doc:at("desktop", "unicode"):get(), "caf\195\169", "\\u escapes are UTF-8")
        assert_equal(doc:at("node"):kind(), "object")
    end)

    it("reads multi-line strings, multi-line arrays, dates and special numbers", function()
        local doc = assert(alter.parse(table.concat({
            'a = """',
            'hello # not a comment',
            'world"""',
            "b = [",
            "  1,  # one",
            "  2,",
            "]",
            "when = 1979-05-27T07:32:00Z",
            "day = 1979-05-27",
            "hex = 0xff",
            "big = 1_000",
            "f = 6.5e2",
            "lit = '''raw \\n'''",
            "",
        }, "\n"), toml))
        assert_equal(doc:at("a"):get(), "hello # not a comment\nworld")
        assert_equal(doc:at("b"):get()[2], 2)
        assert_equal(doc:at("when"):get(), "1979-05-27T07:32:00Z")
        assert_equal(doc:at("when"):kind(), "datetime")
        assert_equal(doc:at("day"):get(), "1979-05-27")
        assert_equal(doc:at("hex"):get(), 255)
        assert_equal(doc:at("big"):get(), 1000)
        assert_equal(doc:at("f"):get(), 650)
        assert_equal(doc:at("lit"):get(), "raw \\n")
    end)

    it("reads arrays of tables and quoted keys", function()
        local doc = assert(alter.parse('[[registries]]\nname = "a"\n[[registries]]\nname = "b"\n[deps]\n"moonstone/valua" = "^0.3"\n', toml))
        assert_equal(doc:at("registries"):kind(), "array")
        assert_equal(doc:at("registries", 2, "name"):get(), "b")
        assert_equal(doc:at("deps", "moonstone/valua"):get(), "^0.3")
    end)

    it("refuses invalid TOML with a parse error", function()
        for _, bad in ipairs({ "[peer\n", 'name = "open\n', "a = 1\na = 2\n", "just words\n", "x = 1 y\n", "[a]\n[a]\n" }) do
            local doc, err = alter.parse(bad, toml)
            assert_nil(doc, bad)
            assert_equal(err.kind, "parse_error")
        end
    end)
end)

describe("TOML: lossless edits", function()
    it("an unedited document renders byte-identical", function()
        local text = fixture("modman-config.toml")
        local out, res = edit(text, function() end)
        assert_equal(out, text)
        assert_false(res.changed)
    end)

    it("changing a value touches only the value: spacing and the comment stay", function()
        local text = fixture("modman-config.toml")
        local out = edit(text, function(doc) doc:at("peer", "port"):set(2) end)
        assert_equal(out, replace_once(text, "port = 7_746  # the port", "port = 2  # the port"))
    end)

    it("keeps literal strings literal and escapes basic strings", function()
        local text = fixture("modman-config.toml")
        local out = edit(text, function(doc)
            doc:at("node", "name"):set("laptop")
            doc:at("desktop", "resource_pack"):set('D:\\packs\\"y".zip')
        end)
        local expected = replace_once(text, "node.name = 'desk'", "node.name = 'laptop'")
        expected = replace_once(expected, 'resource_pack = "C:\\\\packs\\\\x.zip"', 'resource_pack = "D:\\\\packs\\\\\\"y\\".zip"')
        assert_equal(out, expected)
        local doc = assert(alter.parse(out, toml))
        assert_equal(doc:at("desktop", "resource_pack"):get(), 'D:\\packs\\"y".zip', "round-trips")
    end)

    it("setting an equal value changes nothing (7_746 stays 7_746)", function()
        local text = fixture("modman-config.toml")
        local _, res = edit(text, function(doc)
            doc:at("peer", "port"):set(7746)
            doc:at("desktop", "sound"):set(false)
            doc:at("desktop", "unicode"):set("caf\195\169")
        end)
        assert_false(res.changed)
    end)

    it("a new key goes after the last key of its table, before blank lines and the next table", function()
        local text = fixture("modman-config.toml")
        local out = edit(text, function(doc) doc:at("peer", "host2"):set("10.0.0.2") end)
        assert_equal(out, replace_once(text, "port = 7_746  # the port\n", 'port = 7_746  # the port\nhost2 = "10.0.0.2"\n'))
    end)

    it("a new key in a dotted table extends the dotted key", function()
        local text = fixture("modman-config.toml")
        local out = edit(text, function(doc) doc:at("node", "id"):set(3) end)
        assert_equal(out, replace_once(text, "node.name = 'desk'  # literal string\n", "node.name = 'desk'  # literal string\nnode.id = 3\n"))
    end)

    it("a new table is appended as a section, keeping the file's line endings", function()
        local out = edit("[peer]\r\nport = 1\r\n", function(doc)
            doc:at("snapshots"):ensure_object():at("repository"):set("/srv/restic")
            doc:at("peer", "port"):set(2)
        end)
        assert_equal(out, '[peer]\r\nport = 2\r\n\r\n[snapshots]\r\nrepository = "/srv/restic"\r\n')
    end)

    it("setting a key under a missing table uses a dotted key in the nearest table", function()
        local out = edit("[a]\nx = 1\n", function(doc) doc:at("a", "b", "c"):set(true) end)
        assert_equal(out, "[a]\nx = 1\nb.c = true\n")
    end)

    it("dates, hex and other spellings survive edits elsewhere", function()
        local text = "when = 1979-05-27T07:32:00Z\nhex = 0xff\nbig = 1_000\nf = 6.5e2\nx = 1\n"
        local out = edit(text, function(doc) doc:at("x"):set(2) end)
        assert_equal(out, "when = 1979-05-27T07:32:00Z\nhex = 0xff\nbig = 1_000\nf = 6.5e2\nx = 2\n")
    end)

    it("multi-line strings and arrays survive edits elsewhere; appends follow the array's layout", function()
        local text = 'a = """\nhello # no\n"""\nb = [\n  1,  # one\n  2,\n]\nc = [1, 2]\n'
        local out = edit(text, function(doc)
            doc:at("b"):append(3)
            doc:at("c"):append(3)
        end)
        assert_equal(out, 'a = """\nhello # no\n"""\nb = [\n  1,  # one\n  2,\n  3,\n]\nc = [1, 2, 3]\n')
    end)

    it("removes a key's line and nothing else", function()
        local text = fixture("modman-config.toml")
        local out = edit(text, function(doc) doc:at("peer", "host"):remove() end)
        assert_equal(out, replace_once(text, 'host = "0.0.0.0"\n', ""))
    end)

    it("removes a whole table section with its sub-tables", function()
        local out = edit("[a]\nx = 1\n[a.b]\ny = 2\n[c]\nz = 3\n", function(doc) doc:at("a"):remove() end)
        assert_equal(out, "[c]\nz = 3\n")
    end)

    it("removes array elements keeping the array valid", function()
        local out = edit("a = [1, 2, 3]\nb = [\n  1,\n  2,\n]\nc = [1]\n", function(doc)
            doc:at("a", 2):remove()
            doc:at("b", 2):remove()
            doc:at("c", 1):remove()
        end)
        assert_equal(out, "a = [1, 3]\nb = [\n  1,\n]\nc = []\n")
    end)

    it("appends an array-of-tables item after the last one", function()
        local out = edit('[[registries]]\nname = "a"\n\n[other]\nx = 1\n', function(doc)
            doc:at("registries"):append_unique({ name = "b", url = "https://x" }, "name")
            doc:at("registries"):append_unique({ name = "a" }, "name")
        end)
        assert_equal(out, '[[registries]]\nname = "a"\n\n[[registries]]\nname = "b"\nurl = "https://x"\n\n[other]\nx = 1\n')
    end)

    it("edits inside inline tables re-render only that value", function()
        local out = edit("# c\npoint = { x = 1, y = 2 }  # keep\nz = 0\n", function(doc)
            doc:at("point", "z"):set(3)
        end)
        assert_equal(out, "# c\npoint = { x = 1, y = 2, z = 3 }  # keep\nz = 0\n")
    end)

    it("merge writes keys in a deterministic order", function()
        local out = edit("[t]\n", function(doc) doc:at("t"):merge({ zeta = 1, alpha = 2, mid = 3 }) end)
        assert_equal(out, "[t]\nalpha = 2\nmid = 3\nzeta = 1\n")
    end)

    it("quotes keys that are not bare", function()
        local out = edit("[dependencies]\n", function(doc) doc:at("dependencies", "moonstone/valua"):set("^0.3.5") end)
        assert_equal(out, '[dependencies]\n"moonstone/valua" = "^0.3.5"\n')
    end)

    it("refuses values TOML cannot hold", function()
        local doc = assert(alter.parse("", toml))
        doc:at("x"):set(alter.NULL)
        local out, err = doc:render()
        assert_nil(out)
        assert_equal(err.kind, "invalid_value")
    end)

    it("a key in a file without a final newline starts on its own line", function()
        local out = edit("[a]\nx = 1", function(doc) doc:at("a", "y"):set(2) end)
        assert_equal(out, "[a]\nx = 1\ny = 2\n")
    end)
end)
