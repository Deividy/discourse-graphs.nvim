local assetStore =
  require("discourse-graphs.components.canvas.stores.assetStore")
local canvasBoard = require("discourse-graphs.components.canvas.canvasBoard")
local canvasHtml = require("discourse-graphs.components.canvas.canvasHtml")
local canvasOperations =
  require("discourse-graphs.components.canvas.utils.canvasOperations")
local canvasOutline =
  require("discourse-graphs.components.canvas.canvasOutline")
local canvasRecords =
  require("discourse-graphs.components.canvas.utils.canvasRecords")
local constants = require("discourse-graphs.constants")
local externalContentHandlers =
  require("discourse-graphs.components.canvas.utils.externalContentHandlers")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local relationTypeUtils =
  require("discourse-graphs.components.canvas.utils.relationTypeUtils")
local showToast =
  require("discourse-graphs.components.canvas.utils.toastUtils").showToast
local tldraw = require("discourse-graphs.components.canvas.utils.tldraw")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local values = require("discourse-graphs.utils.values")
local workspace = require("discourse-graphs.utils.workspace")
local uuidv4 = require("discourse-graphs.utils.generateUid").uuidv4

local M = {}

local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local ZOOM_FACTOR = 1.5
local MIN_UNITS_PER_COLUMN = 1
local FIT_MARGIN_COLUMNS = 2
local SHORT_UUID_LENGTH = 8
local PREVIEW_FILETYPE = "discourse-graph-canvas"
local PREVIEW_NAME_PREFIX = "discourse-graph-canvas://"
local VIEW_AS_CANVAS_COMMAND = "ViewAsCanvas"
local VIEW_AS_CANVAS_HINT = "View as canvas: :ViewAsCanvas"
local HEX_COLOR = "^#%x%x%x%x%x%x$"
local OUTLINE_MODE = "outline"
local BOARD_MODE = "board"
local RELATION_FEATURE = "Add discourse relation to canvas"
local ARROW_SHAPE_TYPE = "arrow"
local OPEN_NODE_FAILED_TITLE = "Cannot open node"

local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs-canvas")
local HINT_NAMESPACE =
  vim.api.nvim_create_namespace("discourse-graphs-canvas-hint")

local DEFAULT_HIGHLIGHTS = {
  [canvasOutline.TITLE_GROUP] = "Title",
  [canvasOutline.HEADING_GROUP] = "Identifier",
  [canvasOutline.HINT_GROUP] = "Comment",
}

