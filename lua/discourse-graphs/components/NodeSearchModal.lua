local QueryEngine = require("discourse-graphs.services.QueryEngine")
local NodeDisplayOptionsMenu =
  require("discourse-graphs.components.NodeDisplayOptionsMenu")
local NodeSortMenu = require("discourse-graphs.components.NodeSortMenu")
local NodeTypeChipsSearchInput =
  require("discourse-graphs.components.NodeTypeChipsSearchInput")
local NodeTypeFilterMenu =
  require("discourse-graphs.components.NodeTypeFilterMenu")
local SearchDropdown = require("discourse-graphs.components.SearchDropdown")
local discourseNodeAuthor =
  require("discourse-graphs.utils.discourseNodeAuthor")
local discourseNodeSort = require("discourse-graphs.utils.discourseNodeSort")
local editorInsertTarget = require("discourse-graphs.utils.editorInsertTarget")
local errors = require("discourse-graphs.utils.errors")
local formatFooter =
  require("discourse-graphs.components.NodeSearchFooter").formatFooter
local formatTimestamp =
  require("discourse-graphs.utils.localeDate").formatTimestamp
local getNodeTypeBadge =
  require("discourse-graphs.utils.nodeTypeBadge").getNodeTypeBadge
local jsString = require("discourse-graphs.utils.jsString")
local nodeTypeHighlights =
  require("discourse-graphs.components.nodeTypeHighlights")
local notice = require("discourse-graphs.utils.notice").notice
local splitFrontmatter =
  require("discourse-graphs.utils.splitFrontmatter").splitFrontmatter
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local MAX_VISIBLE_RESULTS = 50
local SEARCH_DEBOUNCE_MS = 250
local CONTEXT = "Open node search"
local LOADING = "Loading discourse nodes…"
local NO_RESULTS = "No results"
local EMPTY_NOTE = "This note is empty."
local NO_SELECTION = "Select a result to preview it."
local BADGE_COLUMN_WIDTH = 5
local MAX_WIDTH_COLUMNS = 110
local MAX_HEIGHT_LINES = 24
local SCREEN_MARGIN_COLUMNS = 4
local SCREEN_MARGIN_LINES = 8
local PROMPT_HEIGHT_LINES = 1
local BORDER_LINES = 2
local LIST_WIDTH_RATIO_WITH_PREVIEW = 0.4
local AUGROUP = "discourse-graphs-node-search"
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs-node-search")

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
  for name, link in pairs(HIGHLIGHTS) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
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
      local row = vim.tbl_extend("force", sorted[index], {})
      row.nodeType = nodeType
      table.insert(rows, row)
    end
  end
  return rows
end

local getActiveResult = function(modal)
  return modal.results[modal.activeIndex] or modal.results[1]
end

local isActiveResultLinkable = function(modal)
  local activeResult = getActiveResult(modal)
  return activeResult ~= nil and activeResult.tagLine == nil
end

local isMounted = function(modal)
  return modal.promptWinid ~= nil
    and vim.api.nvim_win_is_valid(modal.promptWinid)
end

local formatModalFooter = function(modal)
  local isReady = modal.nodesState.status == "ready"
  return formatFooter({
    canAct = isReady and getActiveResult(modal) ~= nil,
    canInsertLink = modal.insertTarget ~= nil,
    isActiveResultLinkable = isActiveResultLinkable(modal),
    isPreviewOpen = modal.isPreviewOpen,
    isPreviewToggleVisible = NodeTypeChipsSearchInput.isCaretAtEnd(modal.input),
  })
end

local formatListTitle = function(modal)
  local parts = {
    NodeSortMenu.formatTitle({
      sortKey = modal.sortKey,
      direction = modal.sortDirection,
    }),
  }
  if modal.showCandidates then
    table.insert(parts, NodeDisplayOptionsMenu.SHOW_CANDIDATES_LABEL)
  end
  return " " .. table.concat(parts, " · ") .. " "
end

