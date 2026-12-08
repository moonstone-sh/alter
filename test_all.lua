package.path = "host/src/?.lua;host/src/?/init.lua;host/?.lua;host/?/init.lua;host/contracts/?.lua;host/contracts/?/init.lua;host/tests/?.lua;json-backend/src/?.lua;json-backend/src/?/init.lua;json-backend/tests/?.lua;jsonc-backend/src/?.lua;jsonc-backend/src/?/init.lua;toml-backend/src/?.lua;toml-backend/src/?/init.lua;toml-backend/tests/?.lua;mcoptions-backend/src/?.lua;mcoptions-backend/src/?/init.lua;mcoptions-backend/tests/?.lua;tests/?.lua;host/.moonstone/env/share/lua/5.4/?.lua;host/.moonstone/env/share/lua/5.4/?/init.lua;../valua/src/?.lua;../valua/src/?/init.lua;" .. package.path

print("==========================================================")
print("             RUNNING ALL ALTER TEST SUITES                ")
print("==========================================================")

-- Helper test runner
local passed = 0
local failed = 0
local errors = {}
local current_suite = ""

function describe(name, fn)
    current_suite = name
    print("\n--- " .. name .. " ---")
    fn()
end

function it(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("  ✓ " .. name)
    else
        failed = failed + 1
        print("  ✗ " .. name)
        table.insert(errors, "[" .. current_suite .. "] " .. name .. ":\n    " .. tostring(err))
    end
end

function assert_equal(actual, expected, msg)
    if actual ~= expected then
        error((msg or "Assertion failed") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

function assert_true(cond, msg)
    if not cond then
        error(msg or "Expected true, got false/nil", 2)
    end
end

function assert_false(cond, msg)
    if cond then
        error(msg or "Expected false, got true", 2)
    end
end

function assert_nil(val, msg)
    if val ~= nil then
        error(msg or ("Expected nil, got " .. tostring(val)), 2)
    end
end

function assert_not_nil(val, msg)
    if val == nil then
        error(msg or "Expected non-nil value", 2)
    end
end

function assert_match(str, pattern, msg)
    if type(str) ~= "string" or not str:find(pattern) then
        error(msg or (string.format("Expected string '%s' to match pattern '%s'", tostring(str), pattern)), 2)
    end
end

function assert_error(fn, msg)
    local ok, err = pcall(fn)
    if ok then
        error(msg or "Expected function to raise error", 2)
    end
end

local function run_spec(spec_path)
    local ok, mod = pcall(require, spec_path)
    if not ok then
        failed = failed + 1
        table.insert(errors, "[Load Failure] " .. spec_path .. ":\n    " .. tostring(mod))
        print("  ✗ Failed to load " .. spec_path .. ": " .. tostring(mod))
        return
    end
    if type(mod) == "table" and type(mod.run) == "function" then
        describe(spec_path, function()
            local res = mod.run()
        end)
    end
end

print("=== 1. Alter Host Specs ===")
run_spec("host.document_spec")
run_spec("host.navigation_spec")
run_spec("host.conflict_spec")
run_spec("host.transaction_spec")
run_spec("contracts.schemas_spec")
run_spec("contracts.luacats_sync_spec")
run_spec("isolation.runtime_dep_spec")

print("\n=== 2. JSON Backend Specs ===")
run_spec("json-backend.tests.conformance_spec")
run_spec("json-backend.tests.json_specific_spec")
run_spec("json-backend.tests.minimal_edit_spec")
run_spec("json-backend.tests.isolation_spec")

print("\n=== 3. TOML Backend Specs ===")
run_spec("toml-backend.tests.conformance_spec")
run_spec("toml-backend.tests.toml_specific_spec")
run_spec("toml-backend.tests.toml_lossless_spec")
run_spec("toml-backend.tests.isolation_spec")

print("\n=== 3a. Minecraft options Backend Specs ===")
run_spec("mcoptions-backend.tests.conformance_spec")
run_spec("mcoptions-backend.tests.mcoptions_spec")
run_spec("mcoptions-backend.tests.isolation_spec")

print("\n=== 3b. JSONC Backend Specs ===")
do
    local ok, err = pcall(dofile, "jsonc-backend/tests/runner.lua")
    if not ok then
        failed = failed + 1
        table.insert(errors, "[JSONC Backend] " .. tostring(err))
        print("  ✗ JSONC backend: " .. tostring(err))
    end
end

print("\n=== 4. Mission Scenario Integration Test (.luarc.json & moonstone.toml) ===")
local alter = require("alter")
local json = require("alter_json")
local toml = require("alter_toml")

describe("End-to-End Real Document Mutations", function()
    it("mutates .luarc.json idempotently", function()
        local luarc_sample = '{\n  "workspace": {}\n}\n'
        local luarc_doc = alter.parse(luarc_sample, json)

        luarc_doc:at("runtime")
           :ensure_object()
           :at("plugin")
           :set("/path/to/plugin.lua")

        luarc_doc:at("workspace")
           :ensure_object()
           :at("library")
           :ensure_array()
           :append_unique("/path/to/lib")

        local res1 = luarc_doc:commit()
        assert_true(res1.changed)
        assert_match(res1.text, "/path/to/plugin.lua")
        assert_match(res1.text, "/path/to/lib")

        -- Second run on result text
        local luarc_doc2 = alter.parse(res1.text, json)
        luarc_doc2:at("runtime")
           :ensure_object()
           :at("plugin")
           :set("/path/to/plugin.lua")

        luarc_doc2:at("workspace")
           :ensure_object()
           :at("library")
           :ensure_array()
           :append_unique("/path/to/lib")

        local res2 = luarc_doc2:commit()
        assert_false(res2.changed, "Second commit must report changed = false")
        assert_equal(res2.bytes_written, 0, "No bytes written on idempotent second run")
    end)

    it("mutates moonstone.toml preserving comments and structure idempotently", function()
        local toml_sample = '# Manifest\n[package]\nname = "my-lib"\nversion = "0.1.0"\n\n[dependencies]\n'
        local doc = alter.parse(toml_sample, toml)

        doc:at("dependencies", "moonstone/valua"):set("^0.2.2")
        doc:at("package", "version"):set("0.2.0")

        local res1 = doc:commit()
        assert_true(res1.changed)
        assert_match(res1.text, "# Manifest")
        assert_match(res1.text, 'version = "0.2.0"')
        -- '/' is not allowed in a bare key: the key must be quoted.
        assert_match(res1.text, '"moonstone/valua" = "%^0.2.2"')

        -- Second run on result text
        local doc2 = alter.parse(res1.text, toml)
        doc2:at("dependencies", "moonstone/valua"):set("^0.2.2")
        doc2:at("package", "version"):set("0.2.0")

        local res2 = doc2:commit()
        assert_false(res2.changed, "Second commit must report changed = false")
        assert_equal(res2.bytes_written, 0)
    end)
end)

print("\n=== 5. modman scenarios (fixtures follow modman's tests, not a real .minecraft) ===")
describe("modman: options.txt + Sodium JSON + launcher profile in one transaction", function()
    local mcoptions = require("alter_mcoptions")
    local function tmp(tag)
        local p = os.tmpname()
        os.remove(p)
        return p .. "-modman-" .. tag
    end
    local function write(path, text)
        local f = assert(io.open(path, "wb")); f:write(text); f:close()
    end
    local function read(path)
        local f = io.open(path, "rb"); if not f then return nil end
        local t = f:read("*a"); f:close(); return t
    end
    local OPTIONS = 'version:3465\nao:true\nrenderClouds:"true"\n# a line the game would not write\nlastServer:mc.example.org:25565\n'
    local SODIUM = '{"quality":{"weather_quality":"DEFAULT","enable_vignette":true},"advanced":{"cpu_render_ahead_limit":3}}'
    local PROFILES = '{\n  "profiles" : {\n    "ww" : {\n      "lastVersionId" : "fabric-loader-0.20.1-1.16.5",\n      "name" : "Witchcraft"\n    }\n  },\n  "settings" : {},\n  "version" : 3\n}'

    local function stage(paths, fs)
        local opts_doc = assert(alter.open(paths.options, { backend = mcoptions, fs = fs }))
        opts_doc:at("renderClouds"):set('"fast"')
        opts_doc:at("particles"):set(1)
        local sodium = assert(alter.open(paths.sodium, { backend = json, fs = fs }))
        sodium:at("quality", "enable_vignette"):set(false)
        local profiles = assert(alter.open(paths.profiles, { backend = json, fs = fs, backup = ".modman-bak" }))
        profiles:at("profiles", "modman-fx"):merge({ name = "FX", lastVersionId = "1.21.1", type = "custom" })
        return { opts_doc, sodium, profiles }
    end

    it("commits all three and keeps every untouched byte", function()
        local paths = { options = tmp("options.txt"), sodium = tmp("sodium.json"), profiles = tmp("profiles.json") }
        write(paths.options, OPTIONS); write(paths.sodium, SODIUM); write(paths.profiles, PROFILES)
        local results = assert(alter.commit_all(stage(paths)))
        assert_equal(read(paths.options), 'version:3465\nao:true\nrenderClouds:"fast"\n# a line the game would not write\nlastServer:mc.example.org:25565\nparticles:1\n')
        assert_equal(read(paths.sodium), SODIUM:gsub('"enable_vignette":true', '"enable_vignette":false'))
        assert_equal(read(paths.profiles .. ".modman-bak"), PROFILES)
        assert_equal(results[3].backup, paths.profiles .. ".modman-bak")
        local text = read(paths.profiles)
        assert_true(text:find('"ww" : {', 1, true) ~= nil, "other profiles keep the launcher's style")
        assert_true(text:find('"modman-fx" : {', 1, true) ~= nil, "the new profile follows it")
        for _, p in pairs(paths) do os.remove(p) end
        os.remove(paths.profiles .. ".modman-bak")
    end)

    it("restores options.txt and Sodium when the launcher file cannot be replaced", function()
        local paths = { options = tmp("options2.txt"), sodium = tmp("sodium2.json"), profiles = tmp("profiles2.json") }
        write(paths.options, OPTIONS); write(paths.sodium, SODIUM); write(paths.profiles, PROFILES)
        local fs = {
            replace = function(src, dst)
                if dst == paths.profiles then return nil, "injected" end
                return require("alter.fs").replace(src, dst)
            end,
        }
        local results, err = alter.commit_all(stage(paths, fs))
        assert_nil(results)
        assert_true(err.cause.rolled_back)
        assert_equal(read(paths.options), OPTIONS)
        assert_equal(read(paths.sodium), SODIUM)
        assert_equal(read(paths.profiles), PROFILES)
        for _, p in pairs(paths) do os.remove(p) end
        os.remove(paths.profiles .. ".modman-bak")
    end)
end)

print(string.format("\n=========================================================="))
print(string.format("Summary: %d Passed, %d Failed", passed, failed))
if failed > 0 then
    print("\nFailures:")
    for _, err in ipairs(errors) do
        print(err)
    end
    print("==========================================================")
    os.exit(1)
else
    print("==========================================================")
    print("           ALL ALTER WORKSPACE TESTS PASSED               ")
    print("==========================================================")
end
