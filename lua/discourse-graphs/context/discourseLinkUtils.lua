local discourseLinkFrontmatter =
  require("discourse-graphs.relations.discourseLinkFrontmatter")
local metadataCache = require("discourse-graphs.host.metadataCache")
local relationsIndex = require("discourse-graphs.relations.relationsIndex")
local typeUtils = require("discourse-graphs.schema.typeUtils")

local M = {}

local SUBPATH = "#.*$"

---@class DiscourseLinkTarget
---@field file TFile
---@field nodeType DiscourseNode
---@field relationCount integer

---@param params { plugin: DiscourseGraphPlugin, linktext: string, sourcePath: string }
---@return DiscourseLinkTarget?
function M.resolveDiscourseLinkTarget(params)
  local plugin = params.plugin
  local path = vim.trim((params.linktext:gsub(SUBPATH, "")))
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
