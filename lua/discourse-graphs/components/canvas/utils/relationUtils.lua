local canvasRecords =
  require("discourse-graphs.components.canvas.utils.canvasRecords")

local M = {}

local MIN_ARROW_BEND = 8
local MIN_ARROW_LENGTH = 10
local BOUND_ARROW_OFFSET = 10
local STROKE_SIZES = { s = 2, m = 3.5, l = 5, xl = 10 }
local POINT_TOLERANCE = 0.0001
local NEAR_DISTANCE = 1
local CENTER = { x = 0.5, y = 0.5 }

---@class RelationInfo
---@field isStraight boolean
---@field start VecLike
---@field end VecLike

---@class BoundShapeInfo
---@field shape table
---@field transform Transform
---@field outline VecLike[]
---@field isExact boolean
---@field didIntersect boolean

local add = function(left, right, factor)
  factor = factor or 1
  return { x = left.x + right.x * factor, y = left.y + right.y * factor }
end

local subtract = function(left, right)
  return { x = left.x - right.x, y = left.y - right.y }
end

local getLength = function(vector)
  return math.sqrt(vector.x * vector.x + vector.y * vector.y)
end

local getDistance = function(left, right)
  return getLength(subtract(left, right))
end

local toUnit = function(vector)
  local length = getLength(vector)
  if length == 0 then
    return { x = vector.x, y = vector.y }
  end
  return { x = vector.x / length, y = vector.y / length }
end

local isSamePoint = function(left, right)
  return math.abs(left.x - right.x) < POINT_TOLERANCE
    and math.abs(left.y - right.y) < POINT_TOLERANCE
end

local intersectSegments = function(a1, a2, b1, b2)
  local a, b = subtract(a2, a1), subtract(b2, b1)
  local between = subtract(a1, b1)
  local divisor = b.y * a.x - b.x * a.y
  if divisor == 0 then
    return nil
  end
  local alongA = (b.x * between.y - b.y * between.x) / divisor
  local alongB = (a.x * between.y - a.y * between.x) / divisor
  if alongA < 0 or alongA > 1 or alongB < 0 or alongB > 1 then
    return nil
  end
  return add(a1, a, alongA)
end

local getNearestOnSegment = function(point, first, last)
  local direction = subtract(last, first)
  local squared = direction.x * direction.x + direction.y * direction.y
  if squared == 0 then
    return first
  end
  local offset = subtract(point, first)
  local along = (offset.x * direction.x + offset.y * direction.y) / squared
  return add(first, direction, math.max(0, math.min(1, along)))
end

local pickClosest = function(points, target)
  local closest, closestDistance
  for _, point in ipairs(points) do
    local distance = getDistance(point, target)
    if not closest or distance < closestDistance then
      closest, closestDistance = point, distance
    end
  end
  return closest, closestDistance
end

