local jsString = require("discourse-graphs.utils.jsString")

local M = {}

---@param params { nodeTypes: DiscourseNode[], query: string, selectedTypeIds: string[] }
---@return DiscourseNode?
function M.getBestPrefixMatch(params)
  local normalizedQuery = jsString.toLowerCase(jsString.trim(params.query))
  if normalizedQuery == "" then
    return nil
  end

  local matches = vim.tbl_filter(function(nodeType)
    return not vim.list_contains(params.selectedTypeIds, nodeType.id)
      and vim.startswith(jsString.toLowerCase(nodeType.name), normalizedQuery)
  end, params.nodeTypes)

  for _, nodeType in ipairs(matches) do
    if jsString.toLowerCase(nodeType.name) == normalizedQuery then
      return nodeType
    end
  end
  return matches[1]
end

---@param params { bestPrefixMatch?: DiscourseNode, query: string }
---@return string
function M.getCompletionSuffix(params)
  if not params.bestPrefixMatch then
    return ""
  end
  local trimmedQuery = jsString.trim(params.query)
  local name = params.bestPrefixMatch.name
  if jsString.toLowerCase(name) == jsString.toLowerCase(trimmedQuery) then
    return ""
  end
  return vim.fn.strcharpart(name, vim.fn.strchars(trimmedQuery))
end

return M
