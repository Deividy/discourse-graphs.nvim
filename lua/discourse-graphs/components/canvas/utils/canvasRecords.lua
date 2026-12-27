local generateUid = require("discourse-graphs.utils.generateUid")
local indexKey = require("discourse-graphs.components.canvas.utils.indexKey")
local json = require("discourse-graphs.utils.json")

local M = {}

local DOCUMENT_ID = "document:document"
local INSTANCE_ID = "instance:instance"
local DEFAULT_PAGE_NAME = "Page 1"
local DEFAULT_GRID_SIZE = 10
local PAGE_ID_PREFIX = "page:"
local NOTE_SIZE_PX = 200
local TEXT_LINE_HEIGHT_PX = 32
local PLACEMENT_GAP_PX = 80
local MIN_PLACEMENT_COLUMNS = 4
local RELATION_BINDING_TYPE = "discourse-relation"
local PAGE_STATE_TYPE_NAME = "instance_page_state"
local TERMINALS = { "start", "end" }
local MAX_PARENT_DEPTH = 64
local FULL_TURN = 2 * math.pi

M.DEFAULT_PAGE_ID = "page:page"
M.GROUP_SHAPE_TYPE = "group"
M.ARROW_SHAPE_TYPES = { arrow = true, ["discourse-relation"] = true }

---@class Bounds
---@field x number
---@field y number
---@field w number
---@field h number

---@class Transform
---@field x number
---@field y number
---@field rotation number

---@class ArrowTerminal
---@field x number
---@field y number
---@field shapeId? string

---@class CanvasModel
---@field recordsById table<string, table>
---@field pages table[]
---@field childrenByParentId table<string, table[]>
---@field bindingsByFromId table<string, table[]>
---@field bindingsByToId table<string, table[]>

local toNumber = function(value)
  return type(value) == "number" and value or 0
end

local toProps = function(shape)
  return type(shape.props) == "table" and shape.props or {}
end

local isBelowByIndex = function(left, right)
  local leftIndex, rightIndex = tostring(left.index), tostring(right.index)
  if leftIndex == rightIndex then
    return tostring(left.id) < tostring(right.id)
  end
  return indexKey.isBelow(leftIndex, rightIndex)
end

local push = function(lists, key, record)
  if type(key) ~= "string" then
    return
  end
  lists[key] = lists[key] or {}
  table.insert(lists[key], record)
end

local COLLECTORS = {
  page = function(model, record)
    table.insert(model.pages, record)
  end,
  shape = function(model, record)
    push(model.childrenByParentId, record.parentId, record)
  end,
  binding = function(model, record)
    push(model.bindingsByFromId, record.fromId, record)
    push(model.bindingsByToId, record.toId, record)
  end,
}

---@param data TLData
---@return table[]
function M.listRecords(data)
  local records = data.raw.records
  if type(records) ~= "table" then
    return {}
  end
  if not json.isObject(records) then
    return records
  end
  return vim.tbl_map(function(id)
    return records[id]
  end, json.keys(records))
end

---@param data TLData
---@return CanvasModel
function M.makeModel(data)
  local model = {
    recordsById = {},
    pages = {},
    childrenByParentId = {},
    bindingsByFromId = {},
    bindingsByToId = {},
  }
  for _, record in ipairs(M.listRecords(data)) do
    local isRecord = type(record) == "table" and type(record.id) == "string"
    local collect = isRecord and COLLECTORS[record.typeName]
    if isRecord then
      model.recordsById[record.id] = record
    end
    if collect then
      collect(model, record)
    end
  end

  table.sort(model.pages, isBelowByIndex)
  for _, children in pairs(model.childrenByParentId) do
    table.sort(children, isBelowByIndex)
  end
  return model
end

---@param model CanvasModel
---@return string
function M.getCurrentPageId(model)
  local instance = model.recordsById[INSTANCE_ID]
  local currentPageId = instance and instance.currentPageId
  if currentPageId and model.recordsById[currentPageId] then
    return currentPageId
  end
  return model.pages[1] and model.pages[1].id or M.DEFAULT_PAGE_ID
end

local collectDescendants
collectDescendants = function(model, parentId, shapes)
  for _, shape in ipairs(model.childrenByParentId[parentId] or {}) do
    table.insert(shapes, shape)
    collectDescendants(model, shape.id, shapes)
  end
  return shapes
end

---@param model CanvasModel
---@param parentId string
---@return table[]
function M.getDescendants(model, parentId)
  return collectDescendants(model, parentId, {})
