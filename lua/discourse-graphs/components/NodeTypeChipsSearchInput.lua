local lists = require("discourse-graphs.utils.lists")
local nodeTypeChipCompletion =
  require("discourse-graphs.utils.nodeTypeChipCompletion")
local nodeTypeHighlights =
  require("discourse-graphs.components.nodeTypeHighlights")

local M = {}

local QUERY_PLACEHOLDER = "Search discourse nodes by title"
local COMPLETION_KEY = "<Tab>"
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs-chips")

local HIGHLIGHTS = {
  DgSearchChipFocused = "IncSearch",
  DgSearchKey = "SpecialKey",
}

---@class NodeTypeChip
---@field id string
---@field name string
---@field index integer

---@class NodeTypeChipsSearchInput
---@field bufnr integer
---@field winid integer
---@field nodeTypes DiscourseNode[]
---@field focusedChipIndex? integer
---@field replacesQuery boolean
---@field getSelectedNodeTypeIds fun(): string[]
---@field onSelectedNodeTypeIdsChange fun(ids: string[])
---@field onQueryChange fun(query: string)
---@field onFocusChange fun()

---@param input NodeTypeChipsSearchInput
---@return string
function M.getQuery(input)
  local lines = vim.api.nvim_buf_get_lines(input.bufnr, 0, -1, false)
  return table.concat(lines, " ")
end

---@param input NodeTypeChipsSearchInput
---@return NodeTypeChip[]
function M.listChips(input)
  local chips = {}
  for _, id in ipairs(input.getSelectedNodeTypeIds()) do
    local nodeType, index = lists.findById(input.nodeTypes, id)
    if nodeType then
      table.insert(chips, { id = id, name = nodeType.name, index = index })
    end
  end
  return chips
end

local getBestPrefixMatch = function(input)
  return nodeTypeChipCompletion.getBestPrefixMatch({
    nodeTypes = input.nodeTypes,
    query = M.getQuery(input),
    selectedTypeIds = input.getSelectedNodeTypeIds(),
  })
end

local isInsertMode = function()
  return vim.api.nvim_get_mode().mode:sub(1, 1) == "i"
end

local getCaret = function(input)
  return vim.api.nvim_win_get_cursor(input.winid)[2]
end

---@param input NodeTypeChipsSearchInput
---@return boolean
function M.isCaretAtEnd(input)
  local isFocused = vim.api.nvim_get_current_win() == input.winid
    and not input.focusedChipIndex
  local lastColumn = #M.getQuery(input) - (isInsertMode() and 0 or 1)
  return isFocused and getCaret(input) >= lastColumn
end

local isCaretAtStart = function(input)
  return getCaret(input) == 0
end

local renderChips = function(input, chips)
  local chunks = {}
  for index, chip in ipairs(chips) do
    local group = index == input.focusedChipIndex and "DgSearchChipFocused"
      or nodeTypeHighlights.getBadgeGroup(chip.index)
    table.insert(chunks, { " " .. chip.name .. " ", group })
    table.insert(chunks, { " " })
  end
  if #chunks == 0 then
    return
  end
  vim.api.nvim_buf_set_extmark(input.bufnr, NAMESPACE, 0, 0, {
    virt_text = chunks,
    virt_text_pos = "inline",
    right_gravity = false,
  })
end

local renderCompletion = function(input, query)
  local bestPrefixMatch = getBestPrefixMatch(input)
  if not bestPrefixMatch then
    return
  end
  local suffix = nodeTypeChipCompletion.getCompletionSuffix({
    bestPrefixMatch = bestPrefixMatch,
    query = query,
  })
  local chunks = { { " " }, { COMPLETION_KEY, "DgSearchKey" } }
  if suffix ~= "" then
    table.insert(chunks, 1, { suffix, "DgSearchMuted" })
  end
  local lastLine = vim.api.nvim_buf_line_count(input.bufnr) - 1
  local text = vim.api.nvim_buf_get_lines(input.bufnr, -2, -1, false)[1]
  vim.api.nvim_buf_set_extmark(input.bufnr, NAMESPACE, lastLine, #text, {
    virt_text = chunks,
    virt_text_pos = "inline",
  })
end

---@param input NodeTypeChipsSearchInput
function M.render(input)
  vim.api.nvim_buf_clear_namespace(input.bufnr, NAMESPACE, 0, -1)
  local chips = M.listChips(input)
  local query = M.getQuery(input)
  renderChips(input, chips)
  renderCompletion(input, query)
  if query == "" and #chips == 0 then
    vim.api.nvim_buf_set_extmark(input.bufnr, NAMESPACE, 0, 0, {
      virt_text = { { QUERY_PLACEHOLDER, "DgSearchMuted" } },
      virt_text_pos = "overlay",
    })
  end
