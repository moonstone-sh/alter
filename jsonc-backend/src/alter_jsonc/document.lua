local JsonDocument = require("alter_json.document")

---A JSON document whose source keeps its comments: the JSON renderer copies
---untouched text verbatim, so comments stay where they were. A comment inside
---a value that is replaced as a whole goes with that value.
---@class alter.jsonc.Document: alter.BackendDocument
local JsoncDocument = {}
JsoncDocument.__index = JsoncDocument
setmetatable(JsoncDocument, { __index = JsonDocument })

function JsoncDocument.new(ast, comments)
    local self = setmetatable(JsonDocument.new(ast), JsoncDocument)
    self._comments = comments or {}
    return self
end

function JsoncDocument:clone()
    local clone = JsonDocument.clone(self)
    local comments = {}
    for i, comment in ipairs(self._comments) do comments[i] = comment end
    return JsoncDocument.new(clone._ast, comments)
end

return JsoncDocument