end

---@param transform Transform
---@param point VecLike
---@return VecLike
function M.toParentSpace(transform, point)
  local cos, sin = math.cos(transform.rotation), math.sin(transform.rotation)
  return {
    x = transform.x + point.x * cos - point.y * sin,
    y = transform.y + point.x * sin + point.y * cos,
  }
end

---@param transform Transform
---@param point VecLike
---@return VecLike
function M.toLocalSpace(transform, point)
  local cos, sin = math.cos(transform.rotation), math.sin(transform.rotation)
  local x, y = point.x - transform.x, point.y - transform.y
  return { x = x * cos + y * sin, y = y * cos - x * sin }
end

---@param model CanvasModel
---@param shape table
---@return Transform
function M.getPageTransform(model, shape)
  local x, y = toNumber(shape.x), toNumber(shape.y)
  local rotation = toNumber(shape.rotation)
  local parent = model.recordsById[shape.parentId]
  local depth = 0
  while parent and parent.typeName == "shape" and depth < MAX_PARENT_DEPTH do
    local parentRotation = toNumber(parent.rotation)
    local point = M.toParentSpace({
      x = toNumber(parent.x),
      y = toNumber(parent.y),
      rotation = parentRotation,
    }, { x = x, y = y })
    x, y, rotation = point.x, point.y, rotation + parentRotation
    parent = model.recordsById[parent.parentId]
    depth = depth + 1
  end
  return { x = x, y = y, rotation = rotation % FULL_TURN }
end

local getBoxSize = function(shape)
  local props = toProps(shape)
  return {
    x = 0,
    y = 0,
    w = toNumber(props.w),
    h = toNumber(props.h) + toNumber(props.growY),
  }
end

local getNoteSize = function(shape)
  local props = toProps(shape)
  local scale = type(props.scale) == "number" and props.scale or 1
  return {
    x = 0,
    y = 0,
    w = NOTE_SIZE_PX * scale,
    h = (NOTE_SIZE_PX + toNumber(props.growY)) * scale,
  }
end

local getTextSize = function(shape)
  local props = toProps(shape)
  local scale = type(props.scale) == "number" and props.scale or 1
  return {
    x = 0,
    y = 0,
    w = toNumber(props.w) * scale,
    h = TEXT_LINE_HEIGHT_PX * scale,
  }
end

local getPointsBounds = function(points)
  local minX, minY, maxX, maxY
  for _, point in ipairs(points) do
    local x, y = toNumber(point.x), toNumber(point.y)
    minX, maxX = math.min(minX or x, x), math.max(maxX or x, x)
    minY, maxY = math.min(minY or y, y), math.max(maxY or y, y)
  end
  if not minX then
    return { x = 0, y = 0, w = 0, h = 0 }
  end
  return { x = minX, y = minY, w = maxX - minX, h = maxY - minY }
end

---@param shape table
---@return VecLike[]
function M.getDrawPoints(shape)
  local points = {}
  local segments = toProps(shape).segments
  for _, segment in ipairs(type(segments) == "table" and segments or {}) do
    local segmentPoints = type(segment) == "table" and segment.points
    vim.list_extend(
      points,
      type(segmentPoints) == "table" and segmentPoints or {}
    )
  end
  return points
end

---@param shape table
---@return VecLike[]
function M.getLinePoints(shape)
  local pointsById = toProps(shape).points
  if not json.isObject(pointsById) then
    return {}
  end
  local points = vim.tbl_map(function(id)
    return pointsById[id]
  end, json.keys(pointsById))
  table.sort(points, isBelowByIndex)
  return points
end

local LOCAL_BOUNDS_BY_TYPE = {
  note = getNoteSize,
  text = getTextSize,
  draw = function(shape)
    return getPointsBounds(M.getDrawPoints(shape))
  end,
  highlight = function(shape)
    return getPointsBounds(M.getDrawPoints(shape))
  end,
  line = function(shape)
    return getPointsBounds(M.getLinePoints(shape))
  end,
}

---@param model CanvasModel
---@param shape table
---@return Bounds
function M.getLocalBounds(model, shape)
  if shape.type ~= M.GROUP_SHAPE_TYPE then
    return (LOCAL_BOUNDS_BY_TYPE[shape.type] or getBoxSize)(shape)
  end
  local corners = {}
  for _, child in ipairs(model.childrenByParentId[shape.id] or {}) do
    vim.list_extend(corners, M.getCornersInParent(model, child))
  end
  return getPointsBounds(corners)
end

