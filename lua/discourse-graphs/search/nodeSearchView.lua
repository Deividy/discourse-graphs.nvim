local discourseNodeAuthor =
  require("discourse-graphs.search.discourseNodeAuthor")
local formatFooter =
  require("discourse-graphs.search.NodeSearchFooter").formatFooter
local formatTimestamp =
  require("discourse-graphs.lib.localeDate").formatTimestamp
local jsString = require("discourse-graphs.lib.jsString")
local NodeDisplayOptionsMenu =
  require("discourse-graphs.search.NodeDisplayOptionsMenu")
local NodeSortMenu = require("discourse-graphs.search.NodeSortMenu")
local NodeTypeChipsSearchInput =
  require("discourse-graphs.search.NodeTypeChipsSearchInput")
local NodeTypeFilterMenu = require("discourse-graphs.search.NodeTypeFilterMenu")
local nodeTypeHighlights = require("discourse-graphs.nodes.nodeTypeHighlights")
local scratchView = require("discourse-graphs.ui.scratchView")
local setLines = require("discourse-graphs.ui.setLines").setLines
local splitFrontmatter =
  require("discourse-graphs.host.frontmatter").splitFrontmatter
local workspace = require("discourse-graphs.host.workspace")

local M = {}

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
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs-node-search")

---@param modal NodeSearchModal
---@return NodeSearchResultRow?
function M.getActiveResult(modal)
  return modal.results[modal.activeIndex] or modal.results[1]
end

---@param modal NodeSearchModal
---@return boolean
function M.isActiveResultLinkable(modal)
  local activeResult = M.getActiveResult(modal)
  return activeResult ~= nil and activeResult.tagLine == nil
end

---@param modal NodeSearchModal
---@return boolean
function M.isMounted(modal)
  return modal.promptWinid ~= nil
    and vim.api.nvim_win_is_valid(modal.promptWinid)
end

---@param modal NodeSearchModal
---@return table
function M.formatModalFooter(modal)
  local isReady = modal.nodesState.status == "ready"
  return formatFooter({
    canAct = isReady and M.getActiveResult(modal) ~= nil,
    canInsertLink = modal.insertTarget ~= nil,
    isActiveResultLinkable = M.isActiveResultLinkable(modal),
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

---@param modal NodeSearchModal
---@return table<string, table>
function M.computeLayout(modal)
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

---@param box table
---@param extra? table
---@return vim.api.keyset.win_config
function M.toWindowConfig(box, extra)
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

---@return integer
function M.makeScratchBuffer()
  local source = workspace.getViewSource(vim.api.nvim_get_current_buf())
  local bufnr = vim.api.nvim_create_buf(false, true)
  workspace.setViewSource(bufnr, source)
  vim.bo[bufnr].bufhidden = "wipe"
  return bufnr
end

---@param winid? integer
function M.closeWindow(winid)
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
  if not modal.isPreviewOpen or not M.isMounted(modal) then
    M.closeWindow(modal.previewWinid)
    modal.previewWinid = nil
    return
  end

  local result = M.getActiveResult(modal)
  local layout = M.computeLayout(modal)
  local config = M.toWindowConfig(layout.preview, {
    title = result and (" " .. result.title .. " ") or "",
    footer = result and formatPreviewFooter(modal, result) or "",
    focusable = false,
  })
  local isOpen = modal.previewWinid
    and vim.api.nvim_win_is_valid(modal.previewWinid)
  if isOpen then
    vim.api.nvim_win_set_config(modal.previewWinid, config)
  else
    modal.previewBufnr = M.makeScratchBuffer()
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
  return scratchView.pad(row.nodeType.badge, BADGE_COLUMN_WIDTH)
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

---@param modal NodeSearchModal
function M.render(modal)
  if not M.isMounted(modal) then
    return
  end
  local layout = M.computeLayout(modal)
  vim.api.nvim_win_set_config(
    modal.promptWinid,
    M.toWindowConfig(layout.prompt, { title = formatPromptTitle(modal) })
  )
  vim.api.nvim_win_set_config(
    modal.listWinid,
    M.toWindowConfig(layout.list, {
      title = formatListTitle(modal),
      footer = M.formatModalFooter(modal),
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

return M