local KEY_HINTS = {
  "<CR> open · a add node · i new node · r add relation · o relations · d remove",
  "c convert to node or relation · m rename node · l edit link · p add link",
  "s outline/board · + - = zoom · v visual view · e edit Markdown · R refresh",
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

---@class TldrawViewParams
---@field plugin DiscourseGraphPlugin
---@field editor? Editor
---@field file? TFile

---@type table<integer, TldrawViewState>
local viewsByBufnr = {}

---@type table<string, string>
local visualViewPathsByFile = {}

---@type table<string, boolean>
local isKeptAsMarkdown = {}

---@param file TFile
---@return boolean
function M.isCanvasFile(file)
  local frontmatter = frontmatterUtils.getFrontmatter(file)
  return frontmatter ~= nil
    and values.isTruthy(frontmatter[constants.FRONTMATTER_KEY])
end

local findView = function(file)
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
  if view.mode == BOARD_MODE then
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

local describe = function(view, content)
  if not content then
    return nil, errors.new("fileNotFound", "Canvas file cannot be read")
  end
  return canvasOperations.describeCanvas({
    plugin = view.plugin,
    file = view.file,
    content = content,
  })
end

local writeVisualView = function(plugin, file, content)
  local description, describeError = canvasOperations.describeCanvas({
    plugin = plugin,
    file = file,
    content = content,
  })
  if not description then
    return nil, describeError
  end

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

local render = function(view)
  if not vim.api.nvim_buf_is_valid(view.bufnr) then
    return
  end
  local content = workspace.read(view.file)
  local description, describeError = describe(view, content)
  local rendering = description and renderDescription(view, description)
  if not rendering then
    local isCanvas = M.isCanvasFile(view.file)
    rendering = renderError(view, isCanvas and describeError or nil)
  end
  addKeyHints(rendering)

  view.lastKnown = content
  view.rendering = rendering
  vim.bo[view.bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(view.bufnr, 0, -1, false, rendering.lines)
  vim.bo[view.bufnr].modifiable = false
  applyHighlights(view.bufnr, rendering.highlights)

  if content and visualViewPathsByFile[view.file.absolutePath] then
    writeVisualView(view.plugin, view.file, content)
  end
end

---@param file TFile
function M.refresh(file)
  local view = findView(file)
  if view then
    render(view)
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
  render(view)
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

local closeView = function(view)
  stopWatching(view)
  viewsByBufnr[view.bufnr] = nil
end

local getItemUnderCursor = function(view)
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
  local view = findView(canvasFile)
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

local showChange = function(canvasFile, shapeId)
  M.refresh(canvasFile)
  moveCursorToShape(canvasFile, shapeId)
end

local reportResult = function(result)
  if result.outcome == "diverged" then
    notice(
      "The canvas changed on disk while saving; nothing was written.",
      ERROR_NOTICE_MS,
      vim.log.levels.WARN
    )
    return
  end
  if result.error then
    notice(errors.message(result.error))
  end
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, nodeFile: TFile }
---@return WriteResult?
function M.addNodeToCanvas(params)
  local result = externalContentHandlers.dropFile({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    file = params.nodeFile,
  })
  if not result then
    return nil
  end
  reportResult(result)
  showChange(params.canvasFile, result.shapeId or result.existingShapeId)
  return result
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, url: string }
---@return WriteResult?
function M.addUrlToCanvas(params)
  local result = externalContentHandlers.handleExternalUrlContent(params)
  if not result then
    return nil
  end
  reportResult(result)
  showChange(params.canvasFile, result.shapeId or result.existingShapeId)
  return result
end

local readFrontmatter = function(plugin, file)
  local metadataCache = lazyRequire.optional("utils.metadataCache")
  if metadataCache then
    local cache = metadataCache.getFileCache(plugin, file)
    return cache and cache.frontmatter or {}
  end
  return frontmatterUtils.getFrontmatter(file) or {}
end

local listCanvases = function(plugin)
  return vim.tbl_filter(function(file)
    return values.isTruthy(
      readFrontmatter(plugin, file)[constants.FRONTMATTER_KEY]
    )
  end, workspace.getMarkdownFiles(plugin))
end

local formatFile = function(file)
  return file.basename
end

local getFile = function(file)
  return file
end

local describeFile = function(plugin, canvasFile)
  local content, readError = workspace.read(canvasFile)
  if not content then
    return nil, readError
  end
  return canvasOperations.describeCanvas({
    plugin = plugin,
    file = canvasFile,
    content = content,
  })
end

local needDescription = function(plugin, canvasFile)
  local description, describeError = describeFile(plugin, canvasFile)
  if not description then
    notice(errors.message(describeError), ERROR_NOTICE_MS, vim.log.levels.ERROR)
  end
  return description
end

local listNodes = function(description)
  local nodes = {}
  for _, page in ipairs(description.pages) do
    for _, node in ipairs(page.nodes) do
      node.pageId = page.id
      table.insert(nodes, node)
    end
  end
  return nodes
end

