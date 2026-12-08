local serializer = require("alter_json.serializer")
local mutator = require("alter_json.mutator")

---@class alter.json.Document: alter.BackendDocument
local JsonDocument = {}
JsonDocument.__index = JsonDocument

---@param ast table document wrapper from alter_json.parser
function JsonDocument.new(ast)
    return setmetatable({ _ast = ast }, JsonDocument)
end

function JsonDocument:resolve(path)
    return mutator.resolve_node(self._ast.root, path)
end

function JsonDocument:kind_at(path)
    local node = self:resolve(path)
    if not node then return "none" end
    return node.kind
end

function JsonDocument:value_at(path)
    local node = self:resolve(path)
    if not node then return nil end
    return mutator.ast_to_lua_value(node)
end

function JsonDocument:apply(mutation)
    return mutator.apply(self._ast, mutation)
end

function JsonDocument:render()
    return serializer.serialize(self._ast)
end

function JsonDocument:clone()
    return JsonDocument.new(mutator.clone_ast(self._ast))
end

return JsonDocument
