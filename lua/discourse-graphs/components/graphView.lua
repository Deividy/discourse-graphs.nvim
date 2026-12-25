local canvasHtml = require("discourse-graphs.components.canvas.canvasHtml")
local codeReferences = require("discourse-graphs.utils.codeReferences")
local collectGraph = require("discourse-graphs.utils.collectGraph").collectGraph
local errors = require("discourse-graphs.utils.errors")
local notice = require("discourse-graphs.utils.notice").notice
local splitFrontmatter =
  require("discourse-graphs.utils.splitFrontmatter").splitFrontmatter
local toPaletteColor = require(
  "discourse-graphs.components.canvas.utils.relationTypeUtils"
).toPaletteColor
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local ASSET_PATH = "assets/graphView.%s"
local NO_NODES = "No discourse nodes yet"

---@type table<string, string>
local pathsByWorkspacePath = {}

local readAsset = function(extension)
  local name = ASSET_PATH:format(extension)
  local path = vim.api.nvim_get_runtime_file(name, false)[1]
  local content = path and workspace.read(path)
  if not content then
    error(errors.new("fileNotFound", name .. " is missing"), 0)
  end
  return content
end

local toPageData = function(graph)
  local indexesByNode, nodes = {}, {}
  for index, node in ipairs(graph.nodes) do
    indexesByNode[node] = index - 1
    local content = workspace.read(node.file) or ""
    nodes[index] = {
      title = node.file.basename,
      type = node.nodeType.name,
      color = canvasHtml.toHexColor(node.nodeType.color),
      body = vim.trim(splitFrontmatter(content).body),
      code = vim.tbl_map(codeReferences.formatLocation, node.references),
    }
  end
  local relations = vim.tbl_map(function(relation)
    return {
      source = indexesByNode[relation.source],
      destination = indexesByNode[relation.destination],
      label = relation.relationType.label,
      complement = relation.relationType.complement,
      color = toPaletteColor(relation.relationType.color),
      isTentative = relation.isTentative,
    }
  end, graph.relations)
  return { nodes = nodes, relations = relations }
end

---@param title string
---@param graph DiscourseGraph
---@return string
function M.render(title, graph)
  local script = readAsset("js")
  local data = vim.json.encode(toPageData(graph)):gsub("<", "\\u003c")
  local safeTitle = canvasHtml.escapeHtml(title)
  return table.concat({
    "<!DOCTYPE html>",
    '<html lang="en">',
    "<head>",
    '<meta charset="utf-8" />',
    string.format(
      '<meta http-equiv="Content-Security-Policy" content="%s" />',
      canvasHtml.makePolicy(script)
    ),
    '<meta name="viewport" content="width=device-width, initial-scale=1" />',
    string.format("<title>%s</title>", safeTitle),
    string.format("<style>%s</style>", readAsset("css")),
    "</head>",
    "<body>",
    "<header>",
    string.format("<h1>%s</h1>", safeTitle),
    '<input id="search" type="search" placeholder="Search nodes" aria-label="Search nodes" />',
    '<div id="types" role="group" aria-label="Node types"></div>',
    '<button id="reset" type="button">Fit to window</button>',
    "</header>",
    "<main>",
    '<svg id="graph" role="group" aria-label="Discourse graph"></svg>',
    '<aside id="details" aria-live="polite"></aside>',
    "</main>",
    string.format(
      '<script id="data" type="application/json">%s</script>',
      data
    ),
    string.format("<script>%s</script>", script),
    "</body>",
    "</html>",
    "",
  }, "\n")
end

---@param plugin DiscourseGraphPlugin
---@param graph DiscourseGraph
---@return string
function M.write(plugin, graph)
  local workspacePath = plugin.workspacePath
  local path = pathsByWorkspacePath[workspacePath]
    or vim.fn.tempname() .. "-graph.html"
  local handle, openError = io.open(path, "wb")
  if not handle then
    error(errors.new("unreadable", tostring(openError)), 0)
  end
  handle:write(M.render(vim.fs.basename(workspacePath), graph))
  handle:close()
  pathsByWorkspacePath[workspacePath] = path
  return path
end

---@param plugin DiscourseGraphPlugin
function M.open(plugin)
  local graph = collectGraph(plugin)
  if #graph.nodes == 0 then
    notice(NO_NODES, INFO_NOTICE_MS)
    return
  end
  local _, openError = vim.ui.open(M.write(plugin, graph))
  if openError then
    notice(openError, ERROR_NOTICE_MS, vim.log.levels.ERROR)
  end
end

return M