local pickNodeForCanvas = function(plugin, canvasFile)
  local description = needDescription(plugin, canvasFile)
  if not description then
    return
  end
  local isOnCanvas = {}
  for _, node in ipairs(listNodes(description)) do
    if node.file and node.pageId == description.currentPageId then
      isOnCanvas[node.file.path] = true
    end
  end
  local candidates = vim.tbl_filter(function(file)
    return not isOnCanvas[file.path]
      and externalContentHandlers.isDiscourseNodeFile(plugin, file)
  end, workspace.getMarkdownFiles(plugin))
  if #candidates == 0 then
    notice("No discourse nodes left to add to this canvas", INFO_NOTICE_MS)
    return
  end

  picker.select(candidates, {
    prompt = "Add discourse node to canvas",
    formatItem = formatFile,
    getFile = getFile,
  }, function(nodeFile)
    if nodeFile then
      M.addNodeToCanvas({
        plugin = plugin,
        canvasFile = canvasFile,
        nodeFile = nodeFile,
      })
    end
  end)
end

local pickCanvasForNode = function(plugin, nodeFile)
  local canvases = listCanvases(plugin)
  if #canvases == 0 then
    notice("No Discourse Graph canvas in this workspace", INFO_NOTICE_MS)
    return
  end
  picker.select(canvases, {
    prompt = string.format("Add %s to canvas", nodeFile.basename),
    formatItem = formatFile,
    getFile = getFile,
  }, function(canvasFile)
    if canvasFile then
      M.addNodeToCanvas({
        plugin = plugin,
        canvasFile = canvasFile,
        nodeFile = nodeFile,
      })
    end
  end)
end

local getLinkedFileUnderCursor = function(plugin, editor, file)
  if not editor or not file then
    return nil
  end
  local cursor = vim.api.nvim_win_get_cursor(editor.winid)
  local line = vim.api.nvim_buf_get_lines(
    editor.bufnr,
    cursor[1] - 1,
    cursor[1],
    false
  )[1] or ""
  local column = cursor[2] + 1
  local searchFrom = 1
  while true do
    local first, last, target = line:find("%[%[(.-)%]%]", searchFrom)
    if not first then
      return nil
    end
    if column >= first and column <= last then
      local linkPath = vim.trim((target:gsub("[|#].*$", "")))
      return assetStore.makeLinkResolver(plugin, file)(linkPath)
    end
    searchFrom = last + 1
  end
end

local getCanvasFile = function(params)
  local view = params.editor and viewsByBufnr[params.editor.bufnr]
  local file = view and view.file or params.file
  if file and M.isCanvasFile(file) then
    return file
  end
  return nil
end

---@param params TldrawViewParams
function M.addDiscourseNode(params)
  local plugin = params.plugin
  local canvasFile = getCanvasFile(params)
  if canvasFile then
    pickNodeForCanvas(plugin, canvasFile)
    return
  end

  local nodeFile = getLinkedFileUnderCursor(plugin, params.editor, params.file)
  nodeFile = nodeFile or params.file
  if not nodeFile then
    notice("No file is open", INFO_NOTICE_MS)
    return
  end
  pickCanvasForNode(plugin, nodeFile)
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, source: CanvasItem, target: CanvasItem, relationTypeId: string }
function M.addRelationToCanvas(params)
  local plugin, canvasFile = params.plugin, params.canvasFile
  local source, target = params.source, params.target
  local relationType =
    typeUtils.getRelationTypeById(plugin, params.relationTypeId)
  if not relationType then
    return
  end

  local direction = relationTypeUtils.getRelationDirection({
    discourseRelations = plugin.settings.discourseRelations,
    relationTypeId = relationType.id,
    sourceNodeTypeId = source.nodeTypeId,
    targetNodeTypeId = target.nodeTypeId,
  })
  local isReverseOnly = direction.reverse and not direction.direct

  lazyRequire
    .need("components.canvas.utils.relationJsonUtils", RELATION_FEATURE)
    .persistRelationBetweenNodeShapes({
      plugin = plugin,
      canvasFile = canvasFile,
      startNode = (isReverseOnly and target or source).shape,
      endNode = (isReverseOnly and source or target).shape,
      relationTypeId = relationType.id,
    }, function(persisted)
      local result = canvasOperations.addDiscourseRelationShape({
        plugin = plugin,
        canvasFile = canvasFile,
        sourceShapeId = source.id,
        targetShapeId = target.id,
        relationTypeId = relationType.id,
        relationInstanceId = persisted and persisted.relationInstanceId,
      })
      reportResult(result)
      showChange(canvasFile, result.shapeId)
      if not persisted or persisted.alreadyExisted then
        return
      end
      showToast({
        severity = "success",
        title = "Relation Created",
        description = string.format(
          "Added %s relation between %s and %s",
          relationType.label,
          persisted.sourceFile.basename,
          persisted.targetFile.basename
        ),
      })
    end)
