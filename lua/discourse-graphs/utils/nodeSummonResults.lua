local QueryEngine = require("discourse-graphs.services.QueryEngine")

local M = {}

local MAX_NODES_PER_TYPE = 10

---@class SummonMenuGroup
---@field nodeType DiscourseNode
---@field nodes RankedDiscourseNode[]

---@param params { nodes: SearchableNode[], nodeTypes: DiscourseNode[], query: string, nodeTypeIds?: string[] }
---@return SummonMenuGroup[]
function M.groupNodesForSummonMenu(params)
  local ranked = QueryEngine.rankDiscourseNodesByTitle({
    candidates = params.nodes,
    query = params.query,
    nodeTypeIds = params.nodeTypeIds,
  })

  local groups = {}
  for _, nodeType in ipairs(params.nodeTypes) do
    local nodes = {}
    for _, node in ipairs(ranked) do
      if node.nodeTypeId == nodeType.id and #nodes < MAX_NODES_PER_TYPE then
        table.insert(nodes, node)
      end
    end
    if #nodes > 0 then
      table.insert(groups, { nodeType = nodeType, nodes = nodes })
    end
  end
  return groups
end

return M
