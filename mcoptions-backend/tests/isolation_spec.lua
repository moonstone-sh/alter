describe("Minecraft options backend Runtime Isolation", function()
    it("require('alter_mcoptions') does not load Valua into package.loaded", function()
        for k in pairs(package.loaded) do
            if k:find("^valua") or k:find("^alter") or k:find("^alter_mcoptions") or k:find("^alter%-mcoptions") then
                package.loaded[k] = nil
            end
        end

        local alter_mcoptions = require("alter_mcoptions")
        assert_not_nil(alter_mcoptions)

        for k in pairs(package.loaded) do
            assert_false(k:find("^valua") ~= nil, "Runtime leak: require('alter_mcoptions') loaded valua module '" .. tostring(k) .. "'")
        end
    end)

    it("require('alter-mcoptions') does not load Valua into package.loaded", function()
        for k in pairs(package.loaded) do
            if k:find("^valua") or k:find("^alter") or k:find("^alter_mcoptions") or k:find("^alter%-mcoptions") then
                package.loaded[k] = nil
            end
        end

        local ok, alter_mcoptions = pcall(require, "alter-mcoptions")
        if ok and alter_mcoptions then
            for k in pairs(package.loaded) do
                assert_false(k:find("^valua") ~= nil, "Runtime leak: require('alter-mcoptions') loaded valua module '" .. tostring(k) .. "'")
            end
        end
    end)
end)