local collectOnOutline = function(outline, toPoint)
  local points = {}
  for index, corner in ipairs(outline) do
    local point = toPoint(corner, outline[index % #outline + 1])
    if point then
      table.insert(points, point)
    end
  end
  return points
end

local getBoundShapeInfo = function(model, arrow, terminal)
  local binding = canvasRecords.findBinding(model, arrow, terminal)
  if not binding then
    return nil
  end
  local shape = model.recordsById[binding.toId]
  local bounds = canvasRecords.getLocalBounds(model, shape)
  return {
    shape = shape,
    binding = binding,
    bounds = bounds,
    transform = canvasRecords.getPageTransform(model, shape),
    outline = canvasRecords.getCorners(bounds),
    isExact = binding.props.isExact == true,
    didIntersect = false,
  }
end

local contains = function(outer, inner)
  return outer.x < inner.x
    and outer.y < inner.y
    and outer.x + outer.w > inner.x + inner.w
    and outer.y + outer.h > inner.y + inner.h
end

local getBoundShapeRelationships = function(model, startInfo, endInfo)
  if not startInfo or not endInfo then
    return "safe"
  end
  if startInfo.shape == endInfo.shape then
    return "double-bound"
  end
  local startBounds = canvasRecords.getPageBounds(model, startInfo.shape)
  local endBounds = canvasRecords.getPageBounds(model, endInfo.shape)
  if contains(startBounds, endBounds) then
    return "start-contains-end"
  end
  if contains(endBounds, startBounds) then
    return "end-contains-start"
  end
  return "safe"
end

local toPoint = function(point)
  point = type(point) == "table" and point or {}
  return { x = tonumber(point.x) or 0, y = tonumber(point.y) or 0 }
end

local getTerminal = function(params)
  local info = params.info
  if not info then
    return toPoint(params.point)
  end
  local isPrecise = info.binding.props.isPrecise == true or params.isForced
  local anchor = isPrecise and toPoint(info.binding.props.normalizedAnchor)
    or CENTER
  local pagePoint = canvasRecords.toParentSpace(info.transform, {
    x = info.bounds.x + anchor.x * info.bounds.w,
    y = info.bounds.y + anchor.y * info.bounds.h,
  })
  return canvasRecords.toLocalSpace(params.arrowTransform, pagePoint)
end

local movePointToOutline = function(point, opposite, arrowTransform, info)
  if not info or info.isExact then
    return point
  end
  local toTarget = function(arrowPoint)
    return canvasRecords.toLocalSpace(
      info.transform,
      canvasRecords.toParentSpace(arrowTransform, arrowPoint)
    )
  end
  local from, to = toTarget(opposite), toTarget(point)
  local crossings = collectOnOutline(info.outline, function(first, last)
    return intersectSegments(from, to, first, last)
  end)
  local crossing = pickClosest(crossings, from)
  if not crossing then
    local nearest = collectOnOutline(info.outline, function(first, last)
      return getNearestOnSegment(to, first, last)
    end)
    local distance
    crossing, distance = pickClosest(nearest, to)
    if not crossing or distance >= NEAR_DISTANCE then
      return point
    end
  end
  info.didIntersect = true
  return canvasRecords.toLocalSpace(
    arrowTransform,
    canvasRecords.toParentSpace(info.transform, crossing)
  )
end

local getStrokeOffset = function(props, info)
  local size = type(info.shape.props) == "table" and info.shape.props.size
  return (STROKE_SIZES[props.size] or 0) / 2 + (STROKE_SIZES[size] or 0) / 2
end

local getScale = function(props)
  return type(props.scale) == "number" and props.scale or 1
end

local getStraightArrowInfo = function(params)
  local props, startInfo, endInfo =
    params.props, params.startInfo, params.endInfo
  local startHandle, endHandle = params.startHandle, params.endHandle
  local scale = getScale(props)
  if isSamePoint(startHandle, endHandle) then
    return { isStraight = true, start = startHandle, ["end"] = endHandle }
  end

  local handleUnit = toUnit(subtract(endHandle, startHandle))
  local transform = params.arrowTransform
  local b = movePointToOutline(endHandle, startHandle, transform, endInfo)
  local a = movePointToOutline(startHandle, endHandle, transform, startInfo)

  local relationship = params.relationship
  local isBoundTwice = startInfo ~= nil and endInfo ~= nil
  local isSafe = isBoundTwice
    and relationship == "safe"
    and not startInfo.isExact
    and not endInfo.isExact
  if isSafe and endInfo.didIntersect and not startInfo.didIntersect then
    a = add(b, handleUnit, MIN_ARROW_LENGTH * scale)
  elseif isSafe and not endInfo.didIntersect then
    b = add(a, handleUnit, -MIN_ARROW_LENGTH * scale)
  end

  local unit = toUnit(subtract(b, a))
  local didFlip = not isSamePoint(unit, handleUnit)
  local direction = didFlip and -1 or 1
  local minLength = MIN_ARROW_LENGTH * scale
  local getOffset = function(info, arrowhead, containing)
    local isOffset = info
      and arrowhead ~= "none"
      and not info.isExact
      and relationship ~= containing
      and relationship ~= "double-bound"
    if not isOffset then
      return 0
    end
    local strokeOffset = getStrokeOffset(props, info)
    minLength = minLength + strokeOffset * scale
    return (BOUND_ARROW_OFFSET + strokeOffset) * scale
  end
  local offsetA =
    getOffset(startInfo, props.arrowheadStart, "start-contains-end")
  local offsetB = getOffset(endInfo, props.arrowheadEnd, "end-contains-start")

  local offsetStart = add(a, unit, offsetA * direction)
  local offsetEnd = add(b, unit, -offsetB * direction)
  if getDistance(offsetStart, offsetEnd) < minLength then
    local factor = offsetA ~= 0 and offsetB ~= 0 and -1.5 or -1
    offsetA, offsetB = offsetA * factor, offsetB * factor
  end

  a = add(a, unit, offsetA * direction)
  b = add(b, unit, -offsetB * direction)
  if didFlip and isBoundTwice then
    b = add(a, unit, -MIN_ARROW_LENGTH * scale)
  end
  return { isStraight = true, start = a, ["end"] = b }
end

---@param shape table
---@return boolean
function M.getIsArrowStraight(shape)
  local props = shape.props
  local bend = type(props.bend) == "number" and props.bend or 0
  return props.kind ~= "elbow"
    and math.abs(bend) < MIN_ARROW_BEND * getScale(props)
end

---@param model CanvasModel
---@param arrow table
---@return RelationInfo
function M.getArrowInfo(model, arrow)
  local props = arrow.props
  local startInfo = getBoundShapeInfo(model, arrow, "start")
  local endInfo = getBoundShapeInfo(model, arrow, "end")
  local arrowTransform = canvasRecords.getPageTransform(model, arrow)
  local relationship = getBoundShapeRelationships(model, startInfo, endInfo)
  local isDoubleBound = relationship == "double-bound"
  local startHandle = getTerminal({
    info = startInfo,
    point = props.start,
    arrowTransform = arrowTransform,
    isForced = isDoubleBound or relationship == "start-contains-end",
  })
  local endHandle = getTerminal({
    info = endInfo,
    point = props["end"],
    arrowTransform = arrowTransform,
    isForced = isDoubleBound or relationship == "end-contains-start",
  })
  if not M.getIsArrowStraight(arrow) then
    return { isStraight = false, start = startHandle, ["end"] = endHandle }
  end
  return getStraightArrowInfo({
    props = props,
    arrowTransform = arrowTransform,
    relationship = relationship,
    startInfo = startInfo,
    endInfo = endInfo,
    startHandle = startHandle,
    endHandle = endHandle,
  })
end

---@param model CanvasModel
---@param arrow table
---@return { start?: table, end?: table }
function M.getArrowBindings(model, arrow)
  return {
    start = canvasRecords.findBinding(model, arrow, "start"),
    ["end"] = canvasRecords.findBinding(model, arrow, "end"),
  }
end

return M
