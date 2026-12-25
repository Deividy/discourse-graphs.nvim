local codeReferences = require("discourse-graphs.utils.codeReferences")
local collectGraph = require("discourse-graphs.utils.collectGraph").collectGraph
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local localeDate = require("discourse-graphs.utils.localeDate")
local picker = require("discourse-graphs.components.picker")
local pluginRegistry = require("discourse-graphs.plugin")
local scratchView = require("discourse-graphs.components.scratchView")

local M = {}

local FILETYPE = "discourse-graphs-base"
local BUFFER_NAME = "discourse-graphs://%s Nodes"
local ALL_NODE_TYPES = { name = "All" }
local HINT =
  "<CR> open  s sort  S reverse  f node type  g graph  R refresh  q close"
local MAX_TITLE_WIDTH = 60
local COLUMN_GAP = 2
local ELLIPSIS = "…"
local ASCENDING_MARK = " ↑"
local DESCENDING_MARK = " ↓"

local formatCode = function(node)
  local first = node.references[1]
  if not first then
    return ""
  end
  local location = codeReferences.formatLocation(first)
  local others = #node.references - 1
  return others > 0 and string.format("%s, +%d", location, others) or location
end

---@class BaseColumn
---@field label string
---@field isDescending? boolean
---@field getText fun(node: GraphNode): string
---@field getSortKey fun(node: GraphNode): string|integer

---@type BaseColumn[]
local COLUMNS = {
  {
    label = "Name",
    getText = function(node)
      return node.file.basename
    end,
    getSortKey = function(node)
      return jsString.toLowerCase(node.file.basename)
    end,
  },
  {
    label = "Type",
    getText = function(node)
      return string.format("%s %s", scratchView.SWATCH, node.nodeType.name)
    end,
    getSortKey = function(node)
      return jsString.toLowerCase(node.nodeType.name)
    end,
  },
  {
    label = "Relations",
    isDescending = true,
    getText = function(node)
      return tostring(node.relationCount)
    end,
    getSortKey = function(node)
      return node.relationCount
    end,
  },
  {
    label = "Modified",
    isDescending = true,
    getText = function(node)
      return localeDate.formatDate({ epochMs = node.modified })
    end,
    getSortKey = function(node)
      return node.modified
    end,
  },
  { label = "Code", getText = formatCode, getSortKey = formatCode },
}

local truncate = function(text)
  if vim.fn.strdisplaywidth(text) <= MAX_TITLE_WIDTH then
    return text
  end
  return vim.fn.strcharpart(text, 0, MAX_TITLE_WIDTH - 1) .. ELLIPSIS
end

local sortNodes = function(nodes, state)
  local getSortKey = COLUMNS[state.sortIndex].getSortKey
  table.sort(nodes, function(left, right)
    local leftKey, rightKey = getSortKey(left), getSortKey(right)
    if leftKey == rightKey then
      return left.file.path < right.file.path
    end
    if state.isDescending then
      return leftKey > rightKey
    end
    return leftKey < rightKey
  end)
end

local getHeaderLabels = function(state)
  local labels = {}
  for index, column in ipairs(COLUMNS) do
    local mark = state.isDescending and DESCENDING_MARK or ASCENDING_MARK
    labels[index] = column.label .. (index == state.sortIndex and mark or "")
  end
  return labels
end

local measure = function(cellRows)
  local widths = {}
  for _, cells in ipairs(cellRows) do
    for index, cell in ipairs(cells) do
      widths[index] = math.max(widths[index] or 0, vim.fn.strdisplaywidth(cell))
    end
  end
  return widths
end

local joinCells = function(cells, widths)
  local parts = {}
  for index, cell in ipairs(cells) do
    local isLast = index == #cells
    parts[index] = isLast and cell
      or scratchView.pad(cell, widths[index] + COLUMN_GAP)
  end
  return (table.concat(parts):gsub("%s+$", ""))
end

local listNodes = function(state)
  local nodeTypeId = state.nodeType.id
  local nodes = vim.tbl_filter(function(node)
    return nodeTypeId == nil or node.nodeType.id == nodeTypeId
  end, collectGraph(state.plugin).nodes)
  sortNodes(nodes, state)
  return nodes
end

local getRows = function(state)
  state.plugin = pluginRegistry.getPlugin(state.plugin.workspacePath)
    or state.plugin
  local nodes = listNodes(state)
  local cellRows = { getHeaderLabels(state) }
  for _, node in ipairs(nodes) do
    table.insert(
      cellRows,
      vim.tbl_map(function(column)
        return truncate(column.getText(node))
      end, COLUMNS)
    )
  end
  local widths = measure(cellRows)

  local rows = {
    {
      text = string.format("%s Nodes  (%d)", state.nodeType.name, #nodes),
      highlight = scratchView.HIGHLIGHTS.title,
    },
    { text = HINT, highlight = scratchView.HIGHLIGHTS.muted },
    { text = "" },
    {
      text = joinCells(cellRows[1], widths),
      highlight = scratchView.HIGHLIGHTS.heading,
    },
  }
  for index, node in ipairs(nodes) do
    local text = joinCells(cellRows[index + 1], widths)
    table.insert(rows, {
      text = text,
      marks = scratchView.markSwatch(text, node.nodeType.color or ""),
      data = { file = node.file },
    })
  end
  if #nodes == 0 then
    table.insert(rows, {
      text = "No nodes yet. :DG create-discourse-node creates one",
      highlight = scratchView.HIGHLIGHTS.muted,
    })
  end
  return rows
end

---@param plugin DiscourseGraphPlugin
---@param onSelect fun(nodeType: DiscourseNode)
function M.selectNodeType(plugin, onSelect)
  local options = vim.list_extend({ ALL_NODE_TYPES }, plugin.settings.nodeTypes)
  picker.select(options, {
    prompt = "Base view",
    formatItem = function(nodeType)
      return nodeType.id and nodeType.name or "All node types"
    end,
  }, function(nodeType)
    if nodeType then
      onSelect(nodeType)
    end
  end)
end

---@param plugin DiscourseGraphPlugin
---@param nodeType DiscourseNode
function M.createBaseForNodeType(plugin, nodeType)
  local state = {
    plugin = plugin,
    nodeType = nodeType,
    sortIndex = 1,
    isDescending = false,
  }
  local view
  view = scratchView.open({
    name = BUFFER_NAME:format(nodeType.name),
    filetype = FILETYPE,
    render = function()
      return getRows(state)
    end,
    mappings = {
      ["<CR>"] = {
        desc = "Open node",
        callback = function(row)
          if row and row.data then
            vim.cmd.tabedit(vim.fn.fnameescape(row.data.file.absolutePath))
          end
        end,
      },
      s = {
        desc = "Sort by the next column",
        callback = function()
          state.sortIndex = state.sortIndex % #COLUMNS + 1
          state.isDescending = COLUMNS[state.sortIndex].isDescending == true
          view.render()
        end,
      },
      S = {
        desc = "Reverse the order",
        callback = function()
          state.isDescending = not state.isDescending
          view.render()
        end,
      },
      f = {
        desc = "Choose the node type",
        callback = function()
          M.selectNodeType(state.plugin, function(selected)
            state.nodeType = selected
            view.render()
          end)
        end,
      },
      g = {
        desc = "Open graph view",
        callback = function()
          lazyRequire.need("components.graphView").open(state.plugin)
        end,
      },
      R = {
        desc = "Refresh",
        callback = function()
          view.render()
        end,
      },
      q = {
        desc = "Close",
        callback = function()
          view.close()
        end,
      },
    },
  })
end

return M
