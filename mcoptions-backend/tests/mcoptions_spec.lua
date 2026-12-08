-- Fixtures follow modman's own tests (tests/options_spec.lua and
-- tests/options_e2e.py in moonstone-sh/modman), never a real Minecraft folder.
local alter = require("alter")
local backend = require("alter_mcoptions")

local function fixture(name)
    for _, dir in ipairs({ "tests/fixtures/", "mcoptions-backend/tests/fixtures/" }) do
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
    local doc = assert(alter.parse(text, backend))
    fn(doc)
    local out, res = doc:render()
    assert(out, res and res.message)
    return out, res
end

describe("Minecraft options.txt: reading", function()
    it("reads values as the text after the first ':'", function()
        local doc = assert(alter.parse(fixture("options.txt"), backend))
        assert_equal(doc:at("version"):get(), "3465")
        assert_equal(doc:at("renderClouds"):get(), '"true"', "JSON quoting is the caller's business")
        assert_equal(doc:at("resourcePacks"):get(), '["vanilla","file/Faithful.zip"]')
        assert_equal(doc:at("lastServer"):get(), "mc.example.org:25565", "later colons belong to the value")
        assert_equal(doc:at("key_key.attack"):get(), "key.mouse.left", "dots are part of the key, not a path")
        assert_equal(doc:at("# a line the game would not write"):kind(), "none")
        assert_equal(doc:at("missing"):kind(), "none")
        assert_equal(doc:at("fov"):kind(), "string")
    end)

    it("first occurrence wins; duplicates are kept but not read", function()
        local doc = assert(alter.parse("fov:70\nfov:90\n", backend))
        assert_equal(doc:at("fov"):get(), "70")
    end)

    it("lists settings in file order", function()
        local doc = assert(alter.parse("b:1\nnote\na:2\nb:3\n", backend))
        local all = doc:at():get()
        assert_equal(all.a, "2")
        assert_equal(all.b, "1")
        local entries = backend.parse("b:1\nnote\na:2\nb:3\n"):entries()
        assert_equal(#entries, 2)
        assert_equal(entries[1].key, "b")
        assert_equal(entries[2].key, "a")
    end)
end)

describe("Minecraft options.txt: line-preserving edits", function()
    it("an unedited file renders byte-identical", function()
        local text = fixture("options.txt")
        local out, res = edit(text, function() end)
        assert_equal(out, text)
        assert_false(res.changed)
    end)

    it("changing a key touches only its line", function()
        local text = fixture("options.txt")
        local out = edit(text, function(doc)
            doc:at("graphicsMode"):set("2")
            doc:at("renderClouds"):set('"fast"')
        end)
        local expected = text:gsub("graphicsMode:1", "graphicsMode:2"):gsub('renderClouds:"true"', 'renderClouds:"fast"')
        assert_equal(out, expected)
    end)

    it("matches modman's options.apply example (order kept, new keys at the end)", function()
        local out = edit('graphicsMode:1\n# odd line\nrenderClouds:"true"\nzzz:1\n', function(doc)
            doc:at("renderClouds"):set('"fast"')
            doc:at("graphicsMode"):set("2")
            doc:at("particles"):set("1")
        end)
        assert_equal(out, 'graphicsMode:2\n# odd line\nrenderClouds:"fast"\nzzz:1\nparticles:1\n')
    end)

    it("setting the same value is not a change", function()
        local text = fixture("options.txt")
        local _, res = edit(text, function(doc)
            doc:at("fov"):set("0.25")
            doc:at("renderDistance"):set(12)
            doc:at("ao"):set(true)
        end)
        assert_false(res.changed)
    end)

    it("numbers and booleans are written as text", function()
        local out = edit("", function(doc)
            doc:at("renderDistance"):set(12)
            doc:at("gamma"):set(0.5)
            doc:at("ao"):set(false)
        end)
        assert_equal(out, "renderDistance:12\ngamma:0.5\nao:false\n")
    end)

    it("keeps CRLF line endings and uses them for new keys", function()
        local out = edit("a:1\r\nb:2\r\n", function(doc)
            doc:at("b"):set("3")
            doc:at("c"):set("4")
        end)
        assert_equal(out, "a:1\r\nb:3\r\nc:4\r\n")
    end)

    it("gives a last line without a newline one before appending", function()
        local out = edit("a:1", function(doc) doc:at("b"):set("2") end)
        assert_equal(out, "a:1\nb:2\n")
        out = edit("a:1", function(doc) doc:at("a"):set("2") end)
        assert_equal(out, "a:2", "an edited last line keeps its (missing) ending")
    end)

    it("edits the first occurrence of a duplicated key and keeps the duplicate", function()
        local out = edit("fov:70\nx:1\nfov:90\n", function(doc) doc:at("fov"):set("80") end)
        assert_equal(out, "fov:80\nx:1\nfov:90\n")
    end)

    it("remove drops every line of the key", function()
        local out = edit("fov:70\nx:1\nfov:90\n", function(doc) doc:at("fov"):remove() end)
        assert_equal(out, "x:1\n")
        out = edit("x:1\n", function(doc) doc:at("missing"):remove() end)
        assert_equal(out, "x:1\n")
    end)

    it("merge at the root applies keys in a deterministic order", function()
        local out = edit("", function(doc)
            doc:at():merge({ zeta = "1", alpha = "2", mid = "3" })
        end)
        assert_equal(out, "alpha:2\nmid:3\nzeta:1\n")
    end)

    it("ensure only sets missing keys", function()
        local out = edit("fov:70\n", function(doc)
            doc:at("fov"):ensure("90")
            doc:at("gamma"):ensure("0.5")
        end)
        assert_equal(out, "fov:70\ngamma:0.5\n")
    end)

    it("refuses keys and values the format cannot hold", function()
        for _, stage in ipairs({
            function(doc) doc:at("bad:key"):set("1") end,
            function(doc) doc:at("k"):set("two\nlines") end,
            function(doc) doc:at("k"):set({ 1, 2 }) end,
        }) do
            local doc = assert(alter.parse("", backend))
            stage(doc)
            local out, err = doc:render()
            assert_nil(out)
            assert_true(err.kind == "invalid_key" or err.kind == "invalid_value", err.kind)
        end
    end)
end)

describe("Minecraft options.txt: on disk", function()
    it("commits atomically, refuses a file the game rewrote meanwhile, and rebases on request", function()
        local path = os.tmpname()
        local f = assert(io.open(path, "wb"))
        f:write("fov:70\nrenderDistance:12\n")
        f:close()

        local doc = assert(alter.open(path, { backend = backend }))
        doc:at("renderDistance"):set("16")
        -- Minecraft exits and writes its own options.txt in between.
        f = assert(io.open(path, "wb"))
        f:write("fov:90\nrenderDistance:12\nnarrator:0\n")
        f:close()

        local res, err = doc:commit()
        assert_nil(res)
        assert_equal(err.kind, "stale")

        res = assert(doc:commit({ on_stale = "rebase" }))
        assert_true(res.rebased)
        assert_equal(res.text, "fov:90\nrenderDistance:16\nnarrator:0\n")
        os.remove(path)
    end)
end)
