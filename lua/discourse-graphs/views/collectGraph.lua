local codeReferences = require("discourse-graphs.code.codeReferences")
local discourseLinkFrontmatter =
  require("discourse-graphs.relations.discourseLinkFrontmatter")
local errors = require("discourse-graphs.lib.errors")
local listRelations =
  require("discourse-graphs.relations.relationsEndpointIndex").listRelations
local metadataCache = require("discourse-graphs.host.metadataCache")
local QueryEngine = require("discourse-graphs.search.QueryEngine")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local typeUtils = require("discourse-graphs.schema.typeUtils")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

---@class GraphNode
---@field file TFile
---@field nodeType DiscourseNode
---@field references CodeReference[]
---@field relationCount integer
---@field modified integer

---@class GraphRelation
---@field source GraphNode
---@field destination GraphNode
---@field relationType DiscourseRelationType
---@field isTentative boolean

---@class DiscourseGraph
---@field nodes GraphNode[]
---@field relations GraphRelation[]

local collectNodes = function(plugin)
  local nodes, nodesByEndpointId = {}, {}
  for _, file in ipairs(QueryEngine.new(plugin):getFilesWithNodeTypeId()) do
    local frontmatter = metadataCache.getFrontmatter(plugin, file) or {}
    local nodeType = typeUtils.getNodeTypeById(plugin, frontmatter.nodeTypeId)
    if nodeType then
      local stat = workspace.stat(file)
      local node = {
        file = file,
        nodeType = nodeType,
        references = codeReferences.getReferencesOfNode(plugin, file),
        relationCount = 0,
        modified = stat and stat.mtime or 0,
      }
      table.insert(nodes, node)
      local endpointIds =
        discourseLinkFrontmatter.getEndpointIdsFromFrontmatter(frontmatter)
      for _, endpointId in ipairs(endpointIds) do
        nodesByEndpointId[endpointId] = node
      end
    end
  end
  return nodes, nodesByEndpointId
end

---@param plugin DiscourseGraphPlugin
---@return DiscourseGraph
function M.collectGraph(plugin)
  local nodes, nodesByEndpointId = collectNodes(plugin)
  local data, loadError = relationsFile.loadRelations(plugin)
  errors.raiseIf(loadError)

  local relations = {}
  for _, relation in ipairs(listRelations(data.relations)) do
    local source = nodesByEndpointId[relation.source]
    local destination = nodesByEndpointId[relation.destination]
    local relationType = typeUtils.getRelationTypeById(plugin, relation.type)
    if source and destination and relationType then
      source.relationCount = source.relationCount + 1
      if destination ~= source then
        destination.relationCount = destination.relationCount + 1
      end
      table.insert(relations, {
        source = source,
        destination = destination,
        relationType = relationType,
        isTentative = relation.tentative == false,
      })
    end
  end
  return { nodes = nodes, relations = relations }
end

return M
