local errors = require("discourse-graphs.utils.errors")

local M = {}

local MAX_HEIGHT_LINES = 12
local PANEL_ZINDEX = 60
local INPUT_HEIGHT_LINES = 3
local BORDER_COLUMNS = 2
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs-dropdown")

local HIGHLIGHTS = {
  DgDropdownActive = "PmenuSel",
  DgDropdownMuted = "Comment",
}

---@class SearchDropdownItem
---@field id string
---@field chunks? [string, string?][]
---@field hint? string
---@field isDisabled? boolean
---@field isInput? boolean
---@field isChecked? boolean
---@field activate? fun()
---@field selectOnly? fun()

---@class SearchDropdownOptions
---@field title string
---@field row integer
---@field right integer
---@field width integer
---@field toggleKey string
---@field selectOnlyKey? string
---@field placeholder? string
---@field buildItems fun(query: string): SearchDropdownItem[]
---@field onClose fun()

---@class SearchDropdown
---@field options SearchDropdownOptions
---@field items SearchDropdownItem[]
---@field activeId? string
---@field query string
---@field listBufnr integer
---@field listWinid integer
---@field inputBufnr? integer
---@field inputWinid? integer
---@field isClosed boolean

function M.defineHighlights()
  for name, link in pairs(HIGHLIGHTS) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
end

