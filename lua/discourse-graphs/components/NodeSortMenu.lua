local SearchDropdown = require("discourse-graphs.components.SearchDropdown")
local discourseNodeSort = require("discourse-graphs.utils.discourseNodeSort")

local M = {}

M.TITLE = "Sort by"
M.TOGGLE_KEY = "<C-o>"

local PANEL_WIDTH_COLUMNS = 32
local SELECTED_MARK = "✓ "
local UNSELECTED_MARK = "  "
local DIRECTIONS = {
  { direction = "asc", label = "Asc" },
  { direction = "desc", label = "Desc" },
}

---@class NodeSort
---@field sortKey SortKey
---@field direction SortDirection

---@param sort NodeSort
---@return string
function M.formatTitle(sort)
  return string.format(
    "Sort by %s — %s",
    discourseNodeSort.getSortOptionLabel(sort.sortKey),
    discourseNodeSort.getSortDirectionLabel(sort)
  )
end

local formatChunks = function(isSelected, label)
  return { { (isSelected and SELECTED_MARK or UNSELECTED_MARK) .. label } }
end

---@param params { sort: NodeSort, onSortChange: fun(sort: NodeSort) }
---@return SearchDropdownItem[]
function M.buildItems(params)
  local sort = params.sort
  local items = {
    {
      id = "heading",
      chunks = { { M.TITLE, "DgDropdownMuted" } },
      isDisabled = true,
    },
  }
  for _, option in ipairs(discourseNodeSort.SORT_OPTIONS) do
    local isSelected = option.key == sort.sortKey
    table.insert(items, {
      id = "key:" .. option.key,
      chunks = formatChunks(isSelected, option.label),
      isChecked = isSelected,
      activate = function()
        params.onSortChange({
          sortKey = option.key,
          direction = isSelected and sort.direction
            or discourseNodeSort.getDefaultDirectionForKey(option.key),
        })
      end,
    })
  end
  for _, entry in ipairs(DIRECTIONS) do
    table.insert(items, {
      id = "direction:" .. entry.direction,
      chunks = formatChunks(entry.direction == sort.direction, entry.label),
      hint = discourseNodeSort.getSortDirectionLabel({
        sortKey = sort.sortKey,
        direction = entry.direction,
      }),
      activate = function()
        params.onSortChange({
          sortKey = sort.sortKey,
          direction = entry.direction,
        })
      end,
    })
  end
  return items
end

---@param params { getSort: fun(): NodeSort, onSortChange: fun(sort: NodeSort), row: integer, right: integer, onClose: fun() }
---@return SearchDropdown
function M.open(params)
  return SearchDropdown.open({
    title = M.formatTitle(params.getSort()),
    row = params.row,
    right = params.right,
    width = PANEL_WIDTH_COLUMNS,
    toggleKey = M.TOGGLE_KEY,
    buildItems = function()
      return M.buildItems({
        sort = params.getSort(),
        onSortChange = params.onSortChange,
      })
    end,
    onClose = params.onClose,
  })
end

return M
