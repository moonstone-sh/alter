local alter = require("alter")
local alter_json = require("alter_json")

-- launcher_profiles.json as the official Minecraft launcher writes it:
-- two-space indent, '"key" : value' separators, \u escapes beside raw UTF-8.
-- Shape from modman's tests/launcher_spec.lua and src/modman/launcher.lua.
local LAUNCHER = table.concat({
    '{',
    '  "profiles" : {',
    '    "ww" : {',
    '      "created" : "2024-01-01T00:00:00.000Z",',
    '      "gameDir" : "/games/ww",',
    '      "javaArgs" : "-Xmx6G",',
    '      "lastVersionId" : "fabric-loader-0.20.1-1.16.5",',
    '      "name" : "Caf\\u00e9 \226\152\134",',
    '      "type" : "custom"',
    '    },',
    '    "plain" : {',
    '      "lastVersionId" : "1.21.1",',
    '      "name" : ""',
    '    }',
    '  },',
    '  "settings" : {',
    '    "crashAssistance" : true,',
    '    "enableAdvanced" : false',
    '  },',
    '  "version" : 3',
    '}',
}, "\n")

-- Sodium's config/sodium-options.json, compact (modman tests/options_spec.lua).
local SODIUM = '{"quality":{"weather_quality":"DEFAULT","enable_vignette":true},"advanced":{"cpu_render_ahead_limit":3}}'

local function render(text, edit)
    local doc = assert(alter.parse(text, alter_json))
    edit(doc)
    local out, res = doc:render()
    assert_not_nil(out, res and res.message)
    return out, res
end

local function reparses(text)
    local doc, err = alter.parse(text, alter_json)
    assert_not_nil(doc, "rendered text must parse again: " .. tostring(err and err.message))
    return doc
end

