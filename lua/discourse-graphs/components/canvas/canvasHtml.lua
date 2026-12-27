local canvasOutline =
  require("discourse-graphs.components.canvas.canvasOutline")
local canvasRecords =
  require("discourse-graphs.components.canvas.utils.canvasRecords")
local relationTypeUtils =
  require("discourse-graphs.components.canvas.utils.relationTypeUtils")

local M = {}

local BOARD_MARGIN_PX = 80
local MIN_BOARD_SIZE_PX = 400
local NODE_RADIUS_PX = 6
local DEFAULT_NODE_COLOR = "#9e9e9e"
local DARK_TEXT_COLOR = "#1d1d1d"
local LIGHT_TEXT_COLOR = "#ffffff"
local LUMINANCE_THRESHOLD = 150
local RED_WEIGHT = 0.299
local GREEN_WEIGHT = 0.587
local BLUE_WEIGHT = 0.114
local BEND_CONTROL_FACTOR = 2
local ARROWHEAD_LENGTH_PX = 14
local ARROWHEAD_HALF_WIDTH_PX = 6
local HEX_COLOR = "^#%x%x%x%x%x%x$"
local INVALID_XML_CHARACTERS = "[%z\1-\8\11\12\14-\31]"

local ESCAPES = {
  ["&"] = "&amp;",
  ["<"] = "&lt;",
  [">"] = "&gt;",
  ['"'] = "&quot;",
  ["'"] = "&#39;",
}

local STYLE = table.concat({
  ":root { color-scheme: light dark; }",
  "body { margin: 0; background: #f7f7f5; color: #1d1d1d; }",
  "body { font: 15px/1.5 system-ui, 'Segoe UI', sans-serif; }",
  "header { padding: 16px 24px 8px; }",
  "h1 { margin: 0; font-size: 20px; }",
  "h2 { margin: 0; padding: 8px 24px; font-size: 14px; color: #6b6b6b; }",
  "header p { margin: 4px 0 0; color: #6b6b6b; font-size: 13px; }",
  ".board { display: block; width: 100%; height: 82vh; }",
  ".board { border: solid #d9d9d4; border-width: 1px 0; }",
  ".board { cursor: grab; touch-action: none; }",
  ".board:active { cursor: grabbing; }",
  ".label { display: flex; align-items: center; height: 100%; }",
  ".label { box-sizing: border-box; padding: 8px 12px; overflow: hidden; }",
  ".label { font-weight: 600; font-size: 18px; line-height: 1.5; }",
  ".label { overflow-wrap: anywhere; }",
  ".plain { font-weight: 400; color: #1d1d1d; }",
  ".node rect { stroke: rgba(0, 0, 0, 0.55); stroke-width: 2; }",
  ".frame { fill: none; stroke: #8a8a85; stroke-width: 2; }",
  ".frame { stroke-dasharray: 6 5; }",
  ".stroke { fill: none; stroke-width: 3; stroke-linecap: round; }",
  ".arrow path { fill: none; stroke-width: 3; }",
  ".arrow text { font-size: 16px; text-anchor: middle; fill: #1d1d1d; }",
  ".arrow text { dominant-baseline: middle; paint-order: stroke; }",
  ".arrow text { stroke: #f7f7f5; stroke-width: 6px; }",
  "@media (prefers-color-scheme: dark) {",
  "body { background: #1b1b1a; color: #ececea; }",
  "h2, header p { color: #9a9a94; }",
  ".board { border-color: #3a3a37; }",
  ".plain { color: #ececea; }",
  ".arrow text { fill: #ececea; stroke: #1b1b1a; }",
  "}",
}, "\n")

