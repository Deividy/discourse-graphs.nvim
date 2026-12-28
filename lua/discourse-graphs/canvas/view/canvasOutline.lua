local M = {}

local UNKNOWN_NODE_TYPE_NAME = "Unknown node type"
local UNBOUND_LABEL = "(unbound)"
local FILE_NOT_FOUND_SUFFIX = " (file not found)"
local EMPTY_PAGE_LABEL = "No shapes on this page"
local MAX_SUMMARY_CHARACTERS = 60
local ELLIPSIS = "…"
local GROUP_INDENT = "  "
local ITEM_INDENT = "    "

M.TITLE_GROUP = "DgCanvasTitle"
M.HEADING_GROUP = "DgCanvasHeading"
M.HINT_GROUP = "DgCanvasHint"

---@class CanvasHighlight
---@field line integer
---@field colStart integer
---@field colEnd integer
---@field group? string
---@field color? string

---@class CanvasRendering
---@field lines string[]
---@field highlights CanvasHighlight[]
---@field itemsByLine table<integer, CanvasItem>

---@class OutlineParams
---@field title string
---@field description CanvasDescription
---@field plugin DiscourseGraphPlugin

---@param text string
---@return string
function M.toSingleLine(text)
  return (text:gsub("%s+", " "))
end

---@param text string
---@param maxCharacters integer
---@return string
function M.truncate(text, maxCharacters)
  local line = M.toSingleLine(text)
  if vim.fn.strchars(line) <= maxCharacters then
    return line
  end
  return vim.fn.strcharpart(line, 0, maxCharacters - 1) .. ELLIPSIS
end

local pluralize = function(count, singular)
  return string.format("%d %s%s", count, singular, count == 1 and "" or "s")
end

---@param description CanvasDescription
---@return string
function M.summarize(description)
  local nodes, relations, others = 0, 0, 0
  for _, page in ipairs(description.pages) do
    nodes = nodes + #page.nodes
    relations = relations + #page.relations
    others = others + #page.others
  end
  return table.concat({
    pluralize(nodes, "node"),
    pluralize(relations, "relation"),
    pluralize(others, "other shape"),
  }, " · ")
end

---@param description CanvasDescription
---@param shapeId? string
---@return string
function M.getTerminalTitle(description, shapeId)
  local item = shapeId and description.itemsById[shapeId]
  if not item then
    return UNBOUND_LABEL
  end
  if item.title ~= "" then
    return M.truncate(item.title, MAX_SUMMARY_CHARACTERS)
  end
  return string.format("(%s)", item.type)
end

---@param description CanvasDescription
---@param item CanvasItem
---@return string
function M.formatRelation(description, item)
  local label = item.title ~= "" and M.toSingleLine(item.title)
    or (item.relationType and item.relationType.label)
    or item.type
  return string.format(
    "%s — %s → %s",
    M.getTerminalTitle(description, item.sourceId),
    label,
    M.getTerminalTitle(description, item.targetId)
  )
end

local formatArrow = function(description, item)
  local ends = string.format(
    "%s → %s",
    M.getTerminalTitle(description, item.sourceId),
    M.getTerminalTitle(description, item.targetId)
  )
  if item.title == "" then
    return string.format("%s: %s", item.type, ends)
  end
  local label = M.toSingleLine(item.title)
  return string.format("%s: %s (%s)", item.type, ends, label)
end

local formatOther = function(description, item)
  if item.terminals then
    return formatArrow(description, item)
  end
  return string.format(
    "%s: %s",
    item.type,
    M.truncate(item.title, MAX_SUMMARY_CHARACTERS)
  )
end

local isListedAlone = function(item)
  return item.title ~= "" or item.terminals ~= nil
end

