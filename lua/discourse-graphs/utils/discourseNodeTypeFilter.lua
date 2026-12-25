local jsString = require("discourse-graphs.utils.jsString")

local M = {}

M.NODE_TYPE_FILTER_SEARCH_THRESHOLD = 7

---@param params { selectedTypeIds: string[], allTypeIds: string[] }
---@return boolean
function M.hasActiveTypeFilter(params)
  return #params.selectedTypeIds > 0
    and #params.selectedTypeIds < #params.allTypeIds
end

---@param params { selectedTypeIds: string[], allTypeIds: string[] }
---@return string[]
function M.toPanelSelectedIds(params)
  if #params.selectedTypeIds == 0 then
    return params.allTypeIds
  end
  return params.selectedTypeIds
end

---@param params { panelSelectedIds: string[], allTypeIds: string[] }
---@return string[]
function M.fromPanelSelectedIds(params)
  local count = #params.panelSelectedIds
  if count == 0 or count == #params.allTypeIds then
    return {}
  end
  return params.panelSelectedIds
end

---@param nodeTypes DiscourseNode[]
---@param query string
---@return DiscourseNode[]
function M.filterNodeTypesByQuery(nodeTypes, query)
  local trimmedQuery = jsString.toLowerCase(jsString.trim(query))
  if trimmedQuery == "" then
    return nodeTypes
  end
  return vim.tbl_filter(function(nodeType)
    return jsString.toLowerCase(nodeType.name):find(trimmedQuery, 1, true)
      ~= nil
  end, nodeTypes)
end

return M
