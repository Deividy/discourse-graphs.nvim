local canvasOperations =
  require("discourse-graphs.canvas.document.canvasOperations")
local constants = require("discourse-graphs.constants")
local editorUtils = require("discourse-graphs.host.editor")
local errors = require("discourse-graphs.lib.errors")
local externalContentHandlers =
  require("discourse-graphs.canvas.actions.externalContentHandlers")
local internalLinkParsing = require("discourse-graphs.lib.internalLinkParsing")
local metadataCache = require("discourse-graphs.host.metadataCache")
local notice = require("discourse-graphs.lib.notice").notice
local openCanvases = require("discourse-graphs.canvas.view.openCanvases")
local picker = require("discourse-graphs.ui.picker")
local relationJsonUtils =
  require("discourse-graphs.canvas.shapes.relationJsonUtils")
local RelationTypeDropdown =
  require("discourse-graphs.canvas.overlays.RelationTypeDropdown")
local relationTypeUtils =
  require("discourse-graphs.canvas.actions.relationTypeUtils")
local showToast =
  require("discourse-graphs.canvas.overlays.toastUtils").showToast
local tldraw = require("discourse-graphs.canvas.document.tldraw")
local typeUtils = require("discourse-graphs.schema.typeUtils")
local values = require("discourse-graphs.lib.values")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000

---@class TldrawViewParams
---@field plugin DiscourseGraphPlugin
---@field editor? Editor
---@field file? TFile

---@param result WriteResult
function M.reportResult(result)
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
  M.reportResult(result)
  openCanvases.showChange(
    params.canvasFile,
    result.shapeId or result.existingShapeId
  )
  return result
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, url: string }
---@return WriteResult?
function M.addUrlToCanvas(params)
  local result = externalContentHandlers.handleExternalUrlContent(params)
  if not result then
    return nil
  end
  M.reportResult(result)
  openCanvases.showChange(
    params.canvasFile,
    result.shapeId or result.existingShapeId
  )
  return result
end

local readFrontmatter = function(plugin, file)
  return metadataCache.getFrontmatter(plugin, file) or {}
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

local needDescription = function(plugin, canvasFile)
  local description, describeError =
    openCanvases.describeFile(plugin, canvasFile)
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
  local cursor = editorUtils.getCursor(editor)
  local line = editorUtils.getLine(editor, cursor.line)
  for _, link in ipairs(internalLinkParsing.findInternalLinks(line)) do
    if cursor.ch >= link.index and cursor.ch < link.index + #link.match then
      local linktext = internalLinkParsing.extractLinktext(link.match)
      local path = vim.trim((linktext:gsub("#.*$", "")))
      return metadataCache.getFirstLinkpathDest(plugin, path, file.path)
    end
  end
  return nil
end

---@param params TldrawViewParams
---@return TFile?
function M.getCanvasFile(params)
  local view = params.editor and openCanvases.getView(params.editor.bufnr)
  local file = view and view.file or params.file
  if file and openCanvases.isCanvasFile(file) then
    return file
  end
  return nil
end

---@param params TldrawViewParams
function M.addDiscourseNode(params)
  local plugin = params.plugin
  local canvasFile = M.getCanvasFile(params)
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

  local isReverseOnly = relationTypeUtils.isReverseOnly({
    discourseRelations = plugin.settings.discourseRelations,
    relationType = relationType,
    sourceNodeTypeId = source.nodeTypeId,
    targetNodeTypeId = target.nodeTypeId,
  })

  relationJsonUtils.persistRelationBetweenNodeShapes({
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
    M.reportResult(result)
    openCanvases.showChange(canvasFile, result.shapeId)
    if not persisted then
      return
    end
    if result.outcome ~= "written" then
      relationJsonUtils.undoPersistedRelation(plugin, persisted)
      return
    end
    relationJsonUtils.showRelationCreated(relationType.label, persisted)
  end)
end

local formatNode = function(node)
  return node.title
end

local pickRelationType = function(plugin, pair, onChoice)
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
  RelationTypeDropdown.open({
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
  local canvasFile = M.getCanvasFile(params)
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

  local view = openCanvases.findView(canvasFile)
  local underCursor = view and openCanvases.getItemUnderCursor(view)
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

return M