local SCRIPT = table.concat({
  "(function () {",
  "  var ZOOM_STEP = 1.1;",
  "  var boards = document.querySelectorAll('svg.board');",
  "  boards.forEach(function (board) {",
  "    var home = board.getAttribute('viewBox');",
  "    var drag = null;",
  "    var read = function () {",
  "      return board.getAttribute('viewBox').split(' ').map(Number);",
  "    };",
  "    var write = function (box) {",
  "      board.setAttribute('viewBox', box.join(' '));",
  "    };",
  "    var zoom = function (event) {",
  "      event.preventDefault();",
  "      var box = read();",
  "      var area = board.getBoundingClientRect();",
  "      var factor = event.deltaY > 0 ? ZOOM_STEP : 1 / ZOOM_STEP;",
  "      var ratioX = (event.clientX - area.left) / area.width;",
  "      var ratioY = (event.clientY - area.top) / area.height;",
  "      var width = box[2] * factor;",
  "      var height = box[3] * factor;",
  "      var left = box[0] + (box[2] - width) * ratioX;",
  "      var top = box[1] + (box[3] - height) * ratioY;",
  "      write([left, top, width, height]);",
  "    };",
  "    var pan = function (event) {",
  "      if (drag === null) {",
  "        return;",
  "      }",
  "      var area = board.getBoundingClientRect();",
  "      var scaleX = drag.box[2] / area.width;",
  "      var scaleY = drag.box[3] / area.height;",
  "      var scale = Math.max(scaleX, scaleY);",
  "      var left = drag.box[0] - (event.clientX - drag.x) * scale;",
  "      var top = drag.box[1] - (event.clientY - drag.y) * scale;",
  "      write([left, top, drag.box[2], drag.box[3]]);",
  "    };",
  "    board.addEventListener('wheel', zoom, { passive: false });",
  "    board.addEventListener('pointermove', pan);",
  "    board.addEventListener('pointerdown', function (event) {",
  "      drag = { x: event.clientX, y: event.clientY, box: read() };",
  "      board.setPointerCapture(event.pointerId);",
  "    });",
  "    board.addEventListener('pointerup', function () {",
  "      drag = null;",
  "    });",
  "    board.addEventListener('dblclick', function () {",
  "      board.setAttribute('viewBox', home);",
  "    });",
  "  });",
  "})();",
}, "\n")

---@class CanvasHtmlParams
---@field title string
---@field description CanvasDescription

---@param text unknown
---@return string
function M.escapeHtml(text)
  local clean = tostring(text):gsub(INVALID_XML_CHARACTERS, "")
  return (clean:gsub("[&<>\"']", ESCAPES))
end

---@param color unknown
---@return string
function M.toHexColor(color)
  if type(color) == "string" and color:match(HEX_COLOR) then
    return color:lower()
  end
  return DEFAULT_NODE_COLOR
end

local getTextColor = function(hexColor)
  local red = tonumber(hexColor:sub(2, 3), 16)
  local green = tonumber(hexColor:sub(4, 5), 16)
  local blue = tonumber(hexColor:sub(6, 7), 16)
  local luminance = red * RED_WEIGHT + green * GREEN_WEIGHT + blue * BLUE_WEIGHT
  return luminance > LUMINANCE_THRESHOLD and DARK_TEXT_COLOR or LIGHT_TEXT_COLOR
end

local number = function(value)
  return (string.format("%.1f", value):gsub("%.0$", ""))
end

local attributes = function(bounds)
  return string.format(
    'x="%s" y="%s" width="%s" height="%s"',
    number(bounds.x),
    number(bounds.y),
    number(math.max(bounds.w, 1)),
    number(math.max(bounds.h, 1))
  )
end

local renderLabel = function(bounds, text, class, color)
  local style = color and string.format(' style="color: %s"', color) or ""
  return string.format(
    '<foreignObject %s><div xmlns="http://www.w3.org/1999/xhtml" class="%s"%s>%s</div></foreignObject>',
    attributes(bounds),
    class,
    style,
    M.escapeHtml(text)
  )
end

local renderNode = function(item)
  local nodeColor = item.nodeType and item.nodeType.color
  local color = M.toHexColor(nodeColor)
  return table.concat({
    string.format('<g class="node" data-shape-id="%s">', M.escapeHtml(item.id)),
    string.format("<title>%s</title>", M.escapeHtml(item.title)),
    string.format(
      '<rect %s rx="%d" fill="%s" />',
      attributes(item.bounds),
      NODE_RADIUS_PX,
      color
    ),
    renderLabel(item.bounds, item.title, "label", getTextColor(color)),
    "</g>",
  }, "\n")
end

local getStrokeColor = function(item)
  local props = type(item.shape.props) == "table" and item.shape.props or {}
  local color = item.relationType and item.relationType.color or props.color
  return relationTypeUtils.toPaletteColor(color)
end

