local canvasBoard = require("discourse-graphs.canvas.view.canvasBoard")
local canvasHtml = require("discourse-graphs.canvas.view.canvasHtml")
local canvasOperations =
  require("discourse-graphs.canvas.document.canvasOperations")
local canvasOutline = require("discourse-graphs.canvas.view.canvasOutline")
local console = require("discourse-graphs.lib.console")
local constants = require("discourse-graphs.constants")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local setLines = require("discourse-graphs.ui.setLines").setLines
local uuidv4 = require("discourse-graphs.lib.generateUid").uuidv4
local values = require("discourse-graphs.lib.values")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

M.OUTLINE_MODE = "outline"
M.BOARD_MODE = "board"

local FIT_MARGIN_COLUMNS = 2
local SHORT_UUID_LENGTH = 8
local HEX_COLOR = "^#%x%x%x%x%x%x$"
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs-canvas")
local DEFAULT_HIGHLIGHTS = {
  [canvasOutline.TITLE_GROUP] = "Title",
  [canvasOutline.HEADING_GROUP] = "Identifier",
  [canvasOutline.HINT_GROUP] = "Comment",
}

---@class TldrawViewState
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field bufnr integer
---@field mode "outline"|"board"
---@field unitsPerColumn? number
---@field isFit boolean
---@field lastKnown? string
---@field rendering? CanvasRendering
---@field watcher? uv.uv_fs_event_t
---@field timer? uv.uv_timer_t

local KEY_HINTS = {
  "<CR> open · a add node · i new node · r add relation · o relations · d remove",
  "c convert to node or relation · m rename node · l edit link · p add link",
  "s outline/board · + - = zoom · v visual view · e edit Markdown · R refresh",
}

---@type table<integer, TldrawViewState>
local viewsByBufnr = {}

---@type table<string, string>
local visualViewPathsByFile = {}

---@param file TFile
---@return boolean
function M.isCanvasFile(file)
  local frontmatter = frontmatterUtils.getFrontmatter(file)
  return frontmatter ~= nil
    and values.isTruthy(frontmatter[constants.FRONTMATTER_KEY])
end

---@param file TFile
---@return TldrawViewState?
function M.findView(file)
  for _, view in pairs(viewsByBufnr) do
    if view.file.absolutePath == file.absolutePath then
      return view
    end
  end
  return nil
end

local toColorGroup = function(color)
  if type(color) ~= "string" or not color:match(HEX_COLOR) then
    return nil
  end
  local group = "DgCanvasColor" .. color:sub(2):upper()
  vim.api.nvim_set_hl(0, group, { fg = color, bold = true })
  return group
end

local applyHighlights = function(bufnr, highlights)
  for group, link in pairs(DEFAULT_HIGHLIGHTS) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
  vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
  for _, highlight in ipairs(highlights) do
    local group = toColorGroup(highlight.color) or highlight.group
    if group then
      vim.api.nvim_buf_set_extmark(
        bufnr,
        NAMESPACE,
        highlight.line,
        highlight.colStart,
        { end_col = highlight.colEnd, hl_group = group }
      )
    end
  end
end

local getFitColumns = function(view)
  local winid = vim.fn.bufwinid(view.bufnr)
  local width = vim.api.nvim_win_get_width(winid == -1 and 0 or winid)
  return width - FIT_MARGIN_COLUMNS
end

local renderBoard = function(view, description)
  local rendering = canvasOutline.makeRendering()
  canvasOutline.addHeader(rendering, view.file.basename, description)
  for _, page in ipairs(description.pages) do
    canvasOutline.addPageHeading(rendering, page)
    local unitsPerColumn = canvasBoard.addBoard(rendering, page, {
      unitsPerColumn = view.unitsPerColumn,
      fitColumns = view.isFit and getFitColumns(view) or nil,
    })
    view.unitsPerColumn = unitsPerColumn or view.unitsPerColumn
    canvasOutline.addLine(rendering, "")
    canvasOutline.addRelations(rendering, description, page)
    canvasOutline.addOthers(rendering, description, page)
  end
  return rendering
end

local renderDescription = function(view, description)
  if view.mode == M.BOARD_MODE then
    return renderBoard(view, description)
  end
  return canvasOutline.render({
    title = view.file.basename,
    description = description,
    plugin = view.plugin,
  })
end

local renderError = function(view, err)
  local rendering = canvasOutline.makeRendering()
  canvasOutline.addLine(
    rendering,
    view.file.basename,
    { group = canvasOutline.TITLE_GROUP }
  )
  if err then
    canvasOutline.addLine(rendering, errors.message(err))
  end
  return rendering
end

local addKeyHints = function(rendering)
  canvasOutline.addLine(rendering, "")
  for _, hint in ipairs(KEY_HINTS) do
    canvasOutline.addLine(rendering, hint, { group = canvasOutline.HINT_GROUP })
  end
end

local describeCanvas = function(plugin, file, content)
  if not content then
    return nil, errors.new("fileNotFound", "Canvas file cannot be read")
  end
  return canvasOperations.describeCanvas({
    plugin = plugin,
    file = file,
    content = content,
  })
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return CanvasDescription?
---@return DgError?
function M.describeFile(plugin, file)
  local content, readError = workspace.read(file)
  if not content then
    return nil, readError
  end
  return describeCanvas(plugin, file, content)
