local M = {}

---@param node { spaceId: integer, nodeInstanceId: string }
---@return string
function M.getImportableNodeKey(node)
  return string.format("%s:%s", node.spaceId, node.nodeInstanceId)
end

---@param params { groupsWithNodes: GroupWithNodes[], selectedNodeKeys: table<string, boolean> }
---@return ImportableNode[]
function M.getSelectedNodes(params)
  local selectedNodes = {}
  for _, group in ipairs(params.groupsWithNodes) do
    for _, node in ipairs(group.nodes) do
      if params.selectedNodeKeys[M.getImportableNodeKey(node)] then
        table.insert(selectedNodes, node)
      end
    end
  end
  return selectedNodes
end

return M