local toPolylinePoints = function(item, points)
  local originX, originY = item.bounds.x, item.bounds.y
  local minX, minY = math.huge, math.huge
  for _, point in ipairs(points) do
    minX, minY = math.min(minX, point.x), math.min(minY, point.y)
  end
  return table.concat(
    vim.tbl_map(function(point)
      return string.format(
        "%s,%s",
        number(originX + point.x - minX),
        number(originY + point.y - minY)
      )
    end, points),
    " "
  )
end

local renderStroke = function(item, points)
  if #points == 0 then
    return ""
  end
  return string.format(
    '<polyline class="stroke" points="%s" stroke="%s" />',
    toPolylinePoints(item, points),
    getStrokeColor(item)
  )
end

local renderFrame = function(item)
  local text = item.title ~= "" and item.title
    or string.format("(%s)", item.type)
  return table.concat({
    string.format('<rect class="frame" %s />', attributes(item.bounds)),
    renderLabel(item.bounds, text, "label plain"),
  }, "\n")
end

local OTHER_RENDERERS = {
  draw = function(item)
    return renderStroke(item, canvasRecords.getDrawPoints(item.shape))
  end,
  highlight = function(item)
    return renderStroke(item, canvasRecords.getDrawPoints(item.shape))
  end,
  line = function(item)
    return renderStroke(item, canvasRecords.getLinePoints(item.shape))
  end,
  text = function(item)
    return renderLabel(item.bounds, item.title, "label plain")
  end,
  group = function()
    return ""
  end,
}

local clipToBounds = function(bounds, toward)
  local centerX = bounds.x + bounds.w / 2
  local centerY = bounds.y + bounds.h / 2
  local deltaX, deltaY = toward.x - centerX, toward.y - centerY
  if deltaX == 0 and deltaY == 0 then
    return { x = centerX, y = centerY }
  end
  local scaleX = deltaX ~= 0 and (bounds.w / 2) / math.abs(deltaX) or math.huge
  local scaleY = deltaY ~= 0 and (bounds.h / 2) / math.abs(deltaY) or math.huge
  local scale = math.min(scaleX, scaleY, 1)
  return { x = centerX + deltaX * scale, y = centerY + deltaY * scale }
end

local getControlPoint = function(item, from, to)
  local props = type(item.shape.props) == "table" and item.shape.props or {}
  local bend = type(props.bend) == "number" and props.bend or 0
  local deltaX, deltaY = to.x - from.x, to.y - from.y
  local length = math.sqrt(deltaX * deltaX + deltaY * deltaY)
  local middle = { x = (from.x + to.x) / 2, y = (from.y + to.y) / 2 }
  if length == 0 or bend == 0 then
    return middle
  end
  local offset = BEND_CONTROL_FACTOR * bend / length
  return { x = middle.x - deltaY * offset, y = middle.y + deltaX * offset }
end

local clipTerminal = function(description, terminal, toward)
  local target = terminal.shapeId and description.itemsById[terminal.shapeId]
  if not target then
    return terminal
  end
  return clipToBounds(target.bounds, toward)
end

local renderArrowhead = function(control, to, color)
  local deltaX, deltaY = to.x - control.x, to.y - control.y
  local length = math.sqrt(deltaX * deltaX + deltaY * deltaY)
  if length == 0 then
    return ""
  end
  local unitX, unitY = deltaX / length, deltaY / length
  local baseX = to.x - unitX * ARROWHEAD_LENGTH_PX
  local baseY = to.y - unitY * ARROWHEAD_LENGTH_PX
  local sideX = -unitY * ARROWHEAD_HALF_WIDTH_PX
  local sideY = unitX * ARROWHEAD_HALF_WIDTH_PX
  return string.format(
    '<polygon points="%s,%s %s,%s %s,%s" fill="%s" />',
    number(to.x),
    number(to.y),
    number(baseX + sideX),
    number(baseY + sideY),
    number(baseX - sideX),
    number(baseY - sideY),
    color
  )
end

local renderArrowLabel = function(item, from, control, to)
  if item.title == "" then
    return ""
  end
  return string.format(
    '<text x="%s" y="%s">%s</text>',
    number((from.x + to.x) / 4 + control.x / 2),
    number((from.y + to.y) / 4 + control.y / 2),
    M.escapeHtml(canvasOutline.toSingleLine(item.title))
  )
end

