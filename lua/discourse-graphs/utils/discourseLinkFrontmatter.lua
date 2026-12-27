local metadataCache = require("discourse-graphs.utils.metadataCache")
local toNonEmptyString =
  require("discourse-graphs.utils.values").toNonEmptyString

local M = {}

M.getFileFrontmatter = metadataCache.getFrontmatter

---@param frontmatter table?
---@return string?
function M.getNodeTypeIdFromFrontmatter(frontmatter)
  return toNonEmptyString(frontmatter and frontmatter.nodeTypeId)
end

---@param frontmatter table?
---@return string[]
function M.getEndpointIdsFromFrontmatter(frontmatter)
  local endpointIds = {}
  local nodeInstanceId =
    toNonEmptyString(frontmatter and frontmatter.nodeInstanceId)
  local importedFromRid =
    toNonEmptyString(frontmatter and frontmatter.importedFromRid)

  if nodeInstanceId then
    table.insert(endpointIds, nodeInstanceId)
  end
  if importedFromRid and importedFromRid ~= nodeInstanceId then
    table.insert(endpointIds, importedFromRid)
  end

  return endpointIds
end

---@param params { relations: RelationInstance[], isConfiguredType: fun(relationTypeId: string): boolean }
---@return integer
function M.countDisplayableRelations(params)
  local count = 0
  for _, relation in ipairs(params.relations) do
    local isDisplayable = relation.tentative ~= false
      and params.isConfiguredType(relation.type)
    if isDisplayable then
      count = count + 1
    end
  end
  return count
end

return M
