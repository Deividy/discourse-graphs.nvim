local fileManager = require("discourse-graphs.utils.fileManager")
local QueryEngine = require("discourse-graphs.services.QueryEngine")
local NodeTypeFilterMenu =
  require("discourse-graphs.components.NodeTypeFilterMenu")
local SearchDropdown = require("discourse-graphs.components.SearchDropdown")
local editorInsertTarget = require("discourse-graphs.utils.editorInsertTarget")
local editorUtils = require("discourse-graphs.utils.editor")
local errors = require("discourse-graphs.utils.errors")
local groupNodesForSummonMenu =
  require("discourse-graphs.utils.nodeSummonResults").groupNodesForSummonMenu
local jsString = require("discourse-graphs.utils.jsString")
local lists = require("discourse-graphs.utils.lists")
local nodeTypeHighlights =
  require("discourse-graphs.components.nodeTypeHighlights")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local CONTEXT = "Search for a node and insert a link to it"
local NO_MATCHING_NODES = "No matching nodes"
local COLOR_MARK = "●"
local ITEM_INDENT = "  "
local MIN_WIDTH_COLUMNS = 24
local MAX_WIDTH_COLUMNS = 72
local MAX_HEIGHT_LINES = 14
local BORDER_LINES = 2
local MENU_ZINDEX = 60
local NORMAL_MODE_ENTERED = "*:n"
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs-node-summon")

local HIGHLIGHTS = {
  DgSummonGroup = "Title",
  DgSummonActive = "PmenuSel",
  DgSummonMuted = "Comment",
}

---@class NodeSummonMenuOptions
---@field plugin DiscourseGraphPlugin
---@field editor Editor
---@field triggerFrom EditorPosition
---@field trigger string

---@class NodeSummonMenu
---@field plugin DiscourseGraphPlugin
---@field editor Editor
---@field triggerFrom EditorPosition
---@field trigger string
---@field nodes SearchableNode[]
---@field query string
---@field activeIndex integer
---@field groups SummonMenuGroup[]
---@field selectedNodeTypeIds string[]
---@field isFilterOpen boolean
---@field panelItems SearchDropdownItem[]
---@field activePanelId? string
---@field triggerMarkId integer
---@field menuBufnr integer
---@field menuWinid? integer
---@field augroup integer
---@field savedKeymaps table<string, table|false>
---@field closed boolean

---@type NodeSummonMenu?
local activeMenu = nil

local listNodes = function(menu)
  local nodes = {}
  for _, group in ipairs(menu.groups) do
    vim.list_extend(nodes, group.nodes)
  end
  return nodes
end

local itemCount = function(menu)
  return #listNodes(menu)
end

local regroup = function(menu)
  menu.groups = groupNodesForSummonMenu({
    nodes = menu.nodes,
    nodeTypes = menu.plugin.settings.nodeTypes,
    query = menu.query,
    nodeTypeIds = menu.selectedNodeTypeIds,
  })
end

local buildPanelItems = function(menu)
  return NodeTypeFilterMenu.buildPanelItems({
    isInline = true,
    nodeTypes = menu.plugin.settings.nodeTypes,
    selectedNodeTypeIds = menu.selectedNodeTypeIds,
    onSelectedNodeTypeIdsChange = function(ids)
      M.setSelectedNodeTypeIds(menu, ids)
    end,
    onSelectOnly = function()
      menu.isFilterOpen = false
    end,
  })
end

local formatGroupHeader = function(menu, nodeType)
  local _, nodeIndex =
    lists.findById(menu.plugin.settings.nodeTypes, nodeType.id)
  local hasColor = nodeIndex and (nodeType.color or "") ~= ""
  local group = hasColor and nodeTypeHighlights.getColorGroup(nodeIndex)
    or "DgSummonMuted"
  return {
    { COLOR_MARK, group },
    { " " .. vim.fn.toupper(nodeType.name), "DgSummonGroup" },
  }
end

---@class NodeSummonRow
---@field item SearchDropdownItem
---@field isActive boolean

