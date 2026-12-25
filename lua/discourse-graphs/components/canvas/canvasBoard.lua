local canvasOutline =
  require("discourse-graphs.components.canvas.canvasOutline")
local relationTypeUtils =
  require("discourse-graphs.components.canvas.utils.relationTypeUtils")

local M = {}

local ROW_UNITS_PER_COLUMN_UNIT = 2
local MIN_UNITS_PER_COLUMN = 1
local MIN_BOX_COLUMNS = 8
local MIN_BOX_ROWS = 3
local MAX_BOARD_COLUMNS = 400
local BORDER_CELLS = 2
local LABEL_PADDING_CELLS = 2
local DETOUR_LANE_COLUMNS = 2
local DETOUR_LANE_ROWS = 2
local ELLIPSIS = "…"
local CROSSING = "┼"
local DEFAULT_RELATION_COLOR = "black"

M.DEFAULT_UNITS_PER_COLUMN = 10

local NODE_BORDER = {
  topLeft = "╭",
  topRight = "╮",
  bottomLeft = "╰",
  bottomRight = "╯",
  horizontal = "─",
  vertical = "│",
}
local OTHER_BORDER = {
  topLeft = "┌",
  topRight = "┐",
  bottomLeft = "└",
  bottomRight = "┘",
  horizontal = "┄",
  vertical = "┆",
}
local UNDRAWN_TYPES =
  { draw = true, highlight = true, line = true, group = true }
local BORDERLESS_TYPES = { text = true }
local ARROWHEADS = { right = "▶", left = "◀", down = "▼", up = "▲" }
local STRAIGHTS = { right = "─", left = "─", down = "│", up = "│" }
local PERPENDICULARS = { ["─"] = "│", ["│"] = "─" }
local CORNERS = {
  ["right>down"] = "┐",
  ["right>up"] = "┘",
  ["left>down"] = "┌",
  ["left>up"] = "└",
  ["down>right"] = "└",
  ["down>left"] = "┘",
  ["up>right"] = "┌",
  ["up>left"] = "┐",
}

---@class BoardCell
---@field glyph string
---@field item? CanvasItem
---@field color? string
---@field isArrow? boolean

---@class BoardRect
---@field left integer
---@field right integer
---@field top integer
---@field bottom integer

---@class BoardOptions
---@field unitsPerColumn? number
---@field fitColumns? integer

---@class BoardCharacter
---@field glyph string
---@field width integer

local round = function(value)
  return math.floor(value + 0.5)
end

local makeGrid = function()
  return {
    rows = {},
    firstRow = math.huge,
    lastRow = -math.huge,
    firstColumn = math.huge,
    lastColumn = -math.huge,
    detourCount = 0,
  }
end

local setCell = function(grid, row, column, cell)
  grid.rows[row] = grid.rows[row] or {}
  grid.rows[row][column] = cell
  grid.firstRow, grid.lastRow =
    math.min(grid.firstRow, row), math.max(grid.lastRow, row)
  grid.firstColumn = math.min(grid.firstColumn, column)
  grid.lastColumn = math.max(grid.lastColumn, column)
end

local getCell = function(grid, row, column)
  return grid.rows[row] and grid.rows[row][column]
end

