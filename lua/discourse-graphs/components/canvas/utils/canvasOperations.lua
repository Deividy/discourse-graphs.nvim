local assetStore =
  require("discourse-graphs.components.canvas.stores.assetStore")
local bookmarkShape =
  require("discourse-graphs.components.canvas.shapes.bookmarkShape")
local calcDiscourseNodeSize =
  require("discourse-graphs.utils.calcDiscourseNodeSize").calcDiscourseNodeSize
local canvasRecords =
  require("discourse-graphs.components.canvas.utils.canvasRecords")
local deleteShape =
  require("discourse-graphs.components.canvas.utils.deleteShape").deleteShape
local discourseNodeShapeUtils =
  require("discourse-graphs.components.canvas.shapes.discourseNodeShapeUtils")
local errors = require("discourse-graphs.utils.errors")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local nodeShapeUtils =
  require("discourse-graphs.components.canvas.shapes.DiscourseNodeShape")
local relationBinding =
  require("discourse-graphs.components.canvas.shapes.DiscourseRelationBinding")
local relationShapeUtils =
  require("discourse-graphs.components.canvas.shapes.DiscourseRelationShape")
local relationTypeUtils =
  require("discourse-graphs.components.canvas.utils.relationTypeUtils")
local tldraw = require("discourse-graphs.components.canvas.utils.tldraw")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local NO_SOURCE_TITLE = "(no source)"
local DEFAULT_TLDRAW_COLOR = "black"
local DEFAULT_SIZE_STYLE = "m"
local DEFAULT_FONT_STYLE = "draw"
local DROPPED_FONT_STYLE = "sans"
local RELATED_NODE_GAP_PX = 80
local SOURCE_ANCHOR = { x = 1, y = 0.5 }
local TARGET_ANCHOR = { x = 0, y = 0.5 }

M.NODE_NOT_ON_CANVAS_MESSAGE = "The node is no longer on the canvas"
M.SHAPE_NOT_ON_CANVAS_MESSAGE = "The shape is no longer on the canvas"
M.LOCKED_SHAPE_MESSAGE = "The shape is locked"

---@class CanvasItem
---@field kind "node"|"relation"|"other"
---@field id string
---@field shape table
---@field type string
---@field title string
---@field bounds? Bounds
---@field file? TFile
---@field nodeTypeId? string
---@field nodeType? DiscourseNode
---@field relationType? DiscourseRelationType
---@field terminals? table<string, ArrowTerminal>
---@field sourceId? string
---@field targetId? string

---@class CanvasPage
---@field id string
---@field name string
---@field nodes CanvasItem[]
---@field relations CanvasItem[]
---@field others CanvasItem[]

---@class CanvasDescription
---@field uuid? string
---@field currentPageId string
---@field pages CanvasPage[]
---@field itemsById table<string, CanvasItem>

---@class CanvasOperationParams
---@field plugin DiscourseGraphPlugin
---@field canvasFile TFile

---@class DescribeCanvasParams
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field content string

local makeNodeItem = function(context, shape)
  local props = shape.props
  local blockRefId = assetStore.extractBlockRefId(props.src)
  local linkPath = blockRefId and context.linkPathsByBlockRefId[blockRefId]
  local file = linkPath and context.resolveLink(linkPath) or nil
  local title = type(props.title) == "string" and props.title or ""
  if not blockRefId then
    title = NO_SOURCE_TITLE
  end
  local nodeTypeId = relationTypeUtils.getDiscourseNodeTypeId(shape)
  return {
    kind = "node",
    title = file and file.basename or title,
    file = file,
    nodeTypeId = nodeTypeId,
    nodeType = nodeTypeId
      and typeUtils.getNodeTypeById(context.plugin, nodeTypeId),
  }
end

local makeRelationItem = function(context, shape)
  local terminals = canvasRecords.getArrowTerminals(context.model, shape)
  local relationTypeId = shape.props.relationTypeId
  return {
    kind = "relation",
    title = canvasRecords.getShapeText(shape),
    terminals = terminals,
    sourceId = terminals.start.shapeId,
    targetId = terminals["end"].shapeId,
    relationType = type(relationTypeId) == "string"
        and typeUtils.getRelationTypeById(context.plugin, relationTypeId)
      or nil,
  }
end

