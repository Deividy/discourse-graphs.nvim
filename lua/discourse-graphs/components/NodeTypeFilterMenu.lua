local SearchDropdown = require("discourse-graphs.components.SearchDropdown")
local discourseNodeTypeFilter =
  require("discourse-graphs.utils.discourseNodeTypeFilter")
local nodeTypeHighlights =
  require("discourse-graphs.components.nodeTypeHighlights")

local M = {}

M.TITLE = "Filter by type"
M.NO_NODE_TYPES = "No discourse node types configured"
M.TOGGLE_KEY = "<C-f>"
M.SELECT_ONLY_KEY = "<C-o>"

local PANEL_WIDTH_COLUMNS = 36
local TYPE_SEARCH_PLACEHOLDER = "Filter types…"
local NO_MATCHING_TYPES = "No matching node types"
local SELECT_ONLY_LABEL = "Only"
local CHECKED_MARK = "[x] "
local UNCHECKED_MARK = "[ ] "
local COLOR_MARK = "●"

---@class NodeTypeFilterPanelParams
---@field nodeTypes DiscourseNode[]
---@field selectedNodeTypeIds string[]
---@field onSelectedNodeTypeIdsChange fun(ids: string[])
---@field onSelectOnly? fun()
---@field query? string
---@field isInline? boolean

---@param nodeTypes DiscourseNode[]
---@return string[]
function M.listTypeIds(nodeTypes)
  return vim.tbl_map(function(nodeType)
    return nodeType.id
  end, nodeTypes)
end

---@param params { nodeTypes: DiscourseNode[], selectedNodeTypeIds: string[] }
---@return boolean
function M.isFilterActive(params)
  return discourseNodeTypeFilter.hasActiveTypeFilter({
    selectedTypeIds = params.selectedNodeTypeIds,
    allTypeIds = M.listTypeIds(params.nodeTypes),
  })
end

local toggleId = function(selectedIds, id)
  if not vim.list_contains(selectedIds, id) then
    return vim.list_extend(vim.list_slice(selectedIds), { id })
  end
  return vim.tbl_filter(function(selectedId)
    return selectedId ~= id
  end, selectedIds)
end

local indexTypes = function(nodeTypes)
  local indexById = {}
  for index, nodeType in ipairs(nodeTypes) do
    indexById[nodeType.id] = index
  end
  return indexById
end

---@param params NodeTypeFilterPanelParams
---@return SearchDropdownItem[]
function M.buildPanelItems(params)
  local nodeTypes = params.nodeTypes
  local allTypeIds = M.listTypeIds(nodeTypes)
  local selectedIds = discourseNodeTypeFilter.toPanelSelectedIds({
    selectedTypeIds = params.selectedNodeTypeIds,
    allTypeIds = allTypeIds,
  })
  local changeSelectedIds = function(panelSelectedIds)
    params.onSelectedNodeTypeIdsChange(
      discourseNodeTypeFilter.fromPanelSelectedIds({
        panelSelectedIds = panelSelectedIds,
        allTypeIds = allTypeIds,
      })
    )
  end

  local items = {}
  if M.isFilterActive(params) then
    table.insert(items, {
      id = "clear",
      chunks = { { string.format("Clear filter (%d)", #selectedIds) } },
      activate = function()
        changeSelectedIds({})
      end,
    })
  end
  local hasTypeSearch = not params.isInline
    and #nodeTypes > discourseNodeTypeFilter.NODE_TYPE_FILTER_SEARCH_THRESHOLD
  if hasTypeSearch then
    table.insert(items, { id = "search", isInput = true })
  end

  local filteredNodeTypes = discourseNodeTypeFilter.filterNodeTypesByQuery(
    nodeTypes,
    params.query or ""
  )
  if #filteredNodeTypes == 0 then
    table.insert(items, {
      id = "empty",
      chunks = { { NO_MATCHING_TYPES, "DgDropdownMuted" } },
      isDisabled = true,
    })
  end
  local indexById = indexTypes(nodeTypes)
  for _, nodeType in ipairs(filteredNodeTypes) do
    local isSelected = vim.list_contains(selectedIds, nodeType.id)
    table.insert(items, {
      id = "type:" .. nodeType.id,
      chunks = {
        { isSelected and CHECKED_MARK or UNCHECKED_MARK },
        {
          COLOR_MARK,
          nodeTypeHighlights.getColorGroup(indexById[nodeType.id]),
        },
        { " " .. nodeType.name },
      },
      hint = M.SELECT_ONLY_KEY .. " " .. SELECT_ONLY_LABEL,
      activate = function()
        changeSelectedIds(toggleId(selectedIds, nodeType.id))
      end,
      selectOnly = function()
        changeSelectedIds({ nodeType.id })
        if params.onSelectOnly then
          params.onSelectOnly()
        end
      end,
    })
  end
  return items
end

---@param params { nodeTypes: DiscourseNode[], getSelectedNodeTypeIds: fun(): string[], onSelectedNodeTypeIdsChange: fun(ids: string[]), row: integer, right: integer, onClose: fun() }
---@return SearchDropdown
function M.open(params)
  return SearchDropdown.open({
    title = M.TITLE,
    row = params.row,
    right = params.right,
    width = PANEL_WIDTH_COLUMNS,
    toggleKey = M.TOGGLE_KEY,
    selectOnlyKey = M.SELECT_ONLY_KEY,
    placeholder = TYPE_SEARCH_PLACEHOLDER,
    buildItems = function(query)
      return M.buildPanelItems({
        nodeTypes = params.nodeTypes,
        selectedNodeTypeIds = params.getSelectedNodeTypeIds(),
        onSelectedNodeTypeIdsChange = params.onSelectedNodeTypeIdsChange,
        query = query,
      })
    end,
    onClose = params.onClose,
  })
end

return M