---@param menu NodeSummonMenu
---@return NodeSummonRow[]
local buildRows = function(menu)
  local rows = {}
  for _, item in ipairs(menu.panelItems) do
    table.insert(rows, {
      item = item,
      isActive = item.id == menu.activePanelId,
    })
  end
  if #menu.groups == 0 then
    table.insert(rows, {
      item = {
        id = "empty",
        chunks = { { NO_MATCHING_NODES, "DgSummonMuted" } },
      },
      isActive = false,
    })
  end
  local itemIndex = 0
  for _, group in ipairs(menu.groups) do
    table.insert(rows, {
      item = {
        id = group.nodeType.id,
        chunks = formatGroupHeader(menu, group.nodeType),
      },
      isActive = false,
    })
    for _, node in ipairs(group.nodes) do
      itemIndex = itemIndex + 1
      table.insert(rows, {
        item = {
          id = node.file.path,
          chunks = { { ITEM_INDENT .. node.title } },
        },
        isActive = not menu.isFilterOpen and itemIndex == menu.activeIndex,
      })
    end
  end
  return rows
end

local measureWidth = function(rows)
  local width = MIN_WIDTH_COLUMNS
  for _, row in ipairs(rows) do
    local text = SearchDropdown.formatItem(row.item) .. (row.item.hint or "")
    width = math.max(width, vim.fn.strdisplaywidth(text) + 1)
  end
  return math.min(width, MAX_WIDTH_COLUMNS, vim.o.columns - 2)
end

local formatTitle = function(menu)
  local isHighlighted = menu.isFilterOpen
    or NodeTypeFilterMenu.isFilterActive({
      nodeTypes = menu.plugin.settings.nodeTypes,
      selectedNodeTypeIds = menu.selectedNodeTypeIds,
    })
  local text = string.format(
    " %s %s ",
    NodeTypeFilterMenu.TOGGLE_KEY,
    NodeTypeFilterMenu.TITLE
  )
  return { { text, isHighlighted and "DgSummonActive" or "DgSummonMuted" } }
end

local getPlacement = function(menu, rowCount)
  local from = menu.triggerFrom
  local lineRow =
    vim.fn.screenpos(menu.editor.winid, from.line + 1, from.ch + 1).row
  local spaceAbove = lineRow - 1
  local spaceBelow = vim.o.lines - vim.o.cmdheight - lineRow
  local height = math.min(rowCount, MAX_HEIGHT_LINES)
  local opensUpward = spaceBelow < height + BORDER_LINES
    and spaceAbove > spaceBelow
  local space = opensUpward and spaceAbove or spaceBelow
  return {
    anchor = opensUpward and "SW" or "NW",
    row = opensUpward and 0 or 1,
    height = math.max(1, math.min(height, space - BORDER_LINES)),
  }
end

local openWindow = function(menu, rows)
  local config = vim.tbl_extend("force", getPlacement(menu, #rows), {
    relative = "win",
    win = menu.editor.winid,
    bufpos = { menu.triggerFrom.line, menu.triggerFrom.ch },
    col = 0,
    width = measureWidth(rows),
    style = "minimal",
    border = "rounded",
    title = formatTitle(menu),
    title_pos = "right",
    focusable = false,
    zindex = MENU_ZINDEX,
  })
  if menu.menuWinid and vim.api.nvim_win_is_valid(menu.menuWinid) then
    vim.api.nvim_win_set_config(menu.menuWinid, config)
    return
  end
  menu.menuWinid = vim.api.nvim_open_win(menu.menuBufnr, false, config)
  vim.wo[menu.menuWinid].wrap = false
end

local render = function(menu)
  menu.panelItems = menu.isFilterOpen and buildPanelItems(menu) or {}
  local rows = buildRows(menu)
  local lines = vim.tbl_map(function(row)
    return SearchDropdown.formatItem(row.item)
  end, rows)
  vim.api.nvim_buf_set_lines(menu.menuBufnr, 0, -1, false, lines)
  vim.api.nvim_buf_clear_namespace(menu.menuBufnr, NAMESPACE, 0, -1)
  openWindow(menu, rows)

  for line, row in ipairs(rows) do
    SearchDropdown.decorateItem({
      bufnr = menu.menuBufnr,
      namespace = NAMESPACE,
      line = line - 1,
      item = row.item,
      isActive = row.isActive,
      activeGroup = "DgSummonActive",
      mutedGroup = "DgSummonMuted",
    })
    if row.isActive then
      vim.api.nvim_win_set_cursor(menu.menuWinid, { line, 0 })
    end
  end
end

local trackTrigger = function(menu)
  local mark = vim.api.nvim_buf_get_extmark_by_id(
    menu.editor.bufnr,
    NAMESPACE,
    menu.triggerMarkId,
    {}
  )
  menu.triggerFrom = { line = mark[1], ch = mark[2] }
end