end

local formatNode = function(node)
  return node.title
end

local pickRelationType = function(plugin, pair, onChoice)
  if pair.source.id == pair.target.id then
    showToast({
      severity = "warning",
      title = "Relation",
      description = "Target must be a different discourse node",
    })
    return
  end
  local sourceNodeTypeId = pair.source.nodeTypeId or ""
  local targetNodeTypeId = pair.target.nodeTypeId or ""
  if sourceNodeTypeId == "" or targetNodeTypeId == "" then
    showToast({
      severity = "warning",
      title = "Relation",
      description = "Both nodes need a node type to create a relation",
    })
    return
  end
  lazyRequire
    .need("components.canvas.overlays.RelationTypeDropdown", RELATION_FEATURE)
    .open({
      plugin = plugin,
      sourceNodeTypeId = sourceNodeTypeId,
      targetNodeTypeId = targetNodeTypeId,
      onSelect = onChoice,
    })
end

local pickTarget = function(nodes, source, onChoice)
  local targets = vim.tbl_filter(function(node)
    return node.id ~= source.id and node.pageId == source.pageId
  end, nodes)
  picker.select(targets, {
    prompt = string.format("Relation from %s to", source.title),
    formatItem = formatNode,
  }, function(target)
    if target then
      onChoice(target)
    end
  end)
end

local pickSource = function(nodes, preselected, onChoice)
  if preselected and preselected.kind == "node" then
    onChoice(preselected)
    return
  end
  picker.select(nodes, {
    prompt = "Relation from",
    formatItem = formatNode,
  }, function(source)
    if source then
      onChoice(source)
    end
  end)
end

---@param params TldrawViewParams
function M.addDiscourseRelation(params)
  local plugin = params.plugin
  local canvasFile = getCanvasFile(params)
  if not canvasFile then
    notice(tldraw.NOT_A_CANVAS_MESSAGE, INFO_NOTICE_MS)
    return
  end
  local description = needDescription(plugin, canvasFile)
  if not description then
    return
  end
  local nodes = listNodes(description)
  if #nodes < 2 then
    notice(
      "Add at least two discourse nodes to the canvas first",
      INFO_NOTICE_MS
    )
    return
  end

  local view = findView(canvasFile)
  local underCursor = view and getItemUnderCursor(view)
  local preselected = underCursor and description.itemsById[underCursor.id]
  pickSource(nodes, preselected, function(source)
    pickTarget(nodes, source, function(target)
      local pair = { source = source, target = target }
      pickRelationType(plugin, pair, function(relationTypeId)
        M.addRelationToCanvas({
          plugin = plugin,
          canvasFile = canvasFile,
          source = source,
          target = target,
          relationTypeId = relationTypeId,
        })
      end)
    end)
  end)
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, shapeId: string }
---@return WriteResult
function M.removeShapeFromCanvas(params)
  local result = canvasOperations.removeShape({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    shapeId = params.shapeId,
  })
  reportResult(result)
  M.refresh(params.canvasFile)
  return result
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile }
---@return string?
---@return DgError?
function M.writeVisualView(params)
  local content, readError = workspace.read(params.file)
  if not content then
    return nil, readError
  end
  return writeVisualView(params.plugin, params.file, content)
end