---@param rendering CanvasRendering
---@param text string
---@param highlight? { group?: string, color?: string }
---@param item? CanvasItem
function M.addLine(rendering, text, highlight, item)
  table.insert(rendering.lines, text)
  if highlight then
    table.insert(rendering.highlights, {
      line = #rendering.lines - 1,
      colStart = 0,
      colEnd = #text,
      group = highlight.group,
      color = highlight.color,
    })
  end
  if item then
    rendering.itemsByLine[#rendering.lines] = item
  end
end

local sortByTitle = function(items)
  local sorted = vim.list_slice(items)
  table.sort(sorted, function(left, right)
    if left.title ~= right.title then
      return left.title < right.title
    end
    return left.id < right.id
  end)
  return sorted
end

local groupNodesByType = function(plugin, nodes)
  local groups = {}
  local groupsByTypeId = {}
  for _, nodeType in ipairs(plugin.settings.nodeTypes) do
    local group = { name = nodeType.name, color = nodeType.color, nodes = {} }
    groupsByTypeId[nodeType.id] = group
    table.insert(groups, group)
  end
  local unknown = { name = UNKNOWN_NODE_TYPE_NAME, nodes = {} }
  table.insert(groups, unknown)

  for _, node in ipairs(nodes) do
    local group = groupsByTypeId[node.nodeTypeId] or unknown
    table.insert(group.nodes, node)
  end
  return vim.tbl_filter(function(group)
    return #group.nodes > 0
  end, groups)
end

local addNodes = function(rendering, plugin, page)
  for _, group in ipairs(groupNodesByType(plugin, page.nodes)) do
    M.addLine(
      rendering,
      string.format("%s%s (%d)", GROUP_INDENT, group.name, #group.nodes),
      { color = group.color, group = M.HEADING_GROUP }
    )
    for _, node in ipairs(sortByTitle(group.nodes)) do
      local suffix = node.file and "" or FILE_NOT_FOUND_SUFFIX
      local title = M.toSingleLine(node.title)
      M.addLine(rendering, ITEM_INDENT .. title .. suffix, nil, node)
    end
  end
end

---@param rendering CanvasRendering
---@param description CanvasDescription
---@param page CanvasPage
function M.addRelations(rendering, description, page)
  if #page.relations == 0 then
    return
  end
  M.addLine(
    rendering,
    string.format("%sRelations (%d)", GROUP_INDENT, #page.relations),
    { group = M.HEADING_GROUP }
  )
  for _, relation in ipairs(page.relations) do
    local text = M.formatRelation(description, relation)
    M.addLine(rendering, ITEM_INDENT .. text, nil, relation)
  end
end

---@param rendering CanvasRendering
---@param description CanvasDescription
---@param page CanvasPage
function M.addOthers(rendering, description, page)
  if #page.others == 0 then
    return
  end
  M.addLine(
    rendering,
    string.format("%sOther shapes (%d)", GROUP_INDENT, #page.others),
    { group = M.HEADING_GROUP }
  )
  local countsByType = {}
  local countedTypes = {}
  for _, other in ipairs(page.others) do
    if isListedAlone(other) then
      local text = formatOther(description, other)
      M.addLine(rendering, ITEM_INDENT .. text, nil, other)
    else
      if not countsByType[other.type] then
        table.insert(countedTypes, other.type)
      end
      countsByType[other.type] = (countsByType[other.type] or 0) + 1
    end
  end
  table.sort(countedTypes)
  for _, shapeType in ipairs(countedTypes) do
    local text = string.format("%s × %d", shapeType, countsByType[shapeType])
    M.addLine(rendering, ITEM_INDENT .. text)
  end
end

---@param rendering CanvasRendering
---@param title string
---@param description CanvasDescription
function M.addHeader(rendering, title, description)
  M.addLine(rendering, title, { group = M.TITLE_GROUP })
  M.addLine(rendering, M.summarize(description), { group = M.HINT_GROUP })
end

---@param rendering CanvasRendering
---@param page CanvasPage
function M.addPageHeading(rendering, page)
  M.addLine(rendering, "")
  M.addLine(
    rendering,
    page.name ~= "" and page.name or page.id,
    { group = M.TITLE_GROUP }
  )
end

---@return CanvasRendering
function M.makeRendering()
  return { lines = {}, highlights = {}, itemsByLine = {} }
end

---@param params OutlineParams
---@return CanvasRendering
function M.render(params)
  local rendering = M.makeRendering()
  local description = params.description
  M.addHeader(rendering, params.title, description)
  for _, page in ipairs(description.pages) do
    M.addPageHeading(rendering, page)
    local isEmpty = #page.nodes + #page.relations + #page.others == 0
    if isEmpty then
      local text = GROUP_INDENT .. EMPTY_PAGE_LABEL
      M.addLine(rendering, text, { group = M.HINT_GROUP })
    end
    addNodes(rendering, params.plugin, page)
    M.addRelations(rendering, description, page)
    M.addOthers(rendering, description, page)
  end
  return rendering
end

return M