local makeOtherItem = function(context, shape)
  local item = { kind = "other", title = canvasRecords.getShapeText(shape) }
  if canvasRecords.ARROW_SHAPE_TYPES[shape.type] then
    item.terminals = canvasRecords.getArrowTerminals(context.model, shape)
    item.sourceId = item.terminals.start.shapeId
    item.targetId = item.terminals["end"].shapeId
  end
  return item
end

local ITEM_MAKERS = {
  [nodeShapeUtils.DISCOURSE_NODE_SHAPE_TYPE] = makeNodeItem,
  [relationShapeUtils.DISCOURSE_RELATION_SHAPE_TYPE] = makeRelationItem,
}

local LIST_BY_KIND =
  { node = "nodes", relation = "relations", other = "others" }

local makeItem = function(context, shape)
  if type(shape.props) ~= "table" then
    shape = vim.tbl_extend("force", {}, shape, { props = {} })
  end
  local item = (ITEM_MAKERS[shape.type] or makeOtherItem)(context, shape)
  item.id = shape.id
  item.shape = shape
  item.type = tostring(shape.type)
  item.bounds = canvasRecords.getPageBounds(context.model, shape)
  return item
end

local listPages = function(model)
  if #model.pages > 0 then
    return model.pages
  end
  return { { id = canvasRecords.DEFAULT_PAGE_ID, name = "Page 1" } }
end

---@param params DescribeCanvasParams
---@return CanvasDescription?
---@return DgError?
function M.describeCanvas(params)
  local fileState = tldraw.parseCanvasFileState(params.content)
  if not fileState then
    return nil, errors.new("unreadable", tldraw.INVALID_CANVAS_DATA_MESSAGE)
  end

  local context = {
    plugin = params.plugin,
    model = canvasRecords.makeModel(fileState.data),
    linkPathsByBlockRefId = assetStore.getBlockLinkPaths(params.content),
    resolveLink = assetStore.makeLinkResolver(params.plugin, params.file),
  }
  local meta = fileState.data.meta
  local description = {
    uuid = type(meta) == "table" and meta.uuid or nil,
    currentPageId = canvasRecords.getCurrentPageId(context.model),
    pages = {},
    itemsById = {},
  }
  for _, page in ipairs(listPages(context.model)) do
    local canvasPage = {
      id = page.id,
      name = type(page.name) == "string" and page.name or "",
      nodes = {},
      relations = {},
      others = {},
    }
    local shapes = canvasRecords.getDescendants(context.model, page.id)
    for _, shape in ipairs(shapes) do
      local item = makeItem(context, shape)
      description.itemsById[item.id] = item
      table.insert(canvasPage[LIST_BY_KIND[item.kind]], item)
    end
    table.insert(description.pages, canvasPage)
  end
  return description, nil
end

local findNodeShapeForBlockRef = function(model, pageId, blockRefId)
  for _, shape in ipairs(canvasRecords.getDescendants(model, pageId)) do
    local src = type(shape.props) == "table" and shape.props.src or nil
    local isMatch = relationTypeUtils.isDiscourseNodeShape(shape)
      and assetStore.extractBlockRefId(src) == blockRefId
    if isMatch then
      return shape
    end
  end
  return nil
end

local update = function(params, updateData)
  return tldraw.updateCanvasFile({
    file = params.canvasFile,
    update = updateData,
  })
end

local makeNodeProps = function(params)
  local plugin, nodeFile, nodeTypeId =
    params.plugin, params.nodeFile, params.nodeTypeId
  local nodeType = typeUtils.getNodeTypeById(plugin, nodeTypeId)
  local imageSrc = nodeType
      and nodeType.keyImage
      and discourseNodeShapeUtils.getFirstImageSrcForFile(plugin, nodeFile)
    or nil
  local size = calcDiscourseNodeSize({
    title = nodeFile.basename,
    nodeTypeId = nodeTypeId,
    imageSrc = imageSrc,
    plugin = plugin,
    size = DEFAULT_SIZE_STYLE,
    fontFamily = params.fontFamily,
  })
  return {
    w = size.w,
    h = size.h,
    src = params.src,
    title = nodeFile.basename,
    nodeTypeId = nodeTypeId,
    imageSrc = imageSrc,
    size = DEFAULT_SIZE_STYLE,
    fontFamily = params.fontFamily,
  }
end

