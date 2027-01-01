local ballad = require("ballad")

return ballad.partiture(function(p)
    local moonstone = p:use(ballad.plugins.moonstone)
    local layout = p:use(ballad.plugins.layout)

    local function package_child(name)
        return moonstone.child(name, { name = name }):partiture("partiture.lua"):run({
            -- Child projects use live path dependencies while developing in
            -- this monorepo. Their published source descriptors project
            -- those paths to verified registry constraints.
            sync = "update",
            inputs = { "moonstone.toml", "moonstone.lock", "partiture.lua", "src/**" },
        }):product("package")
    end

    local suite = layout.directory({
        { from = package_child("host"), to = "alter" },
        { from = package_child("json-backend"), to = "alter-json" },
        { from = package_child("jsonc-backend"), to = "alter-jsonc" },
        { from = package_child("toml-backend"), to = "alter-toml" },
        { from = package_child("mcoptions-backend"), to = "alter-mcoptions" },
    })
    p.sink.directory(suite, { out = "dist/suite", file_graph = true, product = "release" })
end)
