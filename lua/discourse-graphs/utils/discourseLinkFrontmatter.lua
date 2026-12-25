local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")

local M = {}

local asString = function(value)
  if type(value) == "string" and #value > 0 then
    return value
  end
  return nil
end

---@param value unknown
---@return boolean
function M.isTruthy(value)
  return value ~= nil
    and value ~= vim.NIL
    and value ~= false
    and value ~= ""
    and value ~= 0
end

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
  return asString(frontmatter and frontmatter.nodeTypeId)
end

---@param frontmatter table?
---@return string[]
function M.getEndpointIdsFromFrontmatter(frontmatter)
  local endpointIds = {}
  local nodeInstanceId = asString(frontmatter and frontmatter.nodeInstanceId)
  local importedFromRid = asString(frontmatter and frontmatter.importedFromRid)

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
