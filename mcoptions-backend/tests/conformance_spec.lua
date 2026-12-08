local backend = require("alter_mcoptions")
local conformance = require("alter.testing.backend_conformance")

describe("Minecraft options backend conformance (flat)", function()
    it("satisfies the flat backend conformance matrix", function()
        local results = conformance.run({
            backend = backend,
            flat = true,
            empty_text = "",
            sample_text = "version:3465\nfov:70\n",
            remove_sample_text = "a:1\nb:2\n",
            scalar_conflict_text = "k:v\n",
        })
        assert_equal(#results.failures, 0, "Conformance suite had failures")
        assert_true(results.passed > 0)
    end)
end)
