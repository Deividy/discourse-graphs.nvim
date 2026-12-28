local discourseNodeAuthor =
  require("discourse-graphs.search.discourseNodeAuthor")
local discourseNodeSort = require("discourse-graphs.search.discourseNodeSort")
local editorInsertTarget = require("discourse-graphs.search.editorInsertTarget")
local errors = require("discourse-graphs.lib.errors")
local getNodeTypeBadge =
  require("discourse-graphs.nodes.nodeTypeBadge").getNodeTypeBadge
local highlights = require("discourse-graphs.ui.highlights")
local NodeDisplayOptionsMenu =
  require("discourse-graphs.search.NodeDisplayOptionsMenu")
local nodeSearchView = require("discourse-graphs.search.nodeSearchView")
local NodeSortMenu = require("discourse-graphs.search.NodeSortMenu")
local NodeTypeChipsSearchInput =
  require("discourse-graphs.search.NodeTypeChipsSearchInput")
local NodeTypeFilterMenu = require("discourse-graphs.search.NodeTypeFilterMenu")
local nodeTypeHighlights = require("discourse-graphs.nodes.nodeTypeHighlights")
local notice = require("discourse-graphs.lib.notice").notice
local QueryEngine = require("discourse-graphs.search.QueryEngine")
local SearchDropdown = require("discourse-graphs.ui.SearchDropdown")

local M = {}

local MAX_VISIBLE_RESULTS = 50
local SEARCH_DEBOUNCE_MS = 250
local CONTEXT = "Open node search"
local BORDER_LINES = 2
local AUGROUP = "discourse-graphs-node-search"

local OPEN_COMMANDS = {
  edit = { cmd = "edit" },
  tab = { cmd = "tabedit" },
  split = { cmd = "vsplit", mods = { split = "belowright" } },
}

local HIGHLIGHTS = {
  DgSearchMatch = "Special",
  DgSearchActive = "PmenuSel",
  DgSearchMuted = "Comment",
  DgSearchPreviewFlash = "Search",
}

---@class NodeSearchResultRow: RankedDiscourseNode
---@field nodeType { name: string, badge: string, index: integer }

---@class NodeSearchModal
---@field plugin DiscourseGraphPlugin
---@field insertTarget EditorInsertTarget?
---@field originWinid integer
---@field nodesState { status: "loading"|"ready"|"error", nodes?: SearchableNode[], message?: string }
---@field query string
---@field selectedNodeTypeIds string[]
---@field sortKey SortKey
---@field sortDirection SortDirection
---@field showCandidates boolean
---@field tagCandidates SearchableNode[]
---@field isPreviewOpen boolean
---@field activeIndex integer
---@field results NodeSearchResultRow[]
---@field userNames table<string, string>
---@field isClosed boolean
---@field promptBufnr? integer
---@field promptWinid? integer
---@field listBufnr? integer
---@field listWinid? integer
---@field previewBufnr? integer
---@field previewWinid? integer
---@field input? NodeTypeChipsSearchInput
---@field dropdown? SearchDropdown
---@field augroup integer
---@field timer? uv.uv_timer_t

---@type NodeSearchModal?
local activeModal = nil

local indexNodeTypesById = function(plugin)
  local byId = {}
  for nodeIndex, nodeType in ipairs(plugin.settings.nodeTypes) do
    local badge = getNodeTypeBadge({
      nodeType = nodeType,
      nodeIndex = nodeIndex,
    })
    byId[nodeType.id] = {
      name = nodeType.name,
      badge = badge.text,
      index = nodeIndex,
    }
  end
  return byId
end

local defineHighlights = function(plugin)
  highlights.setDefaults(HIGHLIGHTS)
  nodeTypeHighlights.define(plugin.settings.nodeTypes)
end