local restoreKeymaps = function(menu)
  local bufnr = menu.editor.bufnr
  for key, saved in pairs(menu.savedKeymaps) do
    vim.keymap.del("i", key, { buffer = bufnr })
    if saved then
      vim.api.nvim_buf_call(bufnr, function()
        vim.fn.mapset("i", false, saved)
      end)
    end
  end
end

---@param menu NodeSummonMenu
function M.close(menu)
  if menu.closed then
    return
  end
  menu.closed = true
  vim.api.nvim_del_augroup_by_id(menu.augroup)
  if vim.api.nvim_buf_is_valid(menu.editor.bufnr) then
    restoreKeymaps(menu)
    vim.api.nvim_buf_del_extmark(
      menu.editor.bufnr,
      NAMESPACE,
      menu.triggerMarkId
    )
  end
  if menu.menuWinid and vim.api.nvim_win_is_valid(menu.menuWinid) then
    vim.api.nvim_win_close(menu.menuWinid, true)
  end
  if activeMenu == menu then
    activeMenu = nil
  end
end

---@param menu NodeSummonMenu
---@param query string
function M.setQuery(menu, query)
  if query == menu.query then
    return
  end
  menu.query = query
  menu.activeIndex = 1
  regroup(menu)
  render(menu)
end

---@param menu NodeSummonMenu
---@param delta integer
function M.move(menu, delta)
  if menu.isFilterOpen then
    menu.activePanelId =
      SearchDropdown.findNextId(menu.panelItems, menu.activePanelId, delta)
    render(menu)
    return
  end
  local count = itemCount(menu)
  if count == 0 then
    return
  end
  menu.activeIndex = (menu.activeIndex - 1 + delta + count) % count + 1
  render(menu)
end

---@param menu NodeSummonMenu
function M.toggleFilter(menu)
  menu.isFilterOpen = not menu.isFilterOpen
  menu.activePanelId = nil
  if menu.isFilterOpen then
    menu.activePanelId =
      SearchDropdown.findNextId(buildPanelItems(menu), nil, 1)
  end
  render(menu)
end

---@param menu NodeSummonMenu
---@param index integer
function M.select(menu, index)
  local node = listNodes(menu)[index]
  if not node then
    return
  end
  local editor = menu.editor
  local sourceFile = workspace.getActiveFile(menu.plugin, editor.bufnr)
  local link = fileManager.generateMarkdownLink(
    menu.plugin,
    node.file,
    sourceFile and sourceFile.path or ""
  )
  trackTrigger(menu)
  local from = menu.triggerFrom
  local to = editorUtils.getCursor(editor)

  M.close(menu)
  editorUtils.replaceRange(editor, link, from, to)
  editorUtils.setCursor(editor, { line = from.line, ch = from.ch + #link })
end

---@param menu NodeSummonMenu
---@param selectedNodeTypeIds string[]
function M.setSelectedNodeTypeIds(menu, selectedNodeTypeIds)
  menu.selectedNodeTypeIds = selectedNodeTypeIds
  menu.activeIndex = 1
  regroup(menu)
  render(menu)
end

---@param menu NodeSummonMenu
function M.update(menu)
  local editor = menu.editor
  local isEditing = vim.api.nvim_get_current_buf() == editor.bufnr
    and vim.api.nvim_get_mode().mode:sub(1, 1) == "i"
  if not isEditing then
    M.close(menu)
    return
  end

  trackTrigger(menu)
  local cursor = editorUtils.getCursor(editor)
  local lineText = editorUtils.getLine(editor, menu.triggerFrom.line)
  local queryFrom = menu.triggerFrom.ch + #menu.trigger
  local triggerIntact = lineText:sub(menu.triggerFrom.ch + 1, queryFrom)
    == menu.trigger
  local cursorInQuery = cursor.line == menu.triggerFrom.line
    and cursor.ch >= queryFrom
  if not triggerIntact or not cursorInQuery then
    M.close(menu)
    return
  end

  local query = lineText:sub(queryFrom + 1, cursor.ch)
  if jsString.trimStart(query) ~= query then
    M.close(menu)
    return
  end
  M.setQuery(menu, query)
end

local feedKey = function(key)
  vim.api.nvim_feedkeys(vim.keycode(key), "n", false)
end

local findActivePanelItem = function(menu)
  return SearchDropdown.findItem(menu.panelItems, menu.activePanelId)
end

local pressSelectOnly = function(menu)
  if not menu.isFilterOpen then
    feedKey(NodeTypeFilterMenu.SELECT_ONLY_KEY)
    return
  end
  local item = findActivePanelItem(menu)
  if item and item.selectOnly then
    item.selectOnly()
    render(menu)
  end
end

local pressEnter = function(menu)
  if menu.isFilterOpen then
    local item = findActivePanelItem(menu)
    if item and item.activate then
      item.activate()
    end
    return
  end
  if itemCount(menu) == 0 then
    M.close(menu)
    feedKey("<CR>")
    return
  end
  M.select(menu, menu.activeIndex)
end

local KEY_ACTIONS = {
  ["<Down>"] = function(menu)
    M.move(menu, 1)
  end,
  ["<C-n>"] = function(menu)
    M.move(menu, 1)
  end,
  ["<Up>"] = function(menu)
    M.move(menu, -1)
  end,
  ["<C-p>"] = function(menu)
    M.move(menu, -1)
  end,
  ["<CR>"] = pressEnter,
  ["<Esc>"] = function(menu)
    M.close(menu)
    feedKey("<Esc>")
  end,
  [NodeTypeFilterMenu.TOGGLE_KEY] = M.toggleFilter,
  [NodeTypeFilterMenu.SELECT_ONLY_KEY] = pressSelectOnly,
}

local setKeymaps = function(menu)
  local bufnr = menu.editor.bufnr
  for key, run in pairs(KEY_ACTIONS) do
    local existing = vim.api.nvim_buf_call(bufnr, function()
      return vim.fn.maparg(key, "i", false, true)
    end)
    menu.savedKeymaps[key] = existing.buffer == 1 and existing or false
    vim.keymap.set(
      "i",
      key,
      errors.guard(CONTEXT, function()
        run(menu)
      end),
      { buffer = bufnr, nowait = true }
    )
  end
end

local watchEditor = function(menu)
  local bufnr = menu.editor.bufnr
  vim.api.nvim_create_autocmd(
    { "TextChangedI", "TextChangedP", "CursorMovedI" },
    {
      group = menu.augroup,
      buffer = bufnr,
      callback = errors.guard(CONTEXT, function()
        M.update(menu)
      end),
    }
  )
  local close = errors.guard(CONTEXT, function()
    M.close(menu)
  end)
  vim.api.nvim_create_autocmd({ "InsertLeave", "BufLeave", "WinLeave" }, {
    group = menu.augroup,
    buffer = bufnr,
    callback = close,
  })
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = menu.augroup,
    pattern = NORMAL_MODE_ENTERED,
    callback = close,
  })