---@param params TldrawViewParams
function M.openVisualView(params)
  local canvasFile = getCanvasFile(params)
  if not canvasFile then
    notice(tldraw.NOT_A_CANVAS_MESSAGE, INFO_NOTICE_MS)
    return
  end
  local path, writeError =
    M.writeVisualView({ plugin = params.plugin, file = canvasFile })
  if not path then
    notice(errors.message(writeError), ERROR_NOTICE_MS, vim.log.levels.ERROR)
    return
  end
  local _, openError = vim.ui.open(path)
  if openError then
    notice(openError, ERROR_NOTICE_MS, vim.log.levels.ERROR)
  end
end

local openNode = function(item)
  if item.file then
    vim.cmd.vsplit(vim.fn.fnameescape(item.file.absolutePath))
    return
  end
  local hasBlockRef = assetStore.extractBlockRefId(item.shape.props.src) ~= nil
  showToast({
    severity = "error",
    title = OPEN_NODE_FAILED_TITLE,
    description = hasBlockRef and "Linked file not found"
      or "No valid block reference found",
  })
end

local openItem = function(view)
  local item = getItemUnderCursor(view)
  if not item then
    return
  end
  if item.kind == "node" then
    openNode(item)
    return
  end
  local url =
    lazyRequire.need("components.canvas.TextLinkDialog").readLinkUrl(item.shape)
  if url ~= "" then
    vim.ui.open(url)
  end
end

local removeItem = function(view)
  local item = getItemUnderCursor(view)
  if not item then
    return
  end
  M.removeShapeFromCanvas({
    plugin = view.plugin,
    canvasFile = view.file,
    shapeId = item.id,
  })
end

local makeOnChange = function(view)
  return function(shapeId)
    showChange(view.file, shapeId)
  end
end

local createNode = function(view)
  lazyRequire
    .need("components.canvas.utils.nodeCreationFlow")
    .openCreateDiscourseNodeAt({
      plugin = view.plugin,
      canvasFile = view.file,
      onChange = makeOnChange(view),
    })
end

local readModel = function(view)
  local content = workspace.read(view.file)
  local fileState = content and tldraw.parseCanvasFileState(content)
  return fileState and canvasRecords.makeModel(fileState.data) or nil
end

local withStoredItem = function(run)
  return function(view)
    local item = getItemUnderCursor(view)
    local model = item and readModel(view)
    local shape = model and model.recordsById[item.id]
    if shape then
      run(view, shape, model, item)
    end
  end
end

local convertArrow = function(view, shape, model)
  local arrowConversion =
    lazyRequire.need("components.canvas.utils.convertArrowToDiscourseRelation")
  local arrow = { plugin = view.plugin, model = model, arrowId = shape.id }
  local convertTo = function(relationTypeId)
    arrowConversion.convertArrowToDiscourseRelation({
      plugin = view.plugin,
      canvasFile = view.file,
      model = model,
      arrowId = shape.id,
      relationTypeId = relationTypeId,
      onChange = makeOnChange(view),
    })
  end
  local relationTypes = arrowConversion.getValidRelationTypesForArrow(arrow)
  if #relationTypes == 0 then
    convertTo("")
    return
  end
  picker.select(relationTypes, {
    prompt = "Convert to relation",
    formatItem = function(relationType)
      return relationType.label
    end,
  }, function(relationType)
    if relationType then
      convertTo(relationType.id)
    end
  end)
end

local convertItem = withStoredItem(function(view, shape, model)
  if shape.type == ARROW_SHAPE_TYPE then
    convertArrow(view, shape, model)
    return
  end
  lazyRequire
    .need("components.canvas.utils.convertToDiscourseNode")
    .convertToDiscourseNode({
      plugin = view.plugin,
      canvasFile = view.file,
      model = model,
      shape = shape,
      onChange = makeOnChange(view),
    })
end)

local editLink = withStoredItem(function(view, shape)
  lazyRequire.need("components.canvas.TextLinkDialog").open({
    plugin = view.plugin,
    canvasFile = view.file,
    shape = shape,
    onChange = makeOnChange(view),
  })
end)