describe("JSON minimal edits (splicing)", function()
    it("adds a launcher profile keeping every other byte and the ' : ' style", function()
        local out = render(LAUNCHER, function(doc)
            doc:at("profiles", "modman-x"):merge({
                name = "X",
                lastVersionId = "1.21.1",
                gameDir = "/games/x",
                resolution = { width = 1280, height = 720 },
            })
        end)
        local insert = table.concat({
            ',',
            '    "modman-x" : {',
            '      "gameDir" : "/games/x",',
            '      "lastVersionId" : "1.21.1",',
            '      "name" : "X",',
            '      "resolution" : {',
            '        "height" : 720,',
            '        "width" : 1280',
            '      }',
            '    }',
        }, "\n")
        local anchor = '      "name" : ""\n    }'
        local at = LAUNCHER:find(anchor, 1, true) + #anchor - 1
        local expected = LAUNCHER:sub(1, at) .. insert .. LAUNCHER:sub(at + 1)
        assert_equal(out, expected)
    end)

    it("updating one field of a profile changes only that value", function()
        local out = render(LAUNCHER, function(doc)
            doc:at("profiles", "ww", "javaArgs"):set("-Xmx8G")
        end)
        local expected = LAUNCHER:gsub('"%-Xmx6G"', '"-Xmx8G"')
        assert_equal(out, expected)
    end)

    it("removing a profile keeps the file valid and the rest unchanged", function()
        local out = render(LAUNCHER, function(doc)
            doc:at("profiles", "plain"):remove()
        end)
        local doc = reparses(out)
        assert_false(doc:at("profiles", "plain"):exists())
        assert_equal(doc:at("profiles", "ww", "type"):get(), "custom")
        assert_match(out, '"type" : "custom"\n    }\n  },\n  "settings" : {', "closing lines kept")
        -- Removing the first entry of an object and the last of the root.
        local out2 = render(LAUNCHER, function(d)
            d:at("profiles", "ww"):remove()
            d:at("version"):remove()
        end)
        local doc2 = reparses(out2)
        assert_true(doc2:at("profiles", "plain"):exists())
        assert_false(doc2:at("version"):exists())
        assert_match(out2, '"enableAdvanced" : false\n  }\n}$')
    end)

    it("decodes \\u escapes and surrogate pairs to UTF-8, keeping their spelling", function()
        local doc = assert(alter.parse(LAUNCHER, alter_json))
        assert_equal(doc:at("profiles", "ww", "name"):get(), "Caf\195\169 \226\152\134")
        local pair = assert(alter.parse('{"g": "\\ud83d\\ude00", "c": "\\u0041\\n"}', alter_json))
        assert_equal(pair:at("g"):get(), "\240\159\152\128")
        assert_equal(pair:at("c"):get(), "A\n")
        local out = render(LAUNCHER, function(d) d:at("version"):set(4) end)
        assert_match(out, '"name" : "Caf\\u00e9 \226\152\134"', "untouched escape kept")
    end)

    it("escapes new strings: quotes, backslashes and control characters; UTF-8 passes through", function()
        local out = render('{}', function(d)
            d:at("s"):set('a"b\\c\n\1\226\152\134')
        end)
        assert_match(out, '"s": "a\\"b\\\\c\\n\\u0001\226\152\134"', out)
        assert_equal(reparses(out):at("s"):get(), 'a"b\\c\n\1\226\152\134')
    end)

    it("sets a nested bool in compact Sodium JSON changing just that token", function()
        local out = render(SODIUM, function(doc)
            doc:at("quality", "enable_vignette"):set(false)
        end)
        assert_equal(out, (SODIUM:gsub('"enable_vignette":true', '"enable_vignette":false')))
        local added = render(SODIUM, function(doc)
            doc:at("advanced", "always_defer_chunk_updates"):set(true)
        end)
        assert_equal(added, (SODIUM:gsub('"cpu_render_ahead_limit":3', '"cpu_render_ahead_limit":3,"always_defer_chunk_updates":true')))
    end)

    it("keeps untouched number spellings and writes new numbers plainly", function()
        local text = '{"a": 1.0, "b": 1e3, "c": 12345678901234567890, "d": -0.5}'
        local out = render(text, function(doc)
            doc:at("e"):set(42)
            doc:at("f"):set(0.1)
            doc:at("g"):set(2 ^ 40)
        end)
        assert_equal(out, '{"a": 1.0, "b": 1e3, "c": 12345678901234567890, "d": -0.5, "e": 42, "f": 0.1, "g": 1099511627776}')
        local same, res = render(text, function(doc)
            doc:at("b"):set(1000)
            doc:at("a"):set(1)
        end)
        assert_equal(same, text, "an equal number keeps its spelling")
        assert_false(res.changed)
    end)

    it("an unchanged set renders byte-identical and reports no change", function()
        local out, res = render(LAUNCHER, function(doc)
            doc:at("profiles", "ww", "name"):set("Caf\195\169 \226\152\134")
            doc:at("settings"):merge({ crashAssistance = true })
            doc:at("profiles", "plain"):ensure_object()
        end)
        assert_equal(out, LAUNCHER)
        assert_false(res.changed)
    end)

    it("merges keys in sorted order whatever the table's hash order", function()
        local outs = {}
        for i = 1, 3 do
            outs[i] = render('{\n  "p": {}\n}\n', function(doc)
                local t = {}
                for _, k in ipairs({ "zeta", "alpha", "mu", "beta", "omega", "kappa" }) do
                    t[k] = i
                end
                doc:at("p"):merge(t)
            end)
        end
        local a, b, m = outs[1]:find('"alpha"'), outs[1]:find('"beta"'), outs[1]:find('"mu"')
        assert_true(a < b and b < m, outs[1])
        assert_equal((outs[2]:gsub("%d", "N")), (outs[1]:gsub("%d", "N")))
        assert_match(outs[1], '^{\n  "p": {\n    "alpha": 1,\n')
    end)

    it("keeps CRLF line endings and a missing final newline", function()
        local text = '{\r\n  "a": 1\r\n}'
        local out = render(text, function(doc) doc:at("b"):set(2) end)
        assert_equal(out, '{\r\n  "a": 1,\r\n  "b": 2\r\n}')
        local fresh = render('{"x": {}}\r\n', function(doc)
            doc:at("x", "y"):set({ 1 })
        end)
        assert_equal(fresh, '{"x": {"y": [1]}}\r\n')
    end)

    it("grows an empty object or a new file multi-line", function()
        assert_equal(render('{}\n', function(d) d:at("a", "b"):set(1) end), '{\n  "a": {\n    "b": 1\n  }\n}\n')
        assert_equal(render('', function(d) d:at("a"):set({ 1, 2 }) end), '{\n  "a": [\n    1,\n    2\n  ]\n}\n')
    end)

    it("rejects malformed input with a parse error", function()
        for _, bad in ipairs({ '{"a" 1}', '{"a": 1 "b": 2}', '{"a": 1} x', '["\\x"]', '{"a": tru}' }) do
            local doc, err = alter.parse(bad, alter_json)
            assert_nil(doc, "should fail: " .. bad)
            assert_equal(err.kind, "parse_error")
        end
    end)
end)
