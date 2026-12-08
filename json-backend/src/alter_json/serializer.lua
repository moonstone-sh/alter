---Renders a JSON document produced by `alter_json.parser`. Nodes that still
---carry their source span and were not touched are copied verbatim; touched
---containers are rebuilt from their recorded gaps, so only the edited tokens
---change; new nodes are serialized in the document's style (indent step,
---key/value separator, newline, compact or multi-line).
local serializer = {}

local ESCAPES = {
    ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
    ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

function serializer.escape_string(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        return ESCAPES[c] or (c:byte() < 32 and string.format("\\u%04x", c:byte())) or c
    end) .. '"'
end

---Integers without a fraction on every Lua; other numbers with the shortest
---%g spelling that reads back as the same value.
function serializer.format_number(n)
    if n ~= n or n == math.huge or n == -math.huge then
        return "null"
    end
    if n == math.floor(n) and math.abs(n) < 2 ^ 53 then
        return string.format("%d", n)
    end
    for precision = 14, 17 do
        local s = string.format("%." .. precision .. "g", n)
        if tonumber(s) == n then
            return s
        end
    end
    return string.format("%.17g", n)
end

---Serializes a node that has no source span.
---@param node table
---@param indent string indent of the line holding the node
---@param style table
---@param compact boolean
local function serialize_new(node, indent, style, compact)
    local kind = node.kind
    if kind == "string" then
        return serializer.escape_string(node.value)
    elseif kind == "number" then
        return serializer.format_number(node.value)
    elseif kind == "boolean" then
        return node.value and "true" or "false"
    elseif kind == "null" then
        return "null"
    end
    local members = kind == "array" and node.elements or node.entries
    local open, close = "[", "]"
    if kind == "object" then
        open, close = "{", "}"
    end
    if #members == 0 then
        return open .. close
    end
    local inner = indent .. style.step
    local parts = {}
    for i, m in ipairs(members) do
        local value = kind == "array" and m or m.value
        local text = serializer.render_node(value, compact and indent or inner, style, compact)
        if kind == "object" then
            text = serializer.escape_string(m.key) .. style.sep .. text
        end
        parts[i] = compact and text or (style.newline .. inner .. text)
    end
    if compact then
        -- Compact members follow the document's spacing: ", " beside ": ".
        return open .. table.concat(parts, style.sep:find("%s$") and ", " or ",") .. close
    end
    return open .. table.concat(parts, ",") .. style.newline .. indent .. close
end

local function indent_of_gap(gap)
    return gap:match("\n([ \t]*)[^\n]*$")
end

---Renders a container whose members changed: every original gap is kept,
---new members copy the gaps of their siblings.
local function render_container(node, style)
    local is_array = node.kind == "array"
    local members = is_array and node.elements or node.entries
    local open, close = "[", "]"
    if not is_array then
        open, close = "{", "}"
    end
    if #members == 0 then
        if node.had_members then
            return open .. close
        end
        return open .. (node.tail or "") .. close
    end

    -- Template for new members: the last original member's gap, else one
    -- level deeper than the container's own line.
    local template_lead, template_sep
    -- Only the whitespace of a gap is copied: a comment (JSONC) before a
    -- sibling is not. The gap after the opening bracket says nothing about
    -- the gap after a comma unless it holds a newline.
    for i, m in ipairs(members) do
        if m.lead then
            if m.lead:find("\n", 1, true) then
                template_lead = style.newline .. (indent_of_gap(m.lead) or "")
            elseif i > 1 or not template_lead then
                if i > 1 and m.lead:match("^%s*$") then
                    template_lead = m.lead
                else
                    template_lead = style.sep:find("%s$") and " " or ""
                end
            end
            if m.sep and m.sep:match("^%s*:%s*$") then
                template_sep = m.sep
            end
        end
    end
    local tail = node.tail
    if not template_lead then
        if style.multiline then
            template_lead = style.newline .. (node.line_indent or "") .. style.step
            if not node.had_members then
                tail = style.newline .. (node.line_indent or "")
            end
        else
            template_lead = ""
            if not node.had_members then
                tail = ""
            end
        end
    end
    local compact = not template_lead:find("\n", 1, true)
    local member_indent = indent_of_gap(template_lead) or ""
    local sep = template_sep or style.sep

    local parts = {}
    for i, m in ipairs(members) do
        local value = is_array and m or m.value
        local lead = m.lead or template_lead
        local text = serializer.render_node(value, member_indent, style, compact)
        if not is_array then
            text = (m.raw_key or serializer.escape_string(m.key)) .. (m.sep or sep) .. text
        end
        parts[i] = lead .. text .. (m.trail or "")
    end
    local body = table.concat(parts, ",")
    if node.trailing_comma then
        body = body .. ","
    end
    return open .. body .. (tail or "") .. close
end

---@param node table
---@param indent string indent of the line holding the node
---@param style table
---@param compact boolean
function serializer.render_node(node, indent, style, compact)
    if node.s then
        -- Scalars keep their spelling; edited scalars are new nodes.
        if node.dirty and (node.kind == "object" or node.kind == "array") then
            return render_container(node, style)
        end
        return style.src:sub(node.s, node.e)
    end
    return serialize_new(node, indent, style, compact)
end

---@param doc table parser document wrapper
---@return string
function serializer.serialize(doc)
    local style = doc.style
    style.src = doc.src
    local root = doc.root
    local text = serializer.render_node(root, root.line_indent or "", style, not style.multiline)
    return (doc.prefix or "") .. text .. (doc.suffix or style.newline)
end

return serializer