local openRelations = withStoredItem(function(view, shape, model, item)
  if item.kind ~= "node" then
    return
  end
  lazyRequire.need("components.canvas.overlays.RelationPanel").open({
    plugin = view.plugin,
    canvasFile = view.file,
    model = model,
    nodeShape = shape,
    onChange = makeOnChange(view),
  })
end)

local renameNode = function(view)
  local item = getItemUnderCursor(view)
  if not item or not item.file then
    return
  end
  lazyRequire.need("components.canvas.utils.renameNode").openRenameNode({
    plugin = view.plugin,
    canvasFile = view.file,
    shapeId = item.id,
    file = item.file,
    onChange = makeOnChange(view),
  })
end

local addLink = function(view)
  picker.input({ prompt = "Add link to canvas: " }, function(url)
    if not url or url == "" then
      return
    end
    M.addUrlToCanvas({
      plugin = view.plugin,
      canvasFile = view.file,
      url = vim.trim(url),
    })
  end)
end

local toggleMode = function(view)
  view.mode = view.mode == BOARD_MODE and OUTLINE_MODE or BOARD_MODE
  render(view)
end

local zoom = function(factor)
  return function(view)
    local current = view.unitsPerColumn or canvasBoard.DEFAULT_UNITS_PER_COLUMN
    view.unitsPerColumn = math.max(MIN_UNITS_PER_COLUMN, current * factor)
    view.isFit = false
    view.mode = BOARD_MODE
    render(view)
  end
end

local toggleFit = function(view)
  view.isFit = not view.isFit
  view.unitsPerColumn = nil
  view.mode = BOARD_MODE
  render(view)
end

local toViewParams = function(view)
  return {
    plugin = view.plugin,
    editor = { bufnr = view.bufnr, winid = vim.fn.bufwinid(view.bufnr) },
    file = view.file,
  }
end

local KEYMAPS = {
  { lhs = "<CR>", desc = "Open node or link", run = openItem },
  { lhs = "i", desc = "Create discourse node", run = createNode },
  { lhs = "o", desc = "Relations of this node", run = openRelations },
  { lhs = "c", desc = "Convert to node or relation", run = convertItem },
  { lhs = "m", desc = "Rename node", run = renameNode },
  { lhs = "l", desc = "Edit link", run = editLink },
  { lhs = "p", desc = "Add link to canvas", run = addLink },
  { lhs = "d", desc = "Remove shape from canvas", run = removeItem },
  { lhs = "s", desc = "Switch between outline and board", run = toggleMode },
  { lhs = "+", desc = "Zoom in", run = zoom(1 / ZOOM_FACTOR) },
  { lhs = "-", desc = "Zoom out", run = zoom(ZOOM_FACTOR) },
  { lhs = "=", desc = "Fit board to window", run = toggleFit },
  { lhs = "R", desc = "Refresh canvas view", run = render },
  {
    lhs = "a",
    desc = "Add discourse node to canvas",
    run = function(view)
      M.addDiscourseNode(toViewParams(view))
    end,
  },
  {
    lhs = "r",
    desc = RELATION_FEATURE,
    run = function(view)
      M.addDiscourseRelation(toViewParams(view))
    end,
  },
  {
    lhs = "v",
    desc = "Open canvas visual view",
    run = function(view)
      M.openVisualView(toViewParams(view))
    end,
  },
  {
    lhs = "e",
    desc = "Switch to discourse markdown edit",
    run = function(view)
      M.setViewState({
        plugin = view.plugin,
        file = view.file,
        type = constants.VIEW_TYPE_MARKDOWN,
      })
    end,
  },
}

local setKeymaps = function(view)
  for _, keymap in ipairs(KEYMAPS) do
    vim.keymap.set(
      "n",
      keymap.lhs,
      errors.guard(keymap.desc, function()
        keymap.run(view)
      end),
      { buffer = view.bufnr, desc = keymap.desc, nowait = true }
    )
  end
end