local addNodeRecord = function(data, params)
  local model = canvasRecords.makeModel(data)
  local parentId = params.parentId or canvasRecords.getCurrentPageId(model)
  local props = makeNodeProps(params)
  local position = params.position
    or canvasRecords.findPlacement(model, parentId, props)
  local record = nodeShapeUtils.buildDiscourseNodeShapeRecord({
    id = canvasRecords.createShapeId(),
    x = position.x,
    y = position.y,
    rotation = params.rotation,
    index = canvasRecords.getHighestIndexForParent(model, parentId),
    parentId = parentId,
    props = props,
    keys = params.keys,
  })
  canvasRecords.addRecord(data, record)
  return record
end

local ensureNodeShape = function(data, content, params)
  local plugin, nodeFile = params.plugin, params.nodeFile
  local pageId = params.pageId or canvasRecords.ensurePage(data)
  local blockRefId, markdown = assetStore.ensureBlockRefForFile({
    plugin = plugin,
    canvasFile = params.canvasFile,
    targetFile = nodeFile,
    content = content,
  })
  local model = canvasRecords.makeModel(data)
  local existing = findNodeShapeForBlockRef(model, pageId, blockRefId)
  if existing then
    return existing, content, true
  end
  local frontmatter =
    discourseNodeShapeUtils.getFrontmatterForFile(plugin, nodeFile)
  local record = addNodeRecord(data, {
    plugin = plugin,
    nodeFile = nodeFile,
    nodeTypeId = discourseNodeShapeUtils.getNodeTypeIdFromFrontmatter(
      frontmatter
    ) or "",
    src = assetStore.toAssetSrc(blockRefId),
    fontFamily = DROPPED_FONT_STYLE,
    parentId = pageId,
    position = params.position,
  })
  return record, markdown, false
end

---@param params CanvasOperationParams|{ nodeFile: TFile, position?: VecLike }
---@return WriteResult
function M.addDiscourseNodeShape(params)
  local shape, wasOnCanvas
  local result = update(params, function(data, content)
    local markdown
    shape, markdown, wasOnCanvas = ensureNodeShape(data, content, params)
    return not wasOnCanvas and markdown, nil
  end)
  result.shapeId = shape and not wasOnCanvas and shape.id or nil
  result.existingShapeId = shape and wasOnCanvas and shape.id or nil
  return result
end

local needShape = function(model, shapeId)
  local shape = model.recordsById[shapeId]
  if not shape or shape.typeName ~= "shape" then
    return nil, errors.new("invalidArgument", M.SHAPE_NOT_ON_CANVAS_MESSAGE)
  end
  if canvasRecords.isLocked(model, shape) then
    return nil, errors.new("invalidArgument", M.LOCKED_SHAPE_MESSAGE)
  end
  return shape, nil
end

---@param params CanvasOperationParams|{ nodeFile: TFile, nodeType: DiscourseNode, replacedShapeId?: string }
---@return WriteResult
function M.createDiscourseNodeShape(params)
  local shapeId
  local result = update(params, function(data, content)
    canvasRecords.ensurePage(data)
    local replaced = {}
    if params.replacedShapeId then
      local shape, shapeError =
        needShape(canvasRecords.makeModel(data), params.replacedShapeId)
      if not shape then
        return nil, shapeError
      end
      replaced = shape
    end

    local src, markdown = assetStore.addWikilinkBlockrefForFile({
      plugin = params.plugin,
      canvasFile = params.canvasFile,
      linkedFile = params.nodeFile,
      content = content,
    })
    local record = addNodeRecord(data, {
      plugin = params.plugin,
      nodeFile = params.nodeFile,
      nodeTypeId = params.nodeType.id,
      src = src,
      fontFamily = DEFAULT_FONT_STYLE,
      parentId = replaced.parentId,
      rotation = replaced.rotation,
      position = replaced.id and { x = replaced.x, y = replaced.y },
      keys = replaced.id and nodeShapeUtils.CONVERTED_NODE_RECORD_KEYS
        or nodeShapeUtils.CREATED_RECORD_KEYS,
    })
    shapeId = record.id
    if replaced.id then
      deleteShape(data, replaced.id)
    end
    return markdown, nil
  end)
  result.shapeId = shapeId
  return result
end

local toTldrawColor = function(color)
  local tldrawColors = lazyRequire.optional("utils.tldrawColors")
  if not tldrawColors then
    return DEFAULT_TLDRAW_COLOR
  end
  return tldrawColors.toTldrawColor(color)
end

