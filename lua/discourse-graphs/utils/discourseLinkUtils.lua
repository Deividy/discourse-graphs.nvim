local discourseLinkFrontmatter =
  require("discourse-graphs.utils.discourseLinkFrontmatter")
local metadataCache = require("discourse-graphs.utils.metadataCache")
local relationsIndex = require("discourse-graphs.utils.relationsIndex")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local SUBPATH_START = "#"

---@class DiscourseLinkTarget
---@field file TFile
---@field nodeType DiscourseNode
---@field relationCount integer

local parseLinktext = function(linktext)
  local subpathIndex = linktext:find(SUBPATH_START, 1, true)
  local path = subpathIndex and linktext:sub(1, subpathIndex - 1) or linktext
  return { path = vim.trim(path) }
end

---@param params { plugin: DiscourseGraphPlugin, linktext: string, sourcePath: string }
---@return DiscourseLinkTarget?
function M.resolveDiscourseLinkTarget(params)
  local plugin = params.plugin
  local path = parseLinktext(params.linktext).path
  if path == "" then
    return nil
  end

  local file =
    metadataCache.getFirstLinkpathDest(plugin, path, params.sourcePath)
  if not file then
    return nil
  end

  local frontmatter = discourseLinkFrontmatter.getFileFrontmatter(plugin, file)

  local nodeTypeId =
    discourseLinkFrontmatter.getNodeTypeIdFromFrontmatter(frontmatter)
  if not nodeTypeId then
    return nil
  end

  local nodeType = typeUtils.getNodeTypeById(plugin, nodeTypeId)
  if not nodeType then
    return nil
  end

  local endpointIds =
    discourseLinkFrontmatter.getEndpointIdsFromFrontmatter(frontmatter)
  if #endpointIds == 0 then
    return { file = file, nodeType = nodeType, relationCount = 0 }
  end

  local relations =
    relationsIndex.getRelationsForEndpointIds(plugin, endpointIds)

  local relationCount = discourseLinkFrontmatter.countDisplayableRelations({
    relations = relations,
    isConfiguredType = function(relationTypeId)
      return typeUtils.getRelationTypeById(plugin, relationTypeId) ~= nil
    end,
  })

  return { file = file, nodeType = nodeType, relationCount = relationCount }
end

return M