---@param modal NodeSearchModal
---@return NodeSearchResultRow[]
function M.getResults(modal)
  if modal.nodesState.status ~= "ready" then
    return {}
  end
  local candidates = vim.list_extend({}, modal.nodesState.nodes)
  vim.list_extend(candidates, modal.tagCandidates)
  local ranked = QueryEngine.rankDiscourseNodesByTitle({
    candidates = candidates,
    query = modal.query,
    nodeTypeIds = modal.selectedNodeTypeIds,
  })
  local authorNameByPath = modal.sortKey == "author"
      and discourseNodeAuthor.buildAuthorNameByPath({
        plugin = modal.plugin,
        files = vim.tbl_map(function(result)
          return result.file
        end, ranked),
        userNames = modal.userNames,
      })
    or nil
  local sorted = discourseNodeSort.sortSearchResults({
    results = ranked,
    sortKey = modal.sortKey,
    direction = modal.sortDirection,
    authorNameByPath = authorNameByPath,
  })

  local nodeTypesById = indexNodeTypesById(modal.plugin)
  local rows = {}
  for index = 1, math.min(#sorted, MAX_VISIBLE_RESULTS) do
    local nodeType = nodeTypesById[sorted[index].nodeTypeId]
    if nodeType then
      table.insert(
        rows,
        vim.tbl_extend("force", sorted[index], { nodeType = nodeType })
      )
    end
  end
  return rows
end

local refresh = function(modal)
  modal.results = M.getResults(modal)
  modal.activeIndex = 1
  nodeSearchView.render(modal)
end

local stopTimer = function(modal)
  if modal.timer then
    modal.timer:stop()
    modal.timer:close()
    modal.timer = nil
  end
end

---@param modal NodeSearchModal
function M.close(modal)
  if modal.isClosed then
    return
  end
  modal.isClosed = true
  vim.api.nvim_del_augroup_by_id(modal.augroup)
  stopTimer(modal)
  if modal.dropdown then
    SearchDropdown.close(modal.dropdown)
  end
  nodeSearchView.closeWindow(modal.promptWinid)
  nodeSearchView.closeWindow(modal.listWinid)
  nodeSearchView.closeWindow(modal.previewWinid)
  modal.promptWinid = nil
  modal.listWinid = nil
  modal.previewWinid = nil
  vim.cmd.stopinsert()
  if activeModal == modal then
    activeModal = nil
  end
  if vim.api.nvim_win_is_valid(modal.originWinid) then
    vim.api.nvim_set_current_win(modal.originWinid)
  end
end

---@param modal NodeSearchModal
---@param query string
function M.setQuery(modal, query)
  stopTimer(modal)
  modal.query = query
  refresh(modal)
end

local scheduleQuery = function(modal, query)
  stopTimer(modal)
  if query == modal.query then
    return
  end
  modal.timer = assert(vim.uv.new_timer())
  modal.timer:start(
    SEARCH_DEBOUNCE_MS,
    0,
    vim.schedule_wrap(errors.guard(CONTEXT, function()
      if not modal.isClosed then
        M.setQuery(modal, query)
      end
    end))
  )
end

---@param modal NodeSearchModal
---@param delta integer
function M.moveActiveIndex(modal, delta)
  if #modal.results == 0 then
    return
  end
  local nextIndex = modal.activeIndex + delta
  modal.activeIndex = math.min(math.max(nextIndex, 1), #modal.results)
  nodeSearchView.render(modal)
end

---@param modal NodeSearchModal
---@param openKind "edit"|"tab"|"split"
function M.openActiveResult(modal, openKind)
  local activeResult = nodeSearchView.getActiveResult(modal)
  if not activeResult then
    return
  end
  local file = activeResult.file
  local tagLine = activeResult.tagLine
  M.close(modal)
  local command = vim.tbl_extend("force", OPEN_COMMANDS[openKind], {
    args = { vim.fn.fnameescape(file.absolutePath) },
  })
  local isOpened, openError = pcall(vim.cmd, command)
  if not isOpened then
    notice(
      string.format(
        "Could not open %s: %s",
        file.basename,
        errors.message(openError)
      ),
      nil,
      vim.log.levels.ERROR
    )
    return
  end
  if tagLine then
    local lastLine = vim.api.nvim_buf_line_count(0)
    vim.api.nvim_win_set_cursor(0, { math.min(tagLine.line + 1, lastLine), 0 })
  end
end

---@param modal NodeSearchModal
function M.insertLinkToActiveResult(modal)
  local activeResult = nodeSearchView.getActiveResult(modal)
  local canInsert = activeResult
    and modal.insertTarget
    and nodeSearchView.isActiveResultLinkable(modal)
  if not canInsert then
    return
  end
  local file = activeResult.file
  M.close(modal)
  local isInserted, insertError =
    pcall(editorInsertTarget.insertLinkAtInsertTarget, {
      plugin = modal.plugin,
      file = file,
      target = modal.insertTarget,
    })
  if not isInserted then
    notice(
      string.format(
        "Could not insert a link to %s: %s",
        file.basename,
        errors.message(insertError)
      ),
      nil,
      vim.log.levels.ERROR
    )
  end
end

---@param modal NodeSearchModal
---@param isPreviewOpen boolean
function M.setPreviewOpen(modal, isPreviewOpen)
  modal.isPreviewOpen = isPreviewOpen
  nodeSearchView.render(modal)
end

---@param modal NodeSearchModal
---@param showCandidates boolean
function M.setShowCandidates(modal, showCandidates)
  modal.showCandidates = showCandidates
  modal.tagCandidates = {}
  if showCandidates then
    local isLoaded, candidates = pcall(function()
      return QueryEngine.new(modal.plugin)
        :getCandidateNodes(modal.plugin.settings.nodeTypes)
    end)
    if isLoaded then
      modal.tagCandidates = candidates
    else
      notice(
        "Could not load candidate nodes: " .. errors.message(candidates),
        nil,
        vim.log.levels.ERROR
      )
    end
  end
  refresh(modal)
end

---@param modal NodeSearchModal
---@param sort { sortKey: SortKey, direction: SortDirection }
function M.setSort(modal, sort)
  modal.sortKey = sort.sortKey
  modal.sortDirection = sort.direction
  refresh(modal)
end

---@param modal NodeSearchModal
---@param selectedNodeTypeIds string[]
function M.setSelectedNodeTypeIds(modal, selectedNodeTypeIds)
  modal.selectedNodeTypeIds = selectedNodeTypeIds
  NodeTypeChipsSearchInput.keepFocusInRange(modal.input)
  refresh(modal)
end

local returnToPrompt = function(modal, caret)
  modal.dropdown = nil
  if not nodeSearchView.isMounted(modal) then
    return
  end
  vim.api.nvim_set_current_win(modal.promptWinid)
  local isAtEnd = caret >= #NodeTypeChipsSearchInput.getQuery(modal.input)
  vim.api.nvim_win_set_cursor(modal.promptWinid, { 1, caret })
  vim.cmd.startinsert({ bang = isAtEnd })
  nodeSearchView.render(modal)
end

local openDropdown = function(modal, menu, params)
  local caret = vim.api.nvim_win_get_cursor(modal.promptWinid)[2]
  local layout = nodeSearchView.computeLayout(modal)
  modal.dropdown = menu.open(vim.tbl_extend("force", params, {
    row = layout.list.row,
    right = layout.prompt.col + layout.prompt.width + BORDER_LINES,
    onClose = function()
      returnToPrompt(modal, caret)
    end,
  }))
  nodeSearchView.render(modal)
end

local openTypeFilter = function(modal)
  local nodeTypes = modal.plugin.settings.nodeTypes
  if #nodeTypes == 0 then
    return
  end
  openDropdown(modal, NodeTypeFilterMenu, {
    nodeTypes = nodeTypes,
    getSelectedNodeTypeIds = function()
      return modal.selectedNodeTypeIds
    end,
    onSelectedNodeTypeIdsChange = function(ids)
      M.setSelectedNodeTypeIds(modal, ids)
    end,
  })
end

local openSortMenu = function(modal)
  openDropdown(modal, NodeSortMenu, {
    getSort = function()
      return { sortKey = modal.sortKey, direction = modal.sortDirection }
    end,
    onSortChange = function(sort)
      M.setSort(modal, sort)
    end,
  })
end

local openDisplayOptions = function(modal)
  openDropdown(modal, NodeDisplayOptionsMenu, {
    getShowCandidates = function()
      return modal.showCandidates
    end,
    onShowCandidatesChange = function(showCandidates)
      M.setShowCandidates(modal, showCandidates)
    end,
  })
end

local feedKey = function(key)
  vim.api.nvim_feedkeys(vim.keycode(key), "n", false)
end

local pressRight = function(modal)
  if NodeTypeChipsSearchInput.pressRight(modal.input) then
    return
  end
  local canOpenPreview = not modal.isPreviewOpen
    and nodeSearchView.getActiveResult(modal) ~= nil
    and NodeTypeChipsSearchInput.isCaretAtEnd(modal.input)
  if canOpenPreview then
    M.setPreviewOpen(modal, true)
    return
  end
  feedKey("<Right>")
end

local pressLeft = function(modal)
  if NodeTypeChipsSearchInput.pressLeft(modal.input) then
    return
  end
  local canClosePreview = modal.isPreviewOpen
    and NodeTypeChipsSearchInput.isCaretAtEnd(modal.input)
  if canClosePreview then
    M.setPreviewOpen(modal, false)
    return
  end
  feedKey("<Left>")
end

local pressBackspace = function(modal)
  if not NodeTypeChipsSearchInput.pressBackspace(modal.input) then
    feedKey("<BS>")
  end
end

local pressDelete = function(modal)
  if not NodeTypeChipsSearchInput.pressDelete(modal.input) then
    feedKey("<Del>")
  end
end

local commitNodeType = function(modal)
  NodeTypeChipsSearchInput.commitNodeType(modal.input)
end

local moveDown = function(modal)
  M.moveActiveIndex(modal, 1)
end

local moveUp = function(modal)
  M.moveActiveIndex(modal, -1)
end

local openInWindow = function(modal)
  M.openActiveResult(modal, "edit")
end

local openInNewTab = function(modal)
  M.openActiveResult(modal, "tab")
end

local openInSplit = function(modal)
  M.openActiveResult(modal, "split")
end

local KEY_ACTIONS = {
  { keys = { "<Down>", "<C-n>" }, run = moveDown },
  { keys = { "<Up>", "<C-p>" }, run = moveUp },
  { keys = { "<CR>" }, run = openInWindow },
  { keys = { "<C-t>" }, run = openInNewTab },
  { keys = { "<S-CR>", "<C-s>" }, run = openInSplit },
  { keys = { "<C-CR>", "<C-l>" }, run = M.insertLinkToActiveResult },
  { keys = { "<Right>" }, run = pressRight },
  { keys = { "<Left>" }, run = pressLeft },
  { keys = { "<BS>" }, modes = { "i" }, run = pressBackspace },
  { keys = { "<Del>" }, run = pressDelete },
  { keys = { "<Tab>" }, run = commitNodeType },
  { keys = { NodeTypeFilterMenu.TOGGLE_KEY }, run = openTypeFilter },
  { keys = { NodeSortMenu.TOGGLE_KEY }, run = openSortMenu },
  { keys = { NodeDisplayOptionsMenu.TOGGLE_KEY }, run = openDisplayOptions },
  { keys = { "<Esc>", "<C-c>" }, run = M.close },
}

local setKeymaps = function(modal)
  for _, action in ipairs(KEY_ACTIONS) do
    for _, key in ipairs(action.keys) do
      vim.keymap.set(
        action.modes or { "i", "n" },
        key,
        errors.guard(CONTEXT, function()
          action.run(modal)
        end),
        { buffer = modal.promptBufnr, nowait = true }
      )
    end
  end
end

local renderInput = function(modal)
  if not nodeSearchView.isMounted(modal) then
    return
  end
  NodeTypeChipsSearchInput.render(modal.input)
  vim.api.nvim_win_set_config(modal.listWinid, {
    footer = nodeSearchView.formatModalFooter(modal),
  })
end

local followFocus = function(modal)
  local winid = vim.api.nvim_get_current_win()
  if modal.dropdown and SearchDropdown.hasWindow(modal.dropdown, winid) then
    return
  end
  if winid ~= modal.promptWinid then
    M.close(modal)
    return
  end
  if modal.dropdown then
    SearchDropdown.close(modal.dropdown)
  end
end

local watch = function(modal)
  local listen = function(events, bufnr, run)
    vim.api.nvim_create_autocmd(events, {
      group = modal.augroup,
      buffer = bufnr,
      callback = errors.guard(CONTEXT, run),
    })
  end
  listen("InsertCharPre", modal.promptBufnr, function()
    NodeTypeChipsSearchInput.beginTyping(modal.input)
  end)
  listen({ "TextChangedI", "TextChanged" }, modal.promptBufnr, function()
    NodeTypeChipsSearchInput.finishTyping(modal.input)
    renderInput(modal)
  end)
  listen({ "CursorMovedI", "CursorMoved" }, modal.promptBufnr, function()
    renderInput(modal)
  end)
  listen("WinEnter", nil, function()
    vim.schedule(errors.guard(CONTEXT, function()
      if not modal.isClosed then
        followFocus(modal)
      end
    end))
  end)
end

local mount = function(modal)
  local layout = nodeSearchView.computeLayout(modal)
  modal.listBufnr = nodeSearchView.makeScratchBuffer()
  modal.listWinid = vim.api.nvim_open_win(
    modal.listBufnr,
    false,
    nodeSearchView.toWindowConfig(layout.list, { focusable = false })
  )
  vim.wo[modal.listWinid].wrap = false
  vim.wo[modal.listWinid].cursorline = false

  modal.promptBufnr = nodeSearchView.makeScratchBuffer()
  modal.promptWinid = vim.api.nvim_open_win(
    modal.promptBufnr,
    true,
    nodeSearchView.toWindowConfig(layout.prompt)
  )
  modal.input = NodeTypeChipsSearchInput.new({
    bufnr = modal.promptBufnr,
    winid = modal.promptWinid,
    nodeTypes = modal.plugin.settings.nodeTypes,
    getSelectedNodeTypeIds = function()
      return modal.selectedNodeTypeIds
    end,
    onSelectedNodeTypeIdsChange = function(ids)
      M.setSelectedNodeTypeIds(modal, ids)
    end,
    onQueryChange = function(query)
      scheduleQuery(modal, query)
    end,
    onFocusChange = function()
      renderInput(modal)
    end,
  })
  setKeymaps(modal)
  watch(modal)
  vim.cmd.startinsert()
end

local loadNodes = function(plugin)
  local isLoaded, nodes = pcall(function()
    return QueryEngine.new(plugin):getSearchableNodes(plugin.settings.nodeTypes)
  end)
  if isLoaded then
    return { status = "ready", nodes = nodes }
  end
  local message = errors.message(nodes)
  notice(
    "Could not load discourse nodes: " .. message,
    nil,
    vim.log.levels.ERROR
  )
  return { status = "error", message = message }
end

---@return NodeSearchModal?
function M.getActive()
  return activeModal
end

---@param params { plugin: DiscourseGraphPlugin, editor?: Editor, file?: TFile }
---@return NodeSearchModal
function M.open(params)
  if activeModal then
    M.close(activeModal)
  end
  local plugin = params.plugin
  defineHighlights(plugin)

  local modal = {
    plugin = plugin,
    insertTarget = editorInsertTarget.snapshotInsertTarget(
      plugin,
      params.editor
    ),
    originWinid = vim.api.nvim_get_current_win(),
    nodesState = { status = "loading" },
    query = "",
    selectedNodeTypeIds = {},
    sortKey = discourseNodeSort.DEFAULT_SORT_KEY,
    sortDirection = discourseNodeSort.DEFAULT_SORT_DIRECTION,
    showCandidates = false,
    tagCandidates = {},
    isPreviewOpen = false,
    activeIndex = 1,
    results = {},
    userNames = {},
    augroup = vim.api.nvim_create_augroup(AUGROUP, { clear = true }),
    isClosed = false,
  }
  activeModal = modal
  mount(modal)
  nodeSearchView.render(modal)
  vim.cmd.redraw()

  modal.nodesState = loadNodes(plugin)
  modal.userNames = discourseNodeAuthor.useAuthorNames({
    plugin = plugin,
    candidates = modal.nodesState.nodes,
  }, function(userNames)
    modal.userNames = userNames
    if not modal.isClosed then
      refresh(modal)
    end
  end)

  refresh(modal)
  return modal
end

return M