local formatFilterTrigger = function(modal)
  local nodeTypes = modal.plugin.settings.nodeTypes
  if #nodeTypes == 0 then
    return NodeTypeFilterMenu.NO_NODE_TYPES
  end
  local label = string.format(
    "%s %s",
    NodeTypeFilterMenu.TOGGLE_KEY,
    NodeTypeFilterMenu.TITLE
  )
  local isFilterActive = NodeTypeFilterMenu.isFilterActive({
    nodeTypes = nodeTypes,
    selectedNodeTypeIds = modal.selectedNodeTypeIds,
  })
  if not isFilterActive then
    return label
  end
  return string.format("%s, %d selected", label, #modal.selectedNodeTypeIds)
end

local formatPromptTitle = function(modal)
  return string.format(
    " %s  %s %s  %s %s ",
    formatFilterTrigger(modal),
    NodeSortMenu.TOGGLE_KEY,
    NodeSortMenu.TITLE,
    NodeDisplayOptionsMenu.TOGGLE_KEY,
    NodeDisplayOptionsMenu.TITLE
  )
end

local computeLayout = function(modal)
  local width =
    math.min(MAX_WIDTH_COLUMNS, vim.o.columns - SCREEN_MARGIN_COLUMNS)
  local height = math.min(MAX_HEIGHT_LINES, vim.o.lines - SCREEN_MARGIN_LINES)
  local row = math.floor((vim.o.lines - height) / 2) - BORDER_LINES
  local col = math.floor((vim.o.columns - width) / 2)
  local listRow = row + PROMPT_HEIGHT_LINES + BORDER_LINES
  local listWidth = modal.isPreviewOpen
      and math.floor(width * LIST_WIDTH_RATIO_WITH_PREVIEW)
    or width
  return {
    prompt = { row = row, col = col, width = width, height = 1 },
    list = { row = listRow, col = col, width = listWidth, height = height },
    preview = {
      row = listRow,
      col = col + listWidth + BORDER_LINES,
      width = math.max(width - listWidth - BORDER_LINES, 1),
      height = height,
    },
  }
end

local toWindowConfig = function(box, extra)
  return vim.tbl_extend("force", {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    row = math.max(box.row, 0),
    col = box.col,
    width = math.max(box.width, 1),
    height = math.max(box.height, 1),
  }, extra or {})
end

local makeScratchBuffer = function()
  local source = workspace.getViewSource(vim.api.nvim_get_current_buf())
  local bufnr = vim.api.nvim_create_buf(false, true)
  workspace.setViewSource(bufnr, source)
  vim.bo[bufnr].bufhidden = "wipe"
  return bufnr
end

local setLines = function(bufnr, lines)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
end

local closeWindow = function(winid)
  if winid and vim.api.nvim_win_is_valid(winid) then
    vim.api.nvim_win_close(winid, true)
  end
end

local countLines = function(text)
  return select(2, text:gsub("\n", ""))
end

---@param content string
---@return string[]
---@return integer
function M.toPreviewLines(content)
  local text = content:gsub("\r\n", "\n")
  local trimmed = jsString.trim(text)
  if trimmed == "" then
    return { EMPTY_NOTE }, 0
  end
  local body = splitFrontmatter(trimmed).body
  local shown = body:gsub("^%s*\n", "")
  local shownWithTail = shown .. text:sub(#jsString.trimEnd(text) + 1)
  local hiddenLineCount = countLines(text) - countLines(shownWithTail)
  return vim.split(shown, "\n", { plain = true }), hiddenLineCount
end

local formatPreviewFooter = function(modal, result)
  local stats = workspace.stat(result.file) or { ctime = 0, mtime = 0 }
  local authorName = discourseNodeAuthor.resolveAuthorName({
    plugin = modal.plugin,
    file = result.file,
    userNames = modal.userNames,
  })
  return string.format(
    " Created %s · Modified %s · %s ",
    formatTimestamp({ epochMs = stats.ctime }),
    formatTimestamp({ epochMs = stats.mtime }),
    authorName
  )
end

local renderPreview = function(modal)
  if not modal.isPreviewOpen or not isMounted(modal) then
    closeWindow(modal.previewWinid)
    modal.previewWinid = nil
    return
  end

  local result = getActiveResult(modal)
  local layout = computeLayout(modal)
  local config = toWindowConfig(layout.preview, {
    title = result and (" " .. result.title .. " ") or "",
    footer = result and formatPreviewFooter(modal, result) or "",
    focusable = false,
  })
  local isOpen = modal.previewWinid
    and vim.api.nvim_win_is_valid(modal.previewWinid)
  if isOpen then
    vim.api.nvim_win_set_config(modal.previewWinid, config)
  else
    modal.previewBufnr = makeScratchBuffer()
    vim.bo[modal.previewBufnr].syntax = "markdown"
    modal.previewWinid =
      vim.api.nvim_open_win(modal.previewBufnr, false, config)
    vim.wo[modal.previewWinid].wrap = true
  end

  local lines, hiddenLineCount = { NO_SELECTION }, 0
  if result then
    lines, hiddenLineCount = M.toPreviewLines(workspace.read(result.file) or "")
  end
  setLines(modal.previewBufnr, lines)
  vim.api.nvim_buf_clear_namespace(modal.previewBufnr, NAMESPACE, 0, -1)
  local taggedLine = result
    and result.tagLine
    and result.tagLine.line - hiddenLineCount
  if not taggedLine or taggedLine < 0 or taggedLine >= #lines then
    vim.api.nvim_win_set_cursor(modal.previewWinid, { 1, 0 })
    return
  end
  vim.api.nvim_win_set_cursor(modal.previewWinid, { taggedLine + 1, 0 })
  vim.api.nvim_buf_set_extmark(modal.previewBufnr, NAMESPACE, taggedLine, 0, {
    line_hl_group = "DgSearchPreviewFlash",
  })
end

local formatBadgeColumn = function(row)
  local badge = row.nodeType.badge
  local padding = BADGE_COLUMN_WIDTH - vim.fn.strdisplaywidth(badge)
  return badge .. string.rep(" ", math.max(padding, 1))
end

local formatRow = function(row)
  return formatBadgeColumn(row) .. row.title
end

local formatCandidateDetail = function(row)
  return string.format(
    "#%s · %s · L%d",
    row.tagLine.tag,
    row.file.basename,
    row.tagLine.line + 1
  )
end

local decorateRow = function(modal, row, line)
  local mark = function(col, options)
    vim.api.nvim_buf_set_extmark(modal.listBufnr, NAMESPACE, line, col, options)
  end
  local getGroup = row.tagLine and nodeTypeHighlights.getColorGroup
    or nodeTypeHighlights.getBadgeGroup
  local titleStart = #formatBadgeColumn(row)
  mark(0, {
    end_col = #row.nodeType.badge,
    hl_group = getGroup(row.nodeType.index),
  })
  for _, match in ipairs(row.match.matches) do
    mark(titleStart + match[1], {
      end_col = titleStart + match[2],
      hl_group = "DgSearchMatch",
    })
  end
  if row.tagLine then
    mark(0, {
      virt_text = { { formatCandidateDetail(row), "DgSearchMuted" } },
      virt_text_pos = "eol",
    })
  end
  if line + 1 == modal.activeIndex then
    mark(0, { line_hl_group = "DgSearchActive" })
  end
end

local formatEmptyState = function(modal)
  if modal.nodesState.status == "loading" then
    return LOADING
  end
  if modal.nodesState.status == "error" then
    return "Could not load discourse nodes. " .. modal.nodesState.message
  end
  return NO_RESULTS
end

local render = function(modal)
  if not isMounted(modal) then
    return
  end
  local layout = computeLayout(modal)
  vim.api.nvim_win_set_config(
    modal.promptWinid,
    toWindowConfig(layout.prompt, { title = formatPromptTitle(modal) })
  )
  vim.api.nvim_win_set_config(
    modal.listWinid,
    toWindowConfig(layout.list, {
      title = formatListTitle(modal),
      footer = formatModalFooter(modal),
      focusable = false,
    })
  )
  NodeTypeChipsSearchInput.render(modal.input)

  vim.api.nvim_buf_clear_namespace(modal.listBufnr, NAMESPACE, 0, -1)
  if #modal.results == 0 then
    setLines(modal.listBufnr, { formatEmptyState(modal) })
    renderPreview(modal)
    return
  end
  setLines(modal.listBufnr, vim.tbl_map(formatRow, modal.results))
  for index, row in ipairs(modal.results) do
    decorateRow(modal, row, index - 1)
  end
  vim.api.nvim_win_set_cursor(modal.listWinid, { modal.activeIndex, 0 })
  renderPreview(modal)
end

local refresh = function(modal)
  modal.results = M.getResults(modal)
  modal.activeIndex = 1
  render(modal)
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
  closeWindow(modal.promptWinid)
  closeWindow(modal.listWinid)
  closeWindow(modal.previewWinid)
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
  render(modal)
end

---@param modal NodeSearchModal
---@param openKind "edit"|"tab"|"split"
function M.openActiveResult(modal, openKind)
  local activeResult = getActiveResult(modal)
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
  local activeResult = getActiveResult(modal)
  local canInsert = activeResult
    and modal.insertTarget
    and isActiveResultLinkable(modal)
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
  render(modal)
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
  if not isMounted(modal) then
    return
  end
  vim.api.nvim_set_current_win(modal.promptWinid)
  local isAtEnd = caret >= #NodeTypeChipsSearchInput.getQuery(modal.input)
  vim.api.nvim_win_set_cursor(modal.promptWinid, { 1, caret })
  vim.cmd.startinsert({ bang = isAtEnd })
  render(modal)
end

local openDropdown = function(modal, menu, params)
  local caret = vim.api.nvim_win_get_cursor(modal.promptWinid)[2]
  local layout = computeLayout(modal)
  modal.dropdown = menu.open(vim.tbl_extend("force", params, {
    row = layout.list.row,
    right = layout.prompt.col + layout.prompt.width + BORDER_LINES,
    onClose = function()
      returnToPrompt(modal, caret)
    end,
  }))
  render(modal)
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
    and getActiveResult(modal) ~= nil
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
  if not isMounted(modal) then
    return
  end
  NodeTypeChipsSearchInput.render(modal.input)
  vim.api.nvim_win_set_config(modal.listWinid, {
    footer = formatModalFooter(modal),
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
  local layout = computeLayout(modal)
  modal.listBufnr = makeScratchBuffer()
  modal.listWinid = vim.api.nvim_open_win(
    modal.listBufnr,
    false,
    toWindowConfig(layout.list, { focusable = false })
  )
  vim.wo[modal.listWinid].wrap = false
  vim.wo[modal.listWinid].cursorline = false

  modal.promptBufnr = makeScratchBuffer()
  modal.promptWinid = vim.api.nvim_open_win(
    modal.promptBufnr,
    true,
    toWindowConfig(layout.prompt)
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
  render(modal)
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