local addRelationRecords = function(data, params)
  local source, target = params.source, params.target
  local relationType = params.relationType
  local model = canvasRecords.makeModel(data)
  local pageId = canvasRecords.getPageId(model, source)
    or canvasRecords.getCurrentPageId(model)
  local record = relationShapeUtils.buildDiscourseRelationShapeRecord({
    id = canvasRecords.createShapeId(),
    x = source.x + params.sourceSize.w,
    y = source.y + params.sourceSize.h / 2,
    index = canvasRecords.getHighestIndexForParent(model, pageId),
    parentId = pageId,
    meta = { relationInstanceId = params.relationInstanceId },
    props = {
      color = toTldrawColor(relationType.color),
      text = params.text,
      relationTypeId = relationType.id,
    },
  })
  canvasRecords.addRecord(data, record)
  relationBinding.createBinding(data, {
    id = canvasRecords.createBindingId(),
    fromId = record.id,
    toId = source.id,
    terminal = "start",
    normalizedAnchor = SOURCE_ANCHOR,
  })
  relationBinding.createBinding(data, {
    id = canvasRecords.createBindingId(),
    fromId = record.id,
    toId = target.id,
    terminal = "end",
    normalizedAnchor = TARGET_ANCHOR,
  })
  return record.id
end

local needNodeShape = function(model, shapeId)
  local shape = model.recordsById[shapeId]
  if not relationTypeUtils.isDiscourseNodeShape(shape) then
    return nil
  end
  return shape
end

local makeInvalidResult = function(message)
  return {
    outcome = "unreadable",
    error = errors.new("invalidArgument", message),
  }
end

---@param params CanvasOperationParams|{ sourceShapeId: string, targetShapeId: string, relationTypeId: string, relationInstanceId?: string }
---@return WriteResult
function M.addDiscourseRelationShape(params)
  local plugin = params.plugin
  local relationType =
    typeUtils.getRelationTypeById(plugin, params.relationTypeId)
  if not relationType then
    return makeInvalidResult("Unknown relation type")
  end

  local shapeId
  local result = update(params, function(data)
    local model = canvasRecords.makeModel(data)
    local source = needNodeShape(model, params.sourceShapeId)
    local target = needNodeShape(model, params.targetShapeId)
    if not source or not target then
      return nil, errors.new("invalidArgument", M.NODE_NOT_ON_CANVAS_MESSAGE)
    end
    shapeId = addRelationRecords(data, {
      source = source,
      target = target,
      sourceSize = source.props,
      relationType = relationType,
      relationInstanceId = params.relationInstanceId,
      text = relationTypeUtils.getRelationLabelForDirection({
        discourseRelations = plugin.settings.discourseRelations,
        relationType = relationType,
        sourceNodeTypeId = relationTypeUtils.getDiscourseNodeTypeId(source)
          or "",
        targetNodeTypeId = relationTypeUtils.getDiscourseNodeTypeId(target)
          or "",
      }),
    })
    return nil, nil
  end)
  result.shapeId = shapeId
  return result
end

---@param params CanvasOperationParams|{ nodeShapeId: string, targetFile: TFile, relationTypeId: string, isSource: boolean, relationInstanceId?: string }
---@return WriteResult
function M.addRelatedNodeShape(params)
  local relationType =
    typeUtils.getRelationTypeById(params.plugin, params.relationTypeId)
  if not relationType then
    return makeInvalidResult("Unknown relation type")
  end

  local shapeId
  local result = update(params, function(data, content)
    local model = canvasRecords.makeModel(data)
    local node = needNodeShape(model, params.nodeShapeId)
    if not node then
      return nil, errors.new("invalidArgument", M.NODE_NOT_ON_CANVAS_MESSAGE)
    end
    local other, markdown, wasOnCanvas = ensureNodeShape(data, content, {
      plugin = params.plugin,
      canvasFile = params.canvasFile,
      nodeFile = params.targetFile,
      pageId = canvasRecords.getPageId(model, node),
      position = {
        x = node.x + node.props.w + RELATED_NODE_GAP_PX,
        y = node.y,
      },
    })
    local otherSize = wasOnCanvas and other.props
      or nodeShapeUtils.DEFAULT_DISCOURSE_NODE_PROPS
    shapeId = addRelationRecords(data, {
      source = params.isSource and node or other,
      target = params.isSource and other or node,
      sourceSize = params.isSource and node.props or otherSize,
      relationType = relationType,
      relationInstanceId = params.relationInstanceId,
      text = relationType.label,
    })
    return markdown, nil
  end)
  result.shapeId = shapeId
  return result