end

---@return NodeSummonMenu?
function M.getActiveNodeSummonMenu()
  return activeMenu
end

function M.closeNodeSummonMenu()
  if activeMenu then
    M.close(activeMenu)
  end
end

---@param options NodeSummonMenuOptions
---@return NodeSummonMenu
function M.openNodeSummonMenu(options)
  M.closeNodeSummonMenu()
  for name, link in pairs(HIGHLIGHTS) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
  SearchDropdown.defineHighlights()

  local plugin = options.plugin
  local triggerFrom = options.triggerFrom
  nodeTypeHighlights.define(plugin.settings.nodeTypes)
  local menu = {
    plugin = plugin,
    editor = options.editor,
    triggerFrom = triggerFrom,
    triggerMarkId = vim.api.nvim_buf_set_extmark(
      options.editor.bufnr,
      NAMESPACE,
      triggerFrom.line,
      triggerFrom.ch,
      { right_gravity = false }
    ),
    trigger = options.trigger,
    nodes = QueryEngine.new(plugin)
      :getSearchableNodes(plugin.settings.nodeTypes),
    query = "",
    activeIndex = 1,
    groups = {},
    selectedNodeTypeIds = {},
    isFilterOpen = false,
    panelItems = {},
    menuBufnr = vim.api.nvim_create_buf(false, true),
    augroup = vim.api.nvim_create_augroup("discourse-graphs-node-summon", {
      clear = true,
    }),
    savedKeymaps = {},
    closed = false,
  }
  vim.bo[menu.menuBufnr].bufhidden = "wipe"
  activeMenu = menu

  setKeymaps(menu)
  watchEditor(menu)
  regroup(menu)
  render(menu)
  return menu
end

---@param params { plugin: DiscourseGraphPlugin, editor: Editor, file?: TFile }
---@return NodeSummonMenu
function M.open(params)
  local editor = params.editor
  local menu = M.openNodeSummonMenu({
    plugin = params.plugin,
    editor = editor,
    triggerFrom = editorUtils.getCursor(editor),
    trigger = "",
  })
  vim.cmd.startinsert()
  return menu
end

return M