end

local writeText = function(input, value)
  vim.api.nvim_buf_set_lines(input.bufnr, 0, -1, false, { value })
  vim.api.nvim_win_set_cursor(input.winid, { 1, #value })
end

---@param input NodeTypeChipsSearchInput
---@param value string
function M.writeQuery(input, value)
  writeText(input, value)
  input.onQueryChange(value)
end

local focusChip = function(input, index)
  input.focusedChipIndex = index
  vim.api.nvim_win_set_cursor(input.winid, { 1, 0 })
  input.onFocusChange()
end

local focusQuery = function(input)
  input.focusedChipIndex = nil
  vim.api.nvim_win_set_cursor(input.winid, { 1, #M.getQuery(input) })
  input.onFocusChange()
end

---@param input NodeTypeChipsSearchInput
function M.keepFocusInRange(input)
  local isStranded = input.focusedChipIndex
    and input.focusedChipIndex > #M.listChips(input)
  if isStranded then
    input.focusedChipIndex = nil
  end
end

---@param input NodeTypeChipsSearchInput
---@return boolean
function M.commitNodeType(input)
  if input.focusedChipIndex then
    return false
  end
  local bestPrefixMatch = getBestPrefixMatch(input)
  if not bestPrefixMatch then
    return false
  end
  local ids = vim.list_slice(input.getSelectedNodeTypeIds())
  table.insert(ids, bestPrefixMatch.id)
  M.writeQuery(input, "")
  input.onSelectedNodeTypeIdsChange(ids)
  return true
end

local removeChip = function(input, chipId)
  input.onSelectedNodeTypeIdsChange(vim.tbl_filter(function(id)
    return id ~= chipId
  end, input.getSelectedNodeTypeIds()))
end

local removeFocusedChip = function(input, getNextIndex)
  local index = input.focusedChipIndex
  local chips = M.listChips(input)
  removeChip(input, chips[index].id)
  local remaining = #chips - 1
  local nextIndex = getNextIndex(index, remaining)
  if remaining == 0 or nextIndex < 1 then
    focusQuery(input)
    return
  end
  focusChip(input, nextIndex)
end

---@param input NodeTypeChipsSearchInput
---@return boolean
function M.pressBackspace(input)
  if input.focusedChipIndex then
    removeFocusedChip(input, function(index)
      return index - 1
    end)
    return true
  end
  local chips = M.listChips(input)
  if #chips == 0 or M.getQuery(input) ~= "" then
    return false
  end
  focusChip(input, #chips)
  return true
end

---@param input NodeTypeChipsSearchInput
---@return boolean
function M.pressDelete(input)
  if not input.focusedChipIndex then
    return false
  end
  removeFocusedChip(input, math.min)
  return true
end

---@param input NodeTypeChipsSearchInput
---@return boolean
function M.pressLeft(input)
  if input.focusedChipIndex then
    focusChip(input, math.max(1, input.focusedChipIndex - 1))
    return true
  end
  local chips = M.listChips(input)
  if #chips == 0 or not isCaretAtStart(input) then
    return false
  end
  focusChip(input, #chips)
  return true
end

---@param input NodeTypeChipsSearchInput
---@return boolean
function M.pressRight(input)
  if not input.focusedChipIndex then
    return false
  end
  if input.focusedChipIndex >= #M.listChips(input) then
    focusQuery(input)
    return true
  end
  focusChip(input, input.focusedChipIndex + 1)
  return true
end

---@param input NodeTypeChipsSearchInput
function M.beginTyping(input)
  if input.focusedChipIndex then
    input.focusedChipIndex = nil
    input.replacesQuery = true
  end
end

---@param input NodeTypeChipsSearchInput
function M.finishTyping(input)
  if input.replacesQuery then
    input.replacesQuery = false
    writeText(input, M.getQuery(input):sub(1, getCaret(input)))
  end
  input.onQueryChange(M.getQuery(input))
end

---@param params { bufnr: integer, winid: integer, nodeTypes: DiscourseNode[], getSelectedNodeTypeIds: fun(): string[], onSelectedNodeTypeIdsChange: fun(ids: string[]), onQueryChange: fun(query: string), onFocusChange: fun() }
---@return NodeTypeChipsSearchInput
function M.new(params)
  for name, link in pairs(HIGHLIGHTS) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
  return vim.tbl_extend("force", params, { replacesQuery = false })
end

return M