---@param bounds Bounds
---@return VecLike[]
function M.getCorners(bounds)
  local right, bottom = bounds.x + bounds.w, bounds.y + bounds.h
  return {
    { x = bounds.x, y = bounds.y },
    { x = right, y = bounds.y },
    { x = right, y = bottom },
    { x = bounds.x, y = bottom },
  }
end

local transformCorners = function(model, shape, transform)
  return vim.tbl_map(function(corner)
    return M.toParentSpace(transform, corner)
  end, M.getCorners(M.getLocalBounds(model, shape)))
end

---@param model CanvasModel
---@param shape table
---@return VecLike[]
function M.getCornersInParent(model, shape)
  return transformCorners(model, shape, {
    x = toNumber(shape.x),
    y = toNumber(shape.y),
    rotation = toNumber(shape.rotation),
  })
end

---@param model CanvasModel
---@param shape table
---@return Bounds
function M.getPageBounds(model, shape)
  local transform = M.getPageTransform(model, shape)
  if transform.rotation ~= 0 then
    return getPointsBounds(transformCorners(model, shape, transform))
  end
  local bounds = M.getLocalBounds(model, shape)
  return {
    x = transform.x + bounds.x,
    y = transform.y + bounds.y,
    w = bounds.w,
    h = bounds.h,
  }
end

---@param model CanvasModel
---@param shape table
---@param terminal "start"|"end"
---@return table?
function M.findBinding(model, shape, terminal)
  for _, binding in ipairs(model.bindingsByFromId[shape.id] or {}) do
    local props = type(binding.props) == "table" and binding.props or {}
    if props.terminal == terminal and model.recordsById[binding.toId] then
      return binding
    end
  end
  return nil
end

---@param model CanvasModel
---@param shape table
---@return table<string, ArrowTerminal>
function M.getArrowTerminals(model, shape)
  local transform = M.getPageTransform(model, shape)
  local terminals = {}
  for _, terminal in ipairs(TERMINALS) do
    local binding = M.findBinding(model, shape, terminal)
    local point = toProps(shape)[terminal]
    point = type(point) == "table" and point or {}
    terminals[terminal] = M.toParentSpace(
      transform,
      { x = toNumber(point.x), y = toNumber(point.y) }
    )
    if binding then
      local target = model.recordsById[binding.toId]
      local bounds = M.getPageBounds(model, target)
      terminals[terminal] = {
        x = bounds.x + bounds.w / 2,
        y = bounds.y + bounds.h / 2,
        shapeId = target.id,
      }
    end
  end
  return terminals
end

local collectRichText
collectRichText = function(node, texts)
  if type(node) ~= "table" then
    return texts
  end
  if type(node.text) == "string" then
    table.insert(texts, node.text)
  end
  local children = type(node.content) == "table" and node.content or {}
  for _, child in ipairs(children) do
    collectRichText(child, texts)
  end
  return texts
end

local INLINE_TEXT_BY_TYPE = {
  text = function(node)
    return type(node.text) == "string" and node.text or ""
  end,
  hardBreak = function()
    return "\n"
  end,
}

local appendPlaintext
appendPlaintext = function(node, texts, isFirst)
  local toInlineText = INLINE_TEXT_BY_TYPE[node.type]
  if toInlineText then
    table.insert(texts, toInlineText(node))
    return
  end
  if not isFirst then
    table.insert(texts, "\n")
  end
  local children = type(node.content) == "table" and node.content or {}
  for _, child in ipairs(children) do
    appendPlaintext(child, texts, false)
  end
end

---@param richText unknown
---@return string
function M.renderPlaintextFromRichText(richText)
  if type(richText) ~= "table" or type(richText.content) ~= "table" then
    return ""
  end
  local texts = {}
  for position, node in ipairs(richText.content) do
    appendPlaintext(node, texts, position == 1)
  end
  return table.concat(texts)
end

---@param shape table
---@return string
function M.getShapeText(shape)
  local props = toProps(shape)
  local richText = table.concat(collectRichText(props.richText, {}), " ")
  for _, text in ipairs({
    richText,
    props.text,
    props.title,
    props.name,
    props.url,
  }) do
    if type(text) == "string" and vim.trim(text) ~= "" then
      return vim.trim(text)
    end
  end
  return ""
end

---@return string
function M.createShapeId()
  return "shape:" .. generateUid.nanoid()
end

---@return string
function M.createBindingId()
  return "binding:" .. generateUid.nanoid()
end

