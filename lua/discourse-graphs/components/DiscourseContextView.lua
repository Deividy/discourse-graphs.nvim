local RelationshipSection =
  require("discourse-graphs.components.RelationshipSection")
local codeReferences = require("discourse-graphs.utils.codeReferences")
local colorUtils = require("discourse-graphs.utils.colorUtils")
local config = require("discourse-graphs.config")
local console = require("discourse-graphs.utils.console")
local discourseLinkFrontmatter =
  require("discourse-graphs.utils.discourseLinkFrontmatter")
local errors = require("discourse-graphs.utils.errors")
local getSourceDates =
  require("discourse-graphs.components.sourceDates").getSourceDates
local notice = require("discourse-graphs.utils.notice").notice
local pluginRegistry = require("discourse-graphs.plugin")
local publishNode = require("discourse-graphs.utils.publishNode")
local relationsIndex = require("discourse-graphs.utils.relationsIndex")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local types = require("discourse-graphs.types")
local values = require("discourse-graphs.utils.values")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local DISPLAY_TEXT = "Discourse context"
local AUGROUP_NAME = "DiscourseGraphsDiscourseContextView"
local NAMESPACE = vim.api.nvim_create_namespace("dg-discourse-context-view")
local UNNAMED_NODE_TYPE = "Unnamed Node Type"
local COLOR_DOT = "●"
local RELATIONSHIPS_TITLE = "Relationships"
local CODE_TITLE = "Code"
local CODE_NODES_TITLE = "Discourse nodes"
local NO_CODE_NODES = "No discourse nodes reference this file"
local REFRESH_LABEL = "🔄 Refresh"
local REFRESHING_LABEL = "Refreshing..."
local VIEW_ONLY_LABEL = "View only"
local PUBLISH_LABEL = "Publish"
local SPLIT_COMMANDS = { left = "topleft vsplit", right = "botright vsplit" }

M.KEYMAPS = {
  createBase = "b",
  refresh = "r",
  publish = "p",
  close = "q",
}

local WINDOW_OPTIONS = {
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  wrap = true,
  linebreak = true,
  winfixwidth = true,
  cursorline = true,
  spell = false,
  list = false,
}

---@class DiscourseContextViewRow
---@field kind string
---@field entry? LinkedEntry
---@field group? GroupedRelation
---@field isTentative? boolean
---@field reference? CodeReference

---@class DiscourseContextViewState
---@field plugin DiscourseGraphPlugin
---@field bufnr integer
---@field winid integer
---@field activeFile? TFile
---@field showTentative boolean
---@field isRefreshing boolean
---@field rows table<integer, DiscourseContextViewRow>
---@field nodeType? DiscourseNode
---@field unsubscribe? fun()
---@field augroup? integer

---@type DiscourseContextViewState?
local view = nil

local isOpen = function()
  return view ~= nil
    and vim.api.nvim_win_is_valid(view.winid)
    and vim.api.nvim_buf_is_valid(view.bufnr)
end

local makeContent = function()
  return { lines = {}, rows = {}, highlights = {} }
end

