local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local toNonEmptyString =
  require("discourse-graphs.utils.values").toNonEmptyString

local M = {}

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return table?
function M.getFileFrontmatter(plugin, file)
  local metadataCache = lazyRequire.optional("utils.metadataCache")
  if not metadataCache then
    return (frontmatterUtils.getFrontmatter(file))
  end
  local fileCache = metadataCache.getFileCache(plugin, file)
  return fileCache and fileCache.frontmatter or nil
end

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