---@param data TLData
---@param record table
function M.addRecord(data, record)
  local records = data.raw.records
  if type(records) ~= "table" then
    data.raw.records = { record }
    return
  end
  if json.isObject(records) then
    records[record.id] = record
    return
  end
  table.insert(records, record)
end

local PAGE_STATE_LISTS =
  { "selectedShapeIds", "hintingShapeIds", "erasingShapeIds" }
local PAGE_STATE_IDS = {
  "hoveredShapeId",
  "editingShapeId",
  "croppingShapeId",
  "focusedGroupId",
}

local cleanupPageState = function(pageState, removedIds)
  for _, key in ipairs(PAGE_STATE_LISTS) do
    if type(pageState[key]) == "table" then
      pageState[key] = vim.tbl_filter(function(id)
        return not removedIds[id]
      end, pageState[key])
    end
  end
  for _, key in ipairs(PAGE_STATE_IDS) do
    if removedIds[pageState[key]] then
      pageState[key] = vim.NIL
    end
  end
end

---@param data TLData
---@param removedIds table<string, boolean>
function M.removeRecords(data, removedIds)
  for _, record in ipairs(M.listRecords(data)) do
    if record.typeName == PAGE_STATE_TYPE_NAME then
      cleanupPageState(record, removedIds)
    end
  end
  local records = data.raw.records
  if json.isObject(records) then
    for id in pairs(removedIds) do
      records[id] = nil
    end
    return
  end
  data.raw.records = vim.tbl_filter(function(record)
    return not removedIds[record.id]
  end, M.listRecords(data))
end

local makeDocumentRecord = function()
  return json.object({
    gridSize = DEFAULT_GRID_SIZE,
    name = "",
    meta = json.object({}),
    id = DOCUMENT_ID,
    typeName = "document",
  }, { "gridSize", "name", "meta", "id", "typeName" })
end

local makePageRecord = function()
  return json.object({
    meta = json.object({}),
    id = M.DEFAULT_PAGE_ID,
    name = DEFAULT_PAGE_NAME,
    index = indexKey.FIRST_INDEX,
    typeName = "page",
  }, { "meta", "id", "name", "index", "typeName" })
end

---@param data TLData
---@return string
function M.ensurePage(data)
  local model = M.makeModel(data)
  if #model.pages > 0 then
    return M.getCurrentPageId(model)
  end
  if not model.recordsById[DOCUMENT_ID] then
    M.addRecord(data, makeDocumentRecord())
  end
  M.addRecord(data, makePageRecord())
  return M.DEFAULT_PAGE_ID
end