end

local writeVisualFile = function(file, description)
  local path = visualViewPathsByFile[file.absolutePath]
  if not path then
    local name = file.basename:gsub("[^%w%-_]", "-")
    local suffix = uuidv4():sub(1, SHORT_UUID_LENGTH)
    path = vim.fs.joinpath(
      vim.fs.dirname(vim.fn.tempname()),
      string.format("%s-%s.html", name, suffix)
    )
  end
  local handle, openError = io.open(path, "wb")
  if not handle then
    return nil, errors.new("unreadable", tostring(openError))
  end
  handle:write(canvasHtml.render({
    title = file.basename,
    description = description,
  }))
  handle:close()
  visualViewPathsByFile[file.absolutePath] = path
  return path, nil
end

---@param view TldrawViewState
function M.render(view)
  if not vim.api.nvim_buf_is_valid(view.bufnr) then
    return
  end
  local content = workspace.read(view.file)
  local description, describeError =
    describeCanvas(view.plugin, view.file, content)
  local rendering = description and renderDescription(view, description)
  if not rendering then
    local isCanvas = M.isCanvasFile(view.file)
    rendering = renderError(view, isCanvas and describeError or nil)
  end
  addKeyHints(rendering)

  view.lastKnown = content
  view.rendering = rendering
  setLines(view.bufnr, rendering.lines)
  applyHighlights(view.bufnr, rendering.highlights)

  if description and visualViewPathsByFile[view.file.absolutePath] then
    local _, writeError = writeVisualFile(view.file, description)
    if writeError then
      console.error("Failed to refresh the visual view", writeError)
    end
  end
end

---@param file TFile
function M.refresh(file)
  local view = M.findView(file)
  if view then
    M.render(view)
  end
end

local syncFromDisk = function(view)
  if not viewsByBufnr[view.bufnr] then
    return
  end
  local content = workspace.read(view.file)
  if content == view.lastKnown then
    return
  end
  M.render(view)
end

local closeHandle = function(handle)
  if handle and not handle:is_closing() then
    handle:stop()
    handle:close()
  end
end

local stopWatching = function(view)
  closeHandle(view.watcher)
  closeHandle(view.timer)
  view.watcher, view.timer = nil, nil
end

local startWatching = function(view)
  local sync = vim.schedule_wrap(errors.guard("Refresh canvas view", function()
    syncFromDisk(view)
  end))
  view.timer = assert(vim.uv.new_timer())
  view.watcher = assert(vim.uv.new_fs_event())
  view.watcher:start(
    vim.fs.dirname(view.file.absolutePath),
    {},
    function(_, filename)
      if filename and vim.fs.basename(filename) ~= view.file.name then
        return
      end
      view.timer:stop()
      view.timer:start(constants.CANVAS_FILE_SYNC_DEBOUNCE_MS, 0, sync)
    end
  )
end

---@param view TldrawViewState
function M.track(view)
  viewsByBufnr[view.bufnr] = view
  startWatching(view)
end

---@param view TldrawViewState
function M.closeView(view)
  stopWatching(view)
  viewsByBufnr[view.bufnr] = nil
end

---@param plugin DiscourseGraphPlugin
function M.closeAll(plugin)
  for _, view in pairs(viewsByBufnr) do
    if view.plugin.workspacePath == plugin.workspacePath then
      M.closeView(view)
    end
  end
end

---@param view TldrawViewState
---@return CanvasItem?
function M.getItemUnderCursor(view)
  local winid = vim.fn.bufwinid(view.bufnr)
  if winid == -1 or not view.rendering then
    return nil
  end
  local line = vim.api.nvim_win_get_cursor(winid)[1]
  local item = view.rendering.itemsByLine[line]
  if item then
    return item
  end
  local itemsByCell = view.rendering.itemsByCell or {}
  local column = vim.api.nvim_win_call(winid, function()
    return vim.fn.virtcol(".")
  end)
  return itemsByCell[line] and itemsByCell[line][column] or nil
end

local moveCursorToShape = function(canvasFile, shapeId)
  local view = M.findView(canvasFile)
  local winid = view and vim.fn.bufwinid(view.bufnr) or -1
  if winid == -1 or not shapeId then
    return
  end
  for line, item in pairs(view.rendering.itemsByLine) do
    if item.id == shapeId then
      vim.api.nvim_win_set_cursor(winid, { line, 0 })
      return
    end
  end
  for line, itemsByColumn in pairs(view.rendering.itemsByCell or {}) do
    for column, item in pairs(itemsByColumn) do
      if item.id == shapeId then
        local byte = vim.fn.virtcol2col(winid, line, column)
        vim.api.nvim_win_set_cursor(winid, { line, byte - 1 })
        return
      end
    end
  end
end

---@param canvasFile TFile
---@param shapeId? string
function M.showChange(canvasFile, shapeId)
  M.refresh(canvasFile)
  moveCursorToShape(canvasFile, shapeId)
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile }
---@return string?
---@return DgError?
function M.writeVisualView(params)
  local description, describeError = M.describeFile(params.plugin, params.file)
  if not description then
    return nil, describeError
  end
  return writeVisualFile(params.file, description)
end

---@param bufnr integer
---@return TldrawViewState?
function M.getView(bufnr)
  return viewsByBufnr[bufnr]
end

return M