local renderArrow = function(description, item)
  local terminals = item.terminals
  local control = getControlPoint(item, terminals.start, terminals["end"])
  local from = clipTerminal(description, terminals.start, control)
  local to = clipTerminal(description, terminals["end"], control)
  local color = getStrokeColor(item)
  return table.concat({
    string.format(
      '<g class="arrow" data-shape-id="%s">',
      M.escapeHtml(item.id)
    ),
    string.format(
      '<path d="M %s %s Q %s %s %s %s" stroke="%s" />',
      number(from.x),
      number(from.y),
      number(control.x),
      number(control.y),
      number(to.x),
      number(to.y),
      color
    ),
    renderArrowhead(control, to, color),
    renderArrowLabel(item, from, control, to),
    "</g>",
  }, "\n")
end

local renderOther = function(description, item)
  if item.terminals then
    return renderArrow(description, item)
  end
  local render = OTHER_RENDERERS[item.type] or renderFrame
  return string.format(
    '<g class="other" data-shape-id="%s">\n%s\n</g>',
    M.escapeHtml(item.id),
    render(item)
  )
end

local getViewBox = function(page)
  local boundsList = {}
  for _, list in ipairs({ page.nodes, page.others, page.relations }) do
    for _, item in ipairs(list) do
      table.insert(boundsList, item.bounds)
      for _, terminal in pairs(item.terminals or {}) do
        local point = { x = terminal.x, y = terminal.y, w = 0, h = 0 }
        table.insert(boundsList, point)
      end
    end
  end
  local union = canvasRecords.getUnion(boundsList)
    or { x = 0, y = 0, w = MIN_BOARD_SIZE_PX, h = MIN_BOARD_SIZE_PX }
  return string.format(
    "%s %s %s %s",
    number(union.x - BOARD_MARGIN_PX),
    number(union.y - BOARD_MARGIN_PX),
    number(union.w + 2 * BOARD_MARGIN_PX),
    number(union.h + 2 * BOARD_MARGIN_PX)
  )
end

local renderPage = function(description, page)
  local parts = {
    '<section class="page">',
    string.format(
      "<h2>%s</h2>",
      M.escapeHtml(page.name ~= "" and page.name or page.id)
    ),
    string.format(
      '<svg class="board" xmlns="http://www.w3.org/2000/svg" viewBox="%s" role="img" aria-label="%s">',
      getViewBox(page),
      M.escapeHtml(page.name)
    ),
  }
  for _, item in ipairs(page.others) do
    table.insert(parts, renderOther(description, item))
  end
  for _, item in ipairs(page.nodes) do
    table.insert(parts, renderNode(item))
  end
  for _, item in ipairs(page.relations) do
    table.insert(parts, renderArrow(description, item))
  end
  table.insert(parts, "</svg>")
  table.insert(parts, "</section>")
  return table.concat(parts, "\n")
end

local toContentSecurityHash = function(source)
  local hex = vim.fn.sha256(source)
  local bytes = hex:gsub("%x%x", function(pair)
    return string.char(tonumber(pair, 16))
  end)
  return vim.base64.encode(bytes)
end

---@param params { title: string, style: string, script: string }
---@return string[]
function M.makeHead(params)
  local title = M.escapeHtml(params.title)
  return {
    "<!DOCTYPE html>",
    '<html lang="en">',
    "<head>",
    '<meta charset="utf-8" />',
    string.format(
      "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; script-src 'sha256-%s'\" />",
      toContentSecurityHash(params.script)
    ),
    '<meta name="viewport" content="width=device-width, initial-scale=1" />',
    string.format("<title>%s</title>", title),
    string.format("<style>%s</style>", params.style),
    "</head>",
    "<body>",
    "<header>",
    string.format("<h1>%s</h1>", title),
  }
end

---@param params CanvasHtmlParams
---@return string
function M.render(params)
  local description = params.description
  local parts = M.makeHead({
    title = params.title,
    style = STYLE,
    script = SCRIPT,
  })
  vim.list_extend(parts, {
    string.format(
      "<p>Read-only view of a Discourse Graph canvas · %s · scroll to zoom, drag to pan, double-click to reset</p>",
      M.escapeHtml(canvasOutline.summarize(description))
    ),
    "</header>",
    "<main>",
  })
  for _, page in ipairs(description.pages) do
    table.insert(parts, renderPage(description, page))
  end
  vim.list_extend(parts, {
    "</main>",
    string.format("<script>%s</script>", SCRIPT),
    "</body>",
    "</html>",
    "",
  })
  return table.concat(parts, "\n")
end

return M