---@param model CanvasModel
---@param parentId string
---@return string
function M.getHighestIndexForParent(model, parentId)
  local children = model.childrenByParentId[parentId] or {}
  local highest = children[#children]
  if not highest then
    return indexKey.FIRST_INDEX
  end
  return indexKey.getIndexAbove(highest.index)
end

---@param model CanvasModel
---@param shape table
---@return string?
function M.getPageId(model, shape)
  local record = shape
  local depth = 0
  while record and depth < MAX_PARENT_DEPTH do
    local parentId = record.parentId
    local isPage = type(parentId) == "string"
      and vim.startswith(parentId, PAGE_ID_PREFIX)
    if isPage then
      return parentId
    end
    record = model.recordsById[parentId]
    depth = depth + 1
  end
  return nil
end

---@param model CanvasModel
---@param shape table
---@return boolean
function M.isLocked(model, shape)
  local record = shape
  for _ = 0, MAX_PARENT_DEPTH do
    if not record or record.isLocked == true then
      return record ~= nil
    end
    record = model.recordsById[record.parentId]
  end
  return false
end

local getAncestorIds = function(model, shape)
  local ancestorIds = {}
  local parent = model.recordsById[shape.parentId]
  while parent and parent.typeName == "shape" do
    if #ancestorIds >= MAX_PARENT_DEPTH then
      break
    end
    table.insert(ancestorIds, parent.id)
    parent = model.recordsById[parent.parentId]
  end
  return ancestorIds
end

---@param model CanvasModel
---@param left table
---@param right table
---@return string?
function M.findCommonAncestor(model, left, right)
  local rightAncestorIds = getAncestorIds(model, right)
  for _, ancestorId in ipairs(getAncestorIds(model, left)) do
    if vim.tbl_contains(rightAncestorIds, ancestorId) then
      return ancestorId
    end
  end
  return nil
end

---@param model CanvasModel
---@param sibling table
---@param target? table
---@return table?
function M.getShapeNearestSibling(model, sibling, target)
  local shape = target
  local depth = 0
  while shape and shape.typeName == "shape" and depth < MAX_PARENT_DEPTH do
    if shape.parentId == sibling.parentId then
      return shape
    end
    shape = model.recordsById[shape.parentId]
    depth = depth + 1
  end
  return nil
end

---@param data TLData
---@param shapeId string
---@param parentId string
function M.reparentShape(data, shapeId, parentId)
  local model = M.makeModel(data)
  local shape = model.recordsById[shapeId]
  local parent = model.recordsById[parentId]
  local isInShape = parent ~= nil and parent.typeName == "shape"
  local parentTransform = isInShape and M.getPageTransform(model, parent)
    or { x = 0, y = 0, rotation = 0 }
  local transform = M.getPageTransform(model, shape)
  local point = M.toLocalSpace(parentTransform, transform)
  shape.index = M.getHighestIndexForParent(model, parentId)
  shape.parentId = parentId
  shape.x, shape.y = point.x, point.y
  shape.rotation = transform.rotation - parentTransform.rotation
end

local intersects = function(left, right, margin)
  return left.x < right.x + right.w + margin
    and right.x < left.x + left.w + margin
    and left.y < right.y + right.h + margin
    and right.y < left.y + left.h + margin
end

local getUnion = function(boundsList)
  local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
  for _, bounds in ipairs(boundsList) do
    minX, minY = math.min(minX, bounds.x), math.min(minY, bounds.y)
    maxX = math.max(maxX, bounds.x + bounds.w)
    maxY = math.max(maxY, bounds.y + bounds.h)
  end
  return { x = minX, y = minY, w = maxX - minX, h = maxY - minY }
end

---@param boundsList Bounds[]
---@return Bounds?
function M.getUnion(boundsList)
  if #boundsList == 0 then
    return nil
  end
  return getUnion(boundsList)
end

local listObstacles = function(model, pageId)
  local obstacles = {}
  for _, shape in ipairs(M.getDescendants(model, pageId)) do
    local bounds = M.getPageBounds(model, shape)
    local isObstacle = not M.ARROW_SHAPE_TYPES[shape.type]
      and bounds.w > 0
      and bounds.h > 0
    if isObstacle then
      table.insert(obstacles, bounds)
    end
  end
  return obstacles
end

---@param model CanvasModel
---@param pageId string
---@param size { w: number, h: number }
---@return VecLike
function M.findPlacement(model, pageId, size)
  local obstacles = listObstacles(model, pageId)
  if #obstacles == 0 then
    return { x = 0, y = 0 }
  end

  local area = getUnion(obstacles)
  local originX, originY = math.floor(area.x), math.floor(area.y)
  local stepX = size.w + PLACEMENT_GAP_PX
  local stepY = size.h + PLACEMENT_GAP_PX
  local columns =
    math.max(MIN_PLACEMENT_COLUMNS, math.floor(area.w / stepX) + 1)
  local rows = math.floor(area.h / stepY) + 1
  for row = 0, rows - 1 do
    for column = 0, columns - 1 do
      local candidate = {
        x = originX + column * stepX,
        y = originY + row * stepY,
        w = size.w,
        h = size.h,
      }
      local isFree = vim.iter(obstacles):all(function(obstacle)
        return not intersects(candidate, obstacle, PLACEMENT_GAP_PX / 2)
      end)
      if isFree then
        return { x = candidate.x, y = candidate.y }
      end
    end
  end
  return {
    x = originX,
    y = math.ceil(area.y + area.h) + PLACEMENT_GAP_PX,
  }
end

local collectRemovals
collectRemovals = function(model, shapeId, removedIds)
  if removedIds[shapeId] or not model.recordsById[shapeId] then
    return removedIds
  end
  removedIds[shapeId] = true
  for _, child in ipairs(model.childrenByParentId[shapeId] or {}) do
    collectRemovals(model, child.id, removedIds)
  end
  for _, binding in ipairs(model.bindingsByFromId[shapeId] or {}) do
    removedIds[binding.id] = true
  end
  for _, binding in ipairs(model.bindingsByToId[shapeId] or {}) do
    removedIds[binding.id] = true
    if binding.type == RELATION_BINDING_TYPE then
      collectRemovals(model, binding.fromId, removedIds)
    end
  end
  return removedIds
end

---@param model CanvasModel
---@param shapeId string
---@return table<string, boolean>
function M.collectRemovals(model, shapeId)
  return collectRemovals(model, shapeId, {})
end

return M
