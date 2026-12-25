local helpers = dofile("tests/helpers.lua")
local baseForNodeType = require("discourse-graphs.utils.baseForNodeType")
local collectGraph = require("discourse-graphs.utils.collectGraph").collectGraph
local graphView = require("discourse-graphs.components.graphView")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local FIRST_NODE_LINE = 5

local open = function(nodeTypeName)
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  helpers.editFile(workspacePath .. "/" .. CLAIM_PATH)
  local selected = { name = "All" }
  for _, nodeType in ipairs(plugin.settings.nodeTypes) do
    if nodeType.name == nodeTypeName then
      selected = nodeType
    end
  end
  baseForNodeType.createBaseForNodeType(plugin, selected)
  return plugin
end

local readRows = function()
  return vim.list_slice(helpers.getLines(), FIRST_NODE_LINE)
end

local readNames = function()
  return vim.tbl_map(function(line)
    return vim.trim(line:match("^(.-)%s+●"))
  end, readRows())
end

T["graph: nodes come with their relations in both directions"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local graph = collectGraph(plugin)
  eq(#graph.nodes >= 3, true)
  eq(#graph.relations > 0, true)
  local total = 0
  for _, node in ipairs(graph.nodes) do
    total = total + node.relationCount
  end
  eq(total, 2 * #graph.relations)
end

T["graph: a damaged relations file is an error"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  helpers.writeFile(
    workspacePath .. "/.discourse-graphs/relations.json",
    "<<<<<<< HEAD\n{}"
  )
  eq(pcall(collectGraph, plugin), false)
end

T["base: a view lists the nodes of its type"] = function()
  open("Claim")
  local names = readNames()
  eq(#names > 0, true)
  for _, line in ipairs(readRows()) do
    eq(line:find("● Claim", 1, true) ~= nil, true)
  end
  eq(vim.list_contains(names, "CLM - Swallows can carry coconuts"), true)
end

T["base: columns line up, sorting and reversing reorder the rows"] = function()
  open()
  local column
  for _, line in ipairs(readRows()) do
    local first = vim.fn.strdisplaywidth(line:match("^(.-)●"))
    column = column or first
    eq(first, column)
  end
  local names = readNames()
  helpers.press("S")
  local reversed = {}
  for index = #names, 1, -1 do
    table.insert(reversed, names[index])
  end
  eq(readNames(), reversed)
  helpers.press("s")
  eq(helpers.getLines()[4]:find("Type ↑", 1, true) ~= nil, true)
end

T["base: the node type can be changed and Enter opens the node"] = function()
  open("Question")
  helpers.answerSelectWith({ "Claim" })
  helpers.press("f")
  eq(vim.startswith(helpers.getLines()[1], "Claim Nodes"), true)
  helpers.gotoLine("CLM - Swallows")
  helpers.press("<CR>")
  eq(vim.endswith(vim.api.nvim_buf_get_name(0), CLAIM_PATH), true)
end

T["graph view: note text cannot leave the data of the page"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local content = helpers.readFile(workspacePath .. "/" .. CLAIM_PATH)
  helpers.writeFile(
    workspacePath .. "/" .. CLAIM_PATH,
    content .. "\n</script><script>alert(1)</script>\n"
  )
  local html = graphView.render("<b>", collectGraph(plugin))
  local _, scripts = html:gsub("<script", "")
  eq(scripts, 2)
  eq(html:find("<title>&lt;b&gt;</title>", 1, true) ~= nil, true)
  local json = html:match('type="application/json">(.-)</script>')
  local data = vim.json.decode(json)
  local bodies = vim.tbl_map(function(node)
    return node.body
  end, data.nodes)
  eq(
    table.concat(bodies):find("<script>alert(1)</script>", 1, true) ~= nil,
    true
  )
end

T["graph view: an empty project says so and opens nothing"] = function()
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  local notices = helpers.captureNotices(function()
    graphView.open(plugin)
  end)
  eq(notices, { "No discourse nodes yet" })
end

return T