---@param items SearchDropdownItem[]
---@param activeId? string
---@param delta integer
---@return string?
function M.findNextId(items, activeId, delta)
  local ids = {}
  local activeIndex = nil
  for _, item in ipairs(items) do
    if not item.isDisabled then
      table.insert(ids, item.id)
      activeIndex = item.id == activeId and #ids or activeIndex
    end
  end
  if #ids == 0 then
    return nil
  end
  if not activeIndex then
    return delta > 0 and ids[1] or ids[#ids]
  end
  return ids[(activeIndex - 1 + delta) % #ids + 1]
end

---@param items SearchDropdownItem[]
---@param activeId? string
---@return SearchDropdownItem?
function M.findItem(items, activeId)
  for _, item in ipairs(items) do
    if item.id == activeId then
      return item
    end
  end
  return nil
end

---@param params { bufnr: integer, namespace: integer, line: integer, item: SearchDropdownItem, isActive: boolean, activeGroup: string, mutedGroup: string }
function M.decorateItem(params)
  local mark = function(col, options)
    vim.api.nvim_buf_set_extmark(
      params.bufnr,
      params.namespace,
      params.line,
      col,
      options
    )
  end
  local col = 0
  for _, chunk in ipairs(params.item.chunks) do
    if chunk[2] then
      mark(col, { end_col = col + #chunk[1], hl_group = chunk[2] })
    end
    col = col + #chunk[1]
  end
  if params.item.hint and params.isActive then
    mark(0, {
      virt_text = { { params.item.hint, params.mutedGroup } },
      virt_text_pos = "right_align",
    })
  end
  if params.isActive then
    mark(0, { line_hl_group = params.activeGroup })
  end
end

---@param item SearchDropdownItem
---@return string
function M.formatItem(item)
  return table.concat(vim.tbl_map(function(chunk)
    return chunk[1]
  end, item.chunks))
end

local listRows = function(dropdown)
  return vim.tbl_filter(function(item)
    return not item.isInput
  end, dropdown.items)
end

local makeListConfig = function(dropdown)
  local options = dropdown.options
  local inputHeight = dropdown.inputWinid and INPUT_HEIGHT_LINES or 0
  return {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    zindex = PANEL_ZINDEX,
    row = options.row + inputHeight,
    col = math.max(options.right - options.width - BORDER_COLUMNS, 0),
    width = options.width,
    height = math.max(math.min(#listRows(dropdown), MAX_HEIGHT_LINES), 1),
    title = not dropdown.inputWinid and " " .. options.title .. " " or nil,
  }
end

local renderPlaceholder = function(dropdown)
  if not dropdown.inputBufnr then
    return
  end
  vim.api.nvim_buf_clear_namespace(dropdown.inputBufnr, NAMESPACE, 0, -1)
  if dropdown.query ~= "" then
    return
  end
  vim.api.nvim_buf_set_extmark(dropdown.inputBufnr, NAMESPACE, 0, 0, {
    virt_text = { { dropdown.options.placeholder, "DgDropdownMuted" } },
    virt_text_pos = "overlay",
  })
end

---@param dropdown SearchDropdown
function M.render(dropdown)
  if dropdown.isClosed then
    return
  end
  dropdown.items = dropdown.options.buildItems(dropdown.query)
  local rows = listRows(dropdown)
  vim.bo[dropdown.listBufnr].modifiable = true
  vim.api.nvim_buf_set_lines(
    dropdown.listBufnr,
    0,
    -1,
    false,
    vim.tbl_map(M.formatItem, rows)
  )
  vim.bo[dropdown.listBufnr].modifiable = false
  vim.api.nvim_win_set_config(dropdown.listWinid, makeListConfig(dropdown))

  vim.api.nvim_buf_clear_namespace(dropdown.listBufnr, NAMESPACE, 0, -1)
  for index, item in ipairs(rows) do
    local isActive = item.id == dropdown.activeId
    M.decorateItem({
      bufnr = dropdown.listBufnr,
      namespace = NAMESPACE,
      line = index - 1,
      item = item,
      isActive = isActive,
      activeGroup = "DgDropdownActive",
      mutedGroup = "DgDropdownMuted",
    })
    if isActive then
      vim.api.nvim_win_set_cursor(dropdown.listWinid, { index, 0 })
    end
  end
  renderPlaceholder(dropdown)
end

---@param dropdown SearchDropdown
---@param delta integer
function M.move(dropdown, delta)
  dropdown.activeId = M.findNextId(dropdown.items, dropdown.activeId, delta)
  M.render(dropdown)
end

---@param dropdown SearchDropdown
function M.activate(dropdown)
  local item = M.findItem(dropdown.items, dropdown.activeId)
  if item and item.activate then
    item.activate()
    M.render(dropdown)
  end
end

---@param dropdown SearchDropdown
function M.selectOnly(dropdown)
  local item = M.findItem(dropdown.items, dropdown.activeId)
  if item and item.selectOnly then
    item.selectOnly()
    M.render(dropdown)
  end
end

---@param dropdown SearchDropdown
---@param query string
function M.setQuery(dropdown, query)
  dropdown.query = query
  dropdown.activeId = "search"
  M.render(dropdown)
end

---@param dropdown SearchDropdown
---@param winid integer
---@return boolean
function M.hasWindow(dropdown, winid)
  return winid == dropdown.listWinid or winid == dropdown.inputWinid
end

---@param dropdown SearchDropdown
function M.close(dropdown)
  if dropdown.isClosed then
    return
  end
  dropdown.isClosed = true
  dropdown.options.onClose()
  for _, winid in pairs({ dropdown.listWinid, dropdown.inputWinid }) do
    if vim.api.nvim_win_is_valid(winid) then
      vim.api.nvim_win_close(winid, true)
    end
  end
end

local listKeyActions = function(dropdown)
  local moveDown = function()
    M.move(dropdown, 1)
  end
  local moveUp = function()
    M.move(dropdown, -1)
  end
  local activate = function()
    M.activate(dropdown)
  end
  local close = function()
    M.close(dropdown)
  end
  local actions = {
    ["<Down>"] = moveDown,
    ["<C-n>"] = moveDown,
    ["<Up>"] = moveUp,
    ["<C-p>"] = moveUp,
    ["<CR>"] = activate,
    ["<Esc>"] = close,
    ["<C-c>"] = close,
    ["<Tab>"] = close,
    [dropdown.options.toggleKey] = close,
  }
  if dropdown.options.selectOnlyKey then
    actions[dropdown.options.selectOnlyKey] = function()
      M.selectOnly(dropdown)
    end
  end
  if not dropdown.inputBufnr then
    actions.j = moveDown
    actions.k = moveUp
    actions["<Space>"] = activate
  end
  return actions
end

local setKeymaps = function(dropdown)
  local bufnr = dropdown.inputBufnr or dropdown.listBufnr
  for key, run in pairs(listKeyActions(dropdown)) do
    vim.keymap.set(
      { "n", "i" },
      key,
      errors.guard(dropdown.options.title, run),
      { buffer = bufnr, nowait = true }
    )
  end
end

local makeScratchBuffer = function()
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].bufhidden = "wipe"
  return bufnr
end

local openInput = function(dropdown)
  local options = dropdown.options
  dropdown.inputBufnr = makeScratchBuffer()
  dropdown.inputWinid = vim.api.nvim_open_win(dropdown.inputBufnr, true, {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    zindex = PANEL_ZINDEX,
    row = options.row,
    col = math.max(options.right - options.width - BORDER_COLUMNS, 0),
    width = options.width,
    height = 1,
    title = " " .. options.title .. " ",
  })
  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    buffer = dropdown.inputBufnr,
    callback = errors.guard(options.title, function()
      local lines =
        vim.api.nvim_buf_get_lines(dropdown.inputBufnr, 0, -1, false)
      local query = table.concat(lines, " ")
      if query ~= dropdown.query then
        M.setQuery(dropdown, query)
      end
    end),
  })
end

local findInitialId = function(items)
  local first = nil
  for _, item in ipairs(items) do
    if item.isInput or item.isChecked then
      return item.id
    end
    if not item.isDisabled and not first then
      first = item.id
    end
  end
  return first
end

---@param options SearchDropdownOptions
---@return SearchDropdown
function M.open(options)
  M.defineHighlights()
  local items = options.buildItems("")
  local hasInput = M.findItem(items, "search") ~= nil
  local dropdown = {
    options = options,
    items = items,
    activeId = findInitialId(items),
    query = "",
    listBufnr = makeScratchBuffer(),
    isClosed = false,
  }
  if hasInput then
    openInput(dropdown)
  end
  dropdown.listWinid = vim.api.nvim_open_win(
    dropdown.listBufnr,
    not hasInput,
    makeListConfig(dropdown)
  )
  vim.wo[dropdown.listWinid].wrap = false
  setKeymaps(dropdown)
  M.render(dropdown)
  if hasInput then
    vim.cmd.startinsert()
  else
    vim.cmd.stopinsert()
  end
  return dropdown
end

return M