local toCharacters = function(text)
  local characters = {}
  for _, glyph in ipairs(vim.fn.split(text, "\\zs")) do
    local width = vim.fn.strdisplaywidth(glyph)
    local previous = characters[#characters]
    if width == 0 and previous then
      previous.glyph = previous.glyph .. glyph
    elseif width > 0 then
      table.insert(characters, { glyph = glyph, width = width })
    end
  end
  return characters
end

local getWidth = function(characters)
  local width = 0
  for _, character in ipairs(characters) do
    width = width + character.width
  end
  return width
end

local endWithEllipsis = function(line, width)
  while #line > 0 and getWidth(line) > width - 1 do
    table.remove(line)
  end
  table.insert(line, { glyph = ELLIPSIS, width = 1 })
  return line
end

local wrapText = function(text, width, maxLines)
  local lines = { {} }
  local startLine = function()
    table.insert(lines, {})
  end
  for _, word in ipairs(vim.split(canvasOutline.toSingleLine(text), " ")) do
    local characters = toCharacters(word)
    local lineWidth = getWidth(lines[#lines])
    if lineWidth > 0 and lineWidth + 1 + getWidth(characters) > width then
      startLine()
    elseif lineWidth > 0 then
      table.insert(lines[#lines], { glyph = " ", width = 1 })
    end
    for _, character in ipairs(characters) do
      if getWidth(lines[#lines]) + character.width > width then
        startLine()
      end
      table.insert(lines[#lines], character)
    end
  end

  if #lines <= maxLines then
    return lines
  end
  local kept = vim.list_slice(lines, 1, maxLines)
  kept[maxLines] = endWithEllipsis(kept[maxLines], width)
  return kept
end

local drawCharacters = function(grid, position, characters, cell)
  local column = position.column
  for _, character in ipairs(characters) do
    setCell(
      grid,
      position.row,
      column,
      vim.tbl_extend("force", cell, { glyph = character.glyph })
    )
    for extra = 1, character.width - 1 do
      setCell(
        grid,
        position.row,
        column + extra,
        vim.tbl_extend("force", cell, { glyph = "" })
      )
    end
    column = column + character.width
  end
end

local getItemColor = function(item)
  if item.nodeType then
    return item.nodeType.color
  end
  local relationColor = item.relationType and item.relationType.color
  if relationColor and relationColor ~= DEFAULT_RELATION_COLOR then
    return relationTypeUtils.toPaletteColor(relationColor)
  end
  return nil
end

local getBoxText = function(item)
  if item.title ~= "" then
    return item.title
  end
  return string.format("(%s)", item.type)
end

local drawBorder = function(grid, rect, border, cell)
  local put = function(row, column, glyph)
    setCell(grid, row, column, vim.tbl_extend("force", cell, { glyph = glyph }))
  end
  for column = rect.left + 1, rect.right - 1 do
    put(rect.top, column, border.horizontal)
    put(rect.bottom, column, border.horizontal)
  end
  for row = rect.top + 1, rect.bottom - 1 do
    put(row, rect.left, border.vertical)
    put(row, rect.right, border.vertical)
  end
  put(rect.top, rect.left, border.topLeft)
  put(rect.top, rect.right, border.topRight)
  put(rect.bottom, rect.left, border.bottomLeft)
  put(rect.bottom, rect.right, border.bottomRight)
end

local drawBox = function(grid, rect, item)
  local cell = { item = item, color = getItemColor(item) }
  local hasBorder = not BORDERLESS_TYPES[item.type]
  local inset = hasBorder and 1 or 0
  for row = rect.top, rect.bottom do
    for column = rect.left, rect.right do
      setCell(grid, row, column, vim.tbl_extend("force", cell, { glyph = " " }))
    end
  end
  if hasBorder then
    local border = item.kind == "node" and NODE_BORDER or OTHER_BORDER
    drawBorder(grid, rect, border, cell)
  end

  local innerColumns = rect.right - rect.left + 1 - inset * BORDER_CELLS
  local innerRows = rect.bottom - rect.top + 1 - inset * BORDER_CELLS
  local lines = wrapText(getBoxText(item), innerColumns, innerRows)
  local firstRow = rect.top + inset + math.floor((innerRows - #lines) / 2)
  for offset, line in ipairs(lines) do
    drawCharacters(
      grid,
      { row = firstRow + offset - 1, column = rect.left + inset },
      line,
      cell
    )
  end
end

local isBox = function(item)
  return not item.terminals
    and not UNDRAWN_TYPES[item.type]
    and item.bounds.w > 0
    and item.bounds.h > 0
end

local listBoxes = function(page)
  local boxes = vim.tbl_filter(isBox, page.others)
  return vim.list_extend(boxes, page.nodes)
end

local listArrows = function(page)
  local arrows = vim.tbl_filter(function(item)
    return item.terminals ~= nil
  end, page.others)
  return vim.list_extend(arrows, page.relations)
end

local getExtent = function(boxes, arrows)
  local minX, minY, maxX, maxY
  local include = function(x, y)
    minX, maxX = math.min(minX or x, x), math.max(maxX or x, x)
    minY, maxY = math.min(minY or y, y), math.max(maxY or y, y)
  end
  for _, box in ipairs(boxes) do
    include(box.bounds.x, box.bounds.y)
    include(box.bounds.x + box.bounds.w, box.bounds.y + box.bounds.h)
  end
  for _, arrow in ipairs(arrows) do
    include(arrow.terminals.start.x, arrow.terminals.start.y)
    include(arrow.terminals["end"].x, arrow.terminals["end"].y)
  end
  if not minX then
    return nil
  end
  return { x = minX, y = minY, w = maxX - minX, h = maxY - minY }
end

local chooseUnitsPerColumn = function(extent, options)
  local unitsPerColumn = options.unitsPerColumn or M.DEFAULT_UNITS_PER_COLUMN
  if options.fitColumns then
    unitsPerColumn = extent.w / math.max(options.fitColumns, MIN_BOX_COLUMNS)
  end
  local widest = extent.w / MAX_BOARD_COLUMNS
  return math.max(unitsPerColumn, widest, MIN_UNITS_PER_COLUMN)
end

local makeScale = function(extent, unitsPerColumn)
  local unitsPerRow = unitsPerColumn * ROW_UNITS_PER_COLUMN_UNIT
  return {
    toColumn = function(x)
      return round((x - extent.x) / unitsPerColumn) + 1
    end,
    toRow = function(y)
      return round((y - extent.y) / unitsPerRow) + 1
    end,
    toColumns = function(width)
      return round(width / unitsPerColumn)
    end,
    toRows = function(height)
      return round(height / unitsPerRow)
    end,
  }
end

local toRect = function(scale, bounds)
  local left, top = scale.toColumn(bounds.x), scale.toRow(bounds.y)
  local columns = math.max(MIN_BOX_COLUMNS, scale.toColumns(bounds.w))
  local rows = math.max(MIN_BOX_ROWS, scale.toRows(bounds.h))
  return {
    left = left,
    right = left + columns - 1,
    top = top,
    bottom = top + rows - 1,
  }
end

local toTerminalRect = function(scale, rectsById, terminal)
  local rect = terminal.shapeId and rectsById[terminal.shapeId]
  if rect then
    return rect
  end
  local column, row = scale.toColumn(terminal.x), scale.toRow(terminal.y)
  return { left = column, right = column, top = row, bottom = row }
end

local getCenter = function(rect)
  return {
    column = math.floor((rect.left + rect.right) / 2),
    row = math.floor((rect.top + rect.bottom) / 2),
  }
end

local findCorners = function(from, to)
  local fromCenter, toCenter = getCenter(from), getCenter(to)
  local acrossColumns = function(firstColumn, lastColumn)
    local middleColumn = math.floor((firstColumn + lastColumn) / 2)
    return {
      { row = fromCenter.row, column = firstColumn },
      { row = fromCenter.row, column = middleColumn },
      { row = toCenter.row, column = middleColumn },
      { row = toCenter.row, column = lastColumn },
    }
  end
  local acrossRows = function(firstRow, lastRow)
    local middleRow = math.floor((firstRow + lastRow) / 2)
    return {
      { row = firstRow, column = fromCenter.column },
      { row = middleRow, column = fromCenter.column },
      { row = middleRow, column = toCenter.column },
      { row = lastRow, column = toCenter.column },
    }
  end

  if to.left > from.right + 1 then
    return acrossColumns(from.right + 1, to.left - 1), "right"
  end
  if to.right < from.left - 1 then
    return acrossColumns(from.left - 1, to.right + 1), "left"
  end
  if to.top > from.bottom + 1 then
    return acrossRows(from.bottom + 1, to.top - 1), "down"
  end
  if to.bottom < from.top - 1 then
    return acrossRows(from.top - 1, to.bottom + 1), "up"
  end
  return nil, nil
end

local step = function(from, to)
  local sign = function(difference)
    return difference > 0 and 1 or difference < 0 and -1 or 0
  end
  return sign(to.row - from.row), sign(to.column - from.column)
end

local walk = function(corners)
  local cells = { corners[1] }
  for index = 2, #corners do
    local current = cells[#cells]
    local rowStep, columnStep = step(current, corners[index])
    while
      current.row ~= corners[index].row
      or current.column ~= corners[index].column
    do
      current = {
        row = current.row + rowStep,
        column = current.column + columnStep,
      }
      table.insert(cells, current)
    end
  end
  return cells
end

local getDirection = function(from, to)
  if to.row > from.row then
    return "down"
  end
  if to.row < from.row then
    return "up"
  end
  return to.column > from.column and "right" or "left"
end

local toPathGlyphs = function(cells, directions)
  local glyphs = {}
  local directionIn = directions.first
  for index, cell in ipairs(cells) do
    local nextCell = cells[index + 1]
    local directionOut = nextCell and getDirection(cell, nextCell)
    if not directionOut then
      glyphs[index] = ARROWHEADS[directions.last]
    elseif directionIn == directionOut then
      glyphs[index] = STRAIGHTS[directionOut]
    else
      glyphs[index] = CORNERS[directionIn .. ">" .. directionOut]
    end
    directionIn = directionOut or directionIn
  end
  return glyphs
end

local putPathCell = function(grid, position, glyph, cell)
  local existing = getCell(grid, position.row, position.column)
  if existing and not existing.isArrow then
    return
  end
  local isCrossing = existing and PERPENDICULARS[glyph] == existing.glyph
  setCell(
    grid,
    position.row,
    position.column,
    vim.tbl_extend("force", cell, { glyph = isCrossing and CROSSING or glyph })
  )
end

local findLongestRun = function(grid, cells, item)
  local longest, current = {}, {}
  for _, position in ipairs(cells) do
    local cell = getCell(grid, position.row, position.column)
    local isOwnLine = cell
      and cell.item == item
      and cell.glyph == STRAIGHTS.right
    local previous = current[#current]
    if isOwnLine and previous and previous.row == position.row then
      table.insert(current, position)
    else
      current = isOwnLine and { position } or {}
    end
    if #current > #longest then
      longest = current
    end
  end
  return longest
end

local drawLabel = function(grid, cells, item, cell)
  local label = toCharacters(canvasOutline.toSingleLine(item.title))
  local run = findLongestRun(grid, cells, item)
  local labelWidth = getWidth(label)
  if labelWidth == 0 or #run < labelWidth + LABEL_PADDING_CELLS then
    return
  end
  local firstColumn = math.min(run[1].column, run[#run].column)
  drawCharacters(grid, {
    row = run[1].row,
    column = firstColumn + math.floor((#run - labelWidth) / 2),
  }, label, cell)
end

local isBlocked = function(grid, cells)
  for _, position in ipairs(cells) do
    local existing = getCell(grid, position.row, position.column)
    if existing and not existing.isArrow then
      return true
    end
  end
  return false
end

local findHighestRow = function(rects, firstColumn, lastColumn)
  local highest = math.huge
  for _, rect in pairs(rects) do
    if rect.left <= lastColumn and rect.right >= firstColumn then
      highest = math.min(highest, rect.top)
    end
  end
  return highest
end

local findLeftmostColumn = function(rects, firstRow, lastRow)
  local leftmost = math.huge
  for _, rect in pairs(rects) do
    if rect.top <= lastRow and rect.bottom >= firstRow then
      leftmost = math.min(leftmost, rect.left)
    end
  end
  return leftmost
end

local findDetourOver = function(grid, rectsById, from, to)
  local fromCenter, toCenter = getCenter(from), getCenter(to)
  local firstColumn = math.min(fromCenter.column, toCenter.column)
  local lastColumn = math.max(fromCenter.column, toCenter.column)
  local laneRow = findHighestRow(rectsById, firstColumn, lastColumn)
    - DETOUR_LANE_ROWS
    - grid.detourCount
  return {
    { row = from.top - 1, column = fromCenter.column },
    { row = laneRow, column = fromCenter.column },
    { row = laneRow, column = toCenter.column },
    { row = to.top - 1, column = toCenter.column },
  }, { first = "up", last = "down" }
end

local findDetourBeside = function(grid, rectsById, from, to)
  local fromCenter, toCenter = getCenter(from), getCenter(to)
  local firstRow = math.min(fromCenter.row, toCenter.row)
  local lastRow = math.max(fromCenter.row, toCenter.row)
  local laneColumn = findLeftmostColumn(rectsById, firstRow, lastRow)
    - DETOUR_LANE_COLUMNS * (grid.detourCount + 1)
  return {
    { row = fromCenter.row, column = from.left - 1 },
    { row = fromCenter.row, column = laneColumn },
    { row = toCenter.row, column = laneColumn },
    { row = toCenter.row, column = to.left - 1 },
  }, { first = "left", last = "right" }
end

local DETOURS = {
  right = findDetourOver,
  left = findDetourOver,
  down = findDetourBeside,
  up = findDetourBeside,
}

local findPath = function(grid, rectsById, from, to)
  local corners, direction = findCorners(from, to)
  if not corners then
    return nil, nil
  end
  local cells = walk(corners)
  if not isBlocked(grid, cells) then
    return cells, { first = direction, last = direction }
  end
  local directions
  corners, directions = DETOURS[direction](grid, rectsById, from, to)
  grid.detourCount = grid.detourCount + 1
  return walk(corners), directions
end

local drawArrow = function(grid, scale, rectsById, item)
  local from = toTerminalRect(scale, rectsById, item.terminals.start)
  local to = toTerminalRect(scale, rectsById, item.terminals["end"])
  local cells, directions = findPath(grid, rectsById, from, to)
  if not cells then
    return false
  end

  local cell = { item = item, color = getItemColor(item), isArrow = true }
  for index, glyph in ipairs(toPathGlyphs(cells, directions)) do
    putPathCell(grid, cells[index], glyph, cell)
  end
  drawLabel(grid, cells, item, cell)
  return true
end

local composeLine = function(cells, firstColumn, lastColumn)
  local parts = {}
  local runs = {}
  local byte = 0
  for column = firstColumn, lastColumn do
    local cell = cells[column] or { glyph = " " }
    local run = runs[#runs]
    local isSameRun = run and run.color == cell.color and run.colEnd == byte
    if cell.color and isSameRun then
      run.colEnd = byte + #cell.glyph
    elseif cell.color then
      table.insert(runs, {
        color = cell.color,
        colStart = byte,
        colEnd = byte + #cell.glyph,
      })
    end
    table.insert(parts, cell.glyph)
    byte = byte + #cell.glyph
  end
  return table.concat(parts), runs
end

local addGrid = function(rendering, grid)
  rendering.itemsByCell = rendering.itemsByCell or {}
  for row = grid.firstRow, grid.lastRow do
    local cells = grid.rows[row] or {}
    local lastColumn = grid.firstColumn - 1
    local items = {}
    for column, cell in pairs(cells) do
      lastColumn = math.max(lastColumn, column)
      items[column - grid.firstColumn + 1] = cell.item
    end
    local text, runs = composeLine(cells, grid.firstColumn, lastColumn)
    text = text:gsub("%s+$", "")
    table.insert(rendering.lines, text)
    for _, run in ipairs(runs) do
      run.line = #rendering.lines - 1
      run.colEnd = math.min(run.colEnd, #text)
      table.insert(rendering.highlights, run)
    end
    rendering.itemsByCell[#rendering.lines] = items
  end
end

---@param rendering CanvasRendering
---@param page CanvasPage
---@param options BoardOptions
---@return number?
function M.addBoard(rendering, page, options)
  local boxes, arrows = listBoxes(page), listArrows(page)
  local extent = getExtent(boxes, arrows)
  if not extent then
    return nil
  end

  local unitsPerColumn = chooseUnitsPerColumn(extent, options)
  local scale = makeScale(extent, unitsPerColumn)
  local grid = makeGrid()
  local rectsById = {}
  for _, box in ipairs(boxes) do
    rectsById[box.id] = toRect(scale, box.bounds)
    drawBox(grid, rectsById[box.id], box)
  end
  for _, arrow in ipairs(arrows) do
    drawArrow(grid, scale, rectsById, arrow)
  end
  addGrid(rendering, grid)
  return unitsPerColumn
end

return M
