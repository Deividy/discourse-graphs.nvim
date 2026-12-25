local json = require("discourse-graphs.utils.json")
local isTruthy =
  require("discourse-graphs.utils.discourseLinkFrontmatter").isTruthy

local M = {}

---@param relations table<string, RelationInstance>
---@return RelationInstance[]
function M.listRelations(relations)
  local list = {}
  if type(relations) ~= "table" then
    return list
  end
  for _, relation in ipairs(relations) do
    if type(relation) == "table" then
      table.insert(list, relation)
    end
  end
  for _, id in ipairs(json.keys(relations)) do
    if type(relations[id]) == "table" then
      table.insert(list, relations[id])
    end
  end
  return list
end

---@param relations table<string, RelationInstance>
---@return table<string, RelationInstance[]>
function M.buildEndpointIndex(relations)
  local index = {}

  local fileUnder = function(endpointId, relation)
    index[endpointId] = index[endpointId] or {}
    table.insert(index[endpointId], relation)
  end

  for _, relation in ipairs(M.listRelations(relations)) do
    if isTruthy(relation.source) then
      fileUnder(relation.source, relation)
    end
    local hasOtherEnd = isTruthy(relation.destination)
      and relation.destination ~= relation.source
    if hasOtherEnd then
      fileUnder(relation.destination, relation)
    end
  end

  return index
end

---@param params { index: table<string, RelationInstance[]>, endpointIds: string[] }
---@return RelationInstance[]
function M.collectRelations(params)
  local seen = {}
  local collected = {}

  for _, endpointId in ipairs(params.endpointIds) do
    for _, relation in ipairs(params.index[endpointId] or {}) do
      local key = relation.id == nil and vim.NIL or relation.id
      if not seen[key] then
        seen[key] = true
        table.insert(collected, relation)
      end
    end
  end

  return collected
end

return M