end

---@param params CanvasOperationParams|{ url: string }
---@return WriteResult
function M.addBookmarkShape(params)
  local shapeId
  local result = update(params, function(data)
    local pageId = canvasRecords.ensurePage(data)
    local model = canvasRecords.makeModel(data)
    if not model.recordsById[bookmarkShape.getAssetId(params.url)] then
      local asset = bookmarkShape.buildBookmarkAssetRecord(params.url)
      canvasRecords.addRecord(data, asset)
    end
    local position = canvasRecords.findPlacement(
      model,
      pageId,
      { w = bookmarkShape.BOOKMARK_WIDTH, h = bookmarkShape.BOOKMARK_HEIGHT }
    )
    shapeId = canvasRecords.createShapeId()
    canvasRecords.addRecord(
      data,
      bookmarkShape.buildBookmarkShapeRecord({
        id = shapeId,
        x = position.x,
        y = position.y,
        index = canvasRecords.getHighestIndexForParent(model, pageId),
        parentId = pageId,
        url = params.url,
      })
    )
    return nil, nil
  end)
  result.shapeId = shapeId
  return result
end

local copyBinding = function(data, binding, shapeId)
  canvasRecords.addRecord(
    data,
    relationShapeUtils.buildRelationBindingRecord({
      id = canvasRecords.createBindingId(),
      fromId = shapeId,
      toId = binding.toId,
      terminal = binding.props.terminal,
      normalizedAnchor = binding.props.normalizedAnchor,
      isPrecise = binding.props.isPrecise,
      isExact = binding.props.isExact,
      snap = binding.props.snap,
    })
  )
end

---@param params CanvasOperationParams|{ arrowId: string, relationTypeId: string, relationInstanceId: string, text: string }
---@return WriteResult
function M.replaceArrowWithRelation(params)
  local relationType =
    typeUtils.getRelationTypeById(params.plugin, params.relationTypeId)
  if not relationType then
    return makeInvalidResult("Unknown relation type")
  end

  local shapeId
  local result = update(params, function(data)
    local model = canvasRecords.makeModel(data)
    local arrow, arrowError = needShape(model, params.arrowId)
    if not arrow then
      return nil, arrowError
    end
    local color = toTldrawColor(relationType.color)
    local meta = json.copy(arrow.meta)
    meta.relationInstanceId = params.relationInstanceId
    shapeId = canvasRecords.createShapeId()
    canvasRecords.addRecord(
      data,
      relationShapeUtils.buildDiscourseRelationShapeRecord({
        id = shapeId,
        x = arrow.x,
        y = arrow.y,
        rotation = arrow.rotation,
        opacity = arrow.opacity,
        index = arrow.index,
        parentId = arrow.parentId,
        keys = nodeShapeUtils.CONVERTED_RELATION_RECORD_KEYS,
        meta = meta,
        props = vim.tbl_extend("force", arrow.props, {
          relationTypeId = relationType.id,
          color = color,
          labelColor = color,
          text = params.text,
        }),
      })
    )
    for _, terminal in ipairs({ "start", "end" }) do
      local binding = canvasRecords.findBinding(model, arrow, terminal)
      if binding then
        copyBinding(data, binding, shapeId)
      end
    end
    deleteShape(data, arrow.id)
    relationBinding.reparentArrow(data, shapeId)
    return nil, nil
  end)
  result.shapeId = shapeId
  return result
end

---@param params CanvasOperationParams|{ shapeId: string, change: fun(shape: table): boolean? }
---@return WriteResult
function M.updateShape(params)
  return update(params, function(data)
    local shape, shapeError =
      needShape(canvasRecords.makeModel(data), params.shapeId)
    if not shape then
      return nil, shapeError
    end
    return params.change(shape), nil
  end)
end

---@param params CanvasOperationParams|{ shapeId: string }
---@return WriteResult
function M.removeShape(params)
  local removedIds
  local result = update(params, function(data)
    local shape, shapeError =
      needShape(canvasRecords.makeModel(data), params.shapeId)
    if not shape then
      return nil, shapeError
    end
    removedIds = deleteShape(data, shape.id)
    return nil, nil
  end)
  result.removedIds = removedIds
  return result
end

return M