local makePreviewBuffer = function(plugin, file)
  local bufnr = vim.api.nvim_create_buf(false, true)
  workspace.setViewSource(
    bufnr,
    { workspacePath = plugin.workspacePath, filePath = file.absolutePath }
  )
  vim.api.nvim_buf_set_name(bufnr, PREVIEW_NAME_PREFIX .. file.absolutePath)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].filetype = PREVIEW_FILETYPE
  return bufnr
end

local openPreview = function(plugin, file)
  local view = findView(file)
  if not view then
    view = {
      plugin = plugin,
      file = file,
      bufnr = makePreviewBuffer(plugin, file),
      mode = OUTLINE_MODE,
      isFit = false,
    }
    viewsByBufnr[view.bufnr] = view
    setKeymaps(view)
    startWatching(view)
    vim.api.nvim_create_autocmd("BufWipeout", {
      buffer = view.bufnr,
      once = true,
      callback = errors.guard("Close canvas view", function()
        closeView(view)
      end),
    })
  end

  vim.api.nvim_win_set_buf(0, view.bufnr)
  vim.wo[0][0].wrap = false
  render(view)
  return view
end

local VIEW_SETTERS = {
  [constants.VIEW_TYPE_TLDRAW_DG_PREVIEW] = function(params)
    openPreview(params.plugin, params.file)
  end,
  [constants.VIEW_TYPE_MARKDOWN] = function(params)
    if not viewsByBufnr[vim.api.nvim_get_current_buf()] then
      return
    end
    isKeptAsMarkdown[params.file.absolutePath] = true
    vim.cmd.edit(vim.fn.fnameescape(params.file.absolutePath))
  end,
}

---@param params { plugin: DiscourseGraphPlugin, file: TFile, type: string }
function M.setViewState(params)
  local setView = VIEW_SETTERS[params.type]
  if not setView then
    error(errors.new("invalidArgument", "Unknown view type"), 0)
  end
  setView(params)
end

---@param bufnr integer
---@return TldrawViewState?
function M.getView(bufnr)
  return viewsByBufnr[bufnr]
end

local switchToCanvas = function(plugin, bufnr, file)
  local isActive = vim.api.nvim_get_current_buf() == bufnr and not vim.wo.diff
  if not isActive or isKeptAsMarkdown[file.absolutePath] then
    return
  end
  if M.isCanvasFile(file) then
    openPreview(plugin, file)
  end
end

local registerCanvasSwitch = function(plugin, bufnr, file)
  local group = vim.api.nvim_create_augroup(
    string.format("DiscourseGraphsCanvas%d", bufnr),
    { clear = true }
  )
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    buffer = bufnr,
    callback = vim.schedule_wrap(errors.guard("View as canvas", function()
      switchToCanvas(plugin, bufnr, file)
    end)),
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = group,
    buffer = bufnr,
    callback = function()
      isKeptAsMarkdown[file.absolutePath] = nil
    end,
  })
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.attach(plugin, bufnr)
  local file = workspace.getActiveFile(plugin, bufnr)
  if not file or not M.isCanvasFile(file) then
    return
  end
  registerCanvasSwitch(plugin, bufnr, file)
  vim.api.nvim_buf_create_user_command(
    bufnr,
    VIEW_AS_CANVAS_COMMAND,
    errors.guard("View as canvas", function()
      M.setViewState({
        plugin = plugin,
        file = file,
        type = constants.VIEW_TYPE_TLDRAW_DG_PREVIEW,
      })
    end),
    { desc = "View as canvas" }
  )
  vim.api.nvim_set_hl(
    0,
    canvasOutline.HINT_GROUP,
    { link = DEFAULT_HIGHLIGHTS[canvasOutline.HINT_GROUP], default = true }
  )
  vim.api.nvim_buf_set_extmark(bufnr, HINT_NAMESPACE, 0, 0, {
    id = 1,
    virt_text = { { VIEW_AS_CANVAS_HINT, canvasOutline.HINT_GROUP } },
    virt_text_pos = "right_align",
  })
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  for _, view in pairs(viewsByBufnr) do
    if view.plugin.workspacePath == plugin.workspacePath then
      closeView(view)
    end
  end
end

return M