local addLine = function(content, text, row, highlight)
  table.insert(content.lines, text)
  content.rows[#content.lines] = row
  if highlight then
    table.insert(content.highlights, {
      line = #content.lines - 1,
      group = highlight.group,
      startCol = highlight.startCol or 0,
      endCol = highlight.endCol or #text,
    })
  end
end

local formatImportTooltip = function(plugin, frontmatter)
  local formattedWorkspaceName = typeUtils.getAndFormatImportSource(
    frontmatter.importedFromRid,
    plugin.settings.spaceNames
  )
  local hasAuthor = type(frontmatter.authorId) == "number"
    and frontmatter.authorId ~= 0
  local author = hasAuthor
      and string.format(
        "By %s. ",
        typeUtils.getUserNameById(plugin, frontmatter.authorId)
      )
    or ""
  return string.format(
    "Imported from %s. %sDirect edits will be overwritten when refreshed.",
    formattedWorkspaceName,
    author
  )
end

local addHeader = function(content, state, frontmatter)
  local plugin, nodeType = state.plugin, state.nodeType
  local isTruthy = values.isTruthy
  local name = isTruthy(nodeType.name) and nodeType.name or UNNAMED_NODE_TYPE

  if isTruthy(nodeType.color) then
    addLine(content, string.format("%s %s", COLOR_DOT, name), nil, {
      group = colorUtils.getColorHighlight(nodeType.color),
      endCol = #COLOR_DOT,
    })
  else
    addLine(content, name)
  end
  addLine(
    content,
    string.format("[Create Base view for %s nodes]", name),
    { kind = "createBase" }
  )

  if not isTruthy(frontmatter.importedFromRid) then
    if plugin.settings.syncModeEnabled then
      local groupCount = #publishNode.getPublishedToGroups(frontmatter)
      local label = groupCount > 0
          and string.format("Published (%d)", groupCount)
        or PUBLISH_LABEL
      addLine(content, string.format("[%s]", label), { kind = "publish" })
    end
    return
  end
  local label = state.isRefreshing and REFRESHING_LABEL or REFRESH_LABEL
  addLine(content, string.format("[%s]", label), { kind = "refresh" })
  addLine(
    content,
    string.format(
      "%s  %s",
      VIEW_ONLY_LABEL,
      formatImportTooltip(plugin, frontmatter)
    ),
    nil,
    { group = "WarningMsg", endCol = #VIEW_ONLY_LABEL }
  )
  local sourceDates = getSourceDates({
    isImported = true,
    lastModified = frontmatter.lastModified,
    stat = workspace.stat(state.activeFile),
  })
  if sourceDates then
    addLine(content, "Created in source: " .. sourceDates.createdAt.label)
    addLine(
      content,
      "Last modified in source: " .. sourceDates.modifiedAt.label
    )
  end
end

local findEmptyState = function(state)
  local activeFile = state.activeFile
  if not activeFile then
    return "No file is open", nil
  end
  if not workspace.exists(activeFile) then
    return "File metadata not available", nil
  end

  local frontmatter =
    discourseLinkFrontmatter.getFileFrontmatter(state.plugin, activeFile)
  if not frontmatter then
    return "No discourse node data found", nil
  end
  if not values.isTruthy(frontmatter.nodeTypeId) then
    return "Not a discourse node (no nodeTypeId)", nil
  end

  state.nodeType =
    typeUtils.getNodeTypeById(state.plugin, frontmatter.nodeTypeId)
  if not state.nodeType then
    return string.format(
      "Unknown node type: %s",
      tostring(frontmatter.nodeTypeId)
    ),
      nil
  end
  return nil, frontmatter
end

local addCodeNodes = function(content, state)
  local references =
    codeReferences.getReferencesToFile(state.plugin, state.activeFile)
  if #references == 0 then
    addLine(content, NO_CODE_NODES)
    return
  end
  addLine(content, CODE_NODES_TITLE, nil, { group = "Title" })
  addLine(content, "")
  for _, reference in ipairs(references) do
    addLine(
      content,
      string.format("%s %s", COLOR_DOT, reference.node.basename),
      { kind = "codeNode", reference = reference },
      {
        group = colorUtils.getColorHighlight(reference.nodeType.color),
        endCol = #COLOR_DOT,
      }
    )
    addLine(
      content,
      "    " .. codeReferences.formatLocation(reference),
      { kind = "code", reference = reference }
    )
  end
end

local addCode = function(content, state)
  local references =
    codeReferences.getReferencesOfNode(state.plugin, state.activeFile)
  if #references == 0 then
    return
  end
  addLine(content, CODE_TITLE, nil, { group = "Title" })
  addLine(content, "")
  for _, reference in ipairs(references) do
    addLine(
      content,
      "    " .. codeReferences.formatLocation(reference),
      { kind = "code", reference = reference }
    )
  end
  addLine(content, "")
end

local renderContent = function(state)
  local content = makeContent()
  addLine(content, DISPLAY_TEXT, nil, { group = "Title" })
  addLine(content, "")

  state.nodeType = nil
  local isCode = state.activeFile
    and codeReferences.isCodeFile(state.activeFile)
    and workspace.exists(state.activeFile)
  if isCode then
    addCodeNodes(content, state)
    return content
  end
  local emptyState, frontmatter = findEmptyState(state)
  if emptyState then
    addLine(content, emptyState)
    return content
  end

  addHeader(content, state, frontmatter)
  addLine(content, "")
  addCode(content, state)
  addLine(content, RELATIONSHIPS_TITLE, nil, { group = "Title" })
  addLine(content, "")

  local section = RelationshipSection.render({
    plugin = state.plugin,
    activeFile = state.activeFile,
    showTentative = state.showTentative,
  })
  for index, line in ipairs(section.lines) do
    addLine(content, line, section.rows[index])
  end
  return content
end

local updateView = function()
  if not isOpen() then
    return
  end
  local state = view
  state.plugin = pluginRegistry.getPlugin(state.plugin.workspacePath)
    or state.plugin

  local content = renderContent(state)
  state.rows = content.rows
  vim.bo[state.bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(state.bufnr, 0, -1, false, content.lines)
  vim.bo[state.bufnr].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.bufnr, NAMESPACE, 0, -1)
  for _, highlight in ipairs(content.highlights) do
    vim.api.nvim_buf_set_extmark(
      state.bufnr,
      NAMESPACE,
      highlight.line,
      highlight.startCol,
      { end_col = highlight.endCol, hl_group = highlight.group }
    )
  end
end

M.refresh = updateView

local setViewSource = function(state)
  workspace.setViewSource(state.bufnr, {
    workspacePath = state.plugin.workspacePath,
    filePath = state.activeFile and state.activeFile.absolutePath,
  })
end

---@param file TFile?
function M.setActiveFile(file)
  if not view then
    return
  end
  local previousPath = view.activeFile and view.activeFile.path
  local isSameFile = (file and file.path) == previousPath
  view.activeFile = file
  setViewSource(view)
  if not isSameFile then
    view.showTentative = true
    view.isRefreshing = false
  end
  updateView()
end

local getCursorRow = function()
  local line = vim.api.nvim_win_get_cursor(view.winid)[1]
  return view.rows[line]
end

local handleRefresh = function()
  local state = view
  local activeFile = state.activeFile
  if not activeFile or state.isRefreshing then
    return
  end
  local importNodes = require("discourse-graphs.utils.importNodes")

  state.isRefreshing = true
  updateView()
  importNodes.refreshImportedFile(
    { plugin = state.plugin, file = activeFile },
    function(err, result)
      state.isRefreshing = false
      updateView()
      if err then
        console.error("Refresh failed:", err)
        notice(
          string.format("Refresh failed: %s", errors.message(err)),
          ERROR_NOTICE_MS
        )
        return
      end
      if result and result.success then
        notice("File refreshed successfully", INFO_NOTICE_MS)
        return
      end
      notice(
        string.format(
          "Failed to refresh file: %s",
          result and result.error or "Unknown error"
        ),
        ERROR_NOTICE_MS
      )
    end
  )
end

local HEADER_ACTIONS = {
  createBase = function()
    require("discourse-graphs.utils.baseForNodeType").createBaseForNodeType(
      view.plugin,
      view.nodeType
    )
  end,
  refresh = handleRefresh,
  publish = function()
    require("discourse-graphs.components.PublishGroupDropdown").open({
      plugin = view.plugin,
      file = view.activeFile,
      onPublish = updateView,
    })
  end,
}

local ROW_ACTIONS = {
  codeNode = function(row)
    RelationshipSection.openLinkedFile(row.reference.node)
  end,
  code = function(row)
    local reference = row.reference
    local file = codeReferences.findCodeFile(view.plugin, reference.path)
    if not file then
      notice(reference.path .. " does not exist", INFO_NOTICE_MS)
      return
    end
    RelationshipSection.openLinkedFile(file)
    if reference.firstLine then
      local lineCount = vim.api.nvim_buf_line_count(0)
      vim.cmd.normal({ "m'", bang = true })
      vim.api.nvim_win_set_cursor(
        0,
        { math.min(reference.firstLine, lineCount), 0 }
      )
    end
  end,
}

local hasHeaderRow = function(kind)
  for _, row in pairs(view.rows) do
    if row.kind == kind then
      return true
    end
  end
  return false
end

local runHeaderAction = function(kind)
  if isOpen() and hasHeaderRow(kind) then
    HEADER_ACTIONS[kind]()
  end
end

local getSectionContext = function()
  if not isOpen() or not view.nodeType then
    return nil
  end
  return {
    plugin = view.plugin,
    activeFile = view.activeFile,
    row = getCursorRow(),
    toggleTentative = function()
      view.showTentative = not view.showTentative
      updateView()
    end,
  }
end

local closeView = function()
  local state = view
  view = nil
  if not state then
    return
  end
  if state.unsubscribe then
    state.unsubscribe()
  end
  if state.augroup then
    vim.api.nvim_del_augroup_by_id(state.augroup)
  end
  local showsView = vim.api.nvim_win_is_valid(state.winid)
    and vim.api.nvim_win_get_buf(state.winid) == state.bufnr
  if not showsView then
    return
  end
  if #vim.api.nvim_list_wins() > 1 then
    vim.api.nvim_win_close(state.winid, true)
    return
  end
  vim.api.nvim_win_call(state.winid, vim.cmd.enew)
end

local setKeymaps = function(bufnr)
  RelationshipSection.setKeymaps(bufnr, getSectionContext)

  local map = function(key, name, callback)
    vim.keymap.set("n", key, errors.guard(DISPLAY_TEXT, callback), {
      buffer = bufnr,
      nowait = true,
      desc = name,
    })
  end
  map(RelationshipSection.KEYMAPS.open, "open", function()
    local row = isOpen() and getCursorRow()
    if row and HEADER_ACTIONS[row.kind] then
      HEADER_ACTIONS[row.kind]()
      return
    end
    if row and ROW_ACTIONS[row.kind] then
      ROW_ACTIONS[row.kind](row)
      return
    end
    RelationshipSection.runAction("open", getSectionContext())
  end)
  for _, kind in ipairs({ "createBase", "refresh", "publish" }) do
    map(M.KEYMAPS[kind], kind, function()
      runHeaderAction(kind)
    end)
  end
  map(M.KEYMAPS.close, "close", closeView)
end

local isWorkspaceBuffer = function(bufnr)
  local winid = vim.api.nvim_get_current_win()
  local isFloating = vim.api.nvim_win_get_config(winid).relative ~= ""
  if isFloating then
    return false
  end
  return vim.bo[bufnr].buftype == ""
    or workspace.getViewSource(bufnr).filePath ~= nil
end

local followActiveFile = function(event)
  if not isOpen() or event.buf == view.bufnr then
    return
  end
  if isWorkspaceBuffer(event.buf) then
    M.setActiveFile(workspace.getActiveFile(view.plugin, event.buf))
  end
end

local registerEvents = function(state)
  local group = vim.api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
  state.augroup = group
  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = errors.guard(DISPLAY_TEXT, followActiveFile),
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(state.winid),
    callback = vim.schedule_wrap(errors.guard(DISPLAY_TEXT, function()
      if view == state then
        closeView()
      end
    end)),
  })
  state.unsubscribe = relationsIndex.onChange(state.plugin, updateView)
end

local openView = function(plugin)
  local viewConfig = config.get().discourseContextView
  local activeFile = workspace.getActiveFile(plugin)
  local previousWindow = vim.api.nvim_get_current_win()

  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].filetype = types.VIEW_TYPE_DISCOURSE_CONTEXT
  vim.api.nvim_buf_set_name(bufnr, types.VIEW_TYPE_DISCOURSE_CONTEXT)

  vim.cmd(SPLIT_COMMANDS[viewConfig.side])
  local winid = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(winid, bufnr)
  vim.api.nvim_win_set_width(winid, viewConfig.width)
  for option, value in pairs(WINDOW_OPTIONS) do
    vim.wo[winid][0][option] = value
  end
  vim.api.nvim_set_current_win(previousWindow)

  view = {
    plugin = plugin,
    bufnr = bufnr,
    winid = winid,
    activeFile = activeFile,
    showTentative = true,
    isRefreshing = false,
    rows = {},
  }
  setViewSource(view)
  setKeymaps(bufnr)
  registerEvents(view)
  updateView()
end

---@param plugin DiscourseGraphPlugin
function M.toggleDiscourseContextView(plugin)
  if isOpen() then
    closeView()
    return
  end
  closeView()
  openView(plugin)
end

return M
