local helpers = dofile("tests/helpers.lua")
local nodeTypeIdPropertyWidget =
  require("discourse-graphs.components.nodeTypeIdPropertyWidget")
local pluginRegistry = require("discourse-graphs.plugin")

local eq = MiniTest.expect.equality

local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs.properties")

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      require("discourse-graphs").setup({ attach = false })
    end,
    post_case = helpers.cleanup,
  },
})

local openNote = function(path)
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  return plugin, helpers.editFile(workspacePath .. "/" .. path)
end

local getMarks = function(bufnr)
  local marks =
    vim.api.nvim_buf_get_extmarks(bufnr, NAMESPACE, 0, -1, { details = true })
  return vim.tbl_map(function(mark)
    local details = mark[4]
    return {
      line = mark[2],
      lastLine = details.end_row,
      text = details.virt_text and details.virt_text[1][1] or nil,
      isHidden = details.conceal_lines ~= nil,
      concealed = details.conceal and { mark[3], details.end_col } or nil,
    }
  end, marks)
end

T["properties: keys are found with the lines of their values"] = function()
  eq(
    nodeTypeIdPropertyWidget.findProperties({
      "---",
      'nodeTypeId: "node_a"',
      "# a comment",
      "tags:",
      "  - one",
      "- two",
      "importedAssets:",
      "  hash: path",
      "---",
      "body: text",
    }),
    {
      { key = "nodeTypeId", value = "node_a", firstLine = 1, lastLine = 1 },
      { key = "tags", value = "", firstLine = 3, lastLine = 5 },
      { key = "importedAssets", value = "", firstLine = 6, lastLine = 7 },
    }
  )
end

T["properties: a note without a closed frontmatter block has none"] = function()
  eq(nodeTypeIdPropertyWidget.findProperties({ "nodeTypeId: x" }), {})
  eq(nodeTypeIdPropertyWidget.findProperties({ "---", "nodeTypeId: x" }), {})
  eq(nodeTypeIdPropertyWidget.findProperties({}), {})
end

T["properties: plugin keys are hidden whatever their letter case"] = function()
  local hidden = {
    "authorId",
    "importedAssets",
    "importedFromRid",
    "lastModified",
    "nodeInstanceId",
    "nodeTypeId",
    "NODETYPEID",
    "publishedToGroups",
    "relation_Ce9ZrK4tHg2VyNb7QhU1d",
    "rel_Df1XsL5uIh3WzOc8RiV2e",
  }
  for _, key in ipairs(hidden) do
    eq(nodeTypeIdPropertyWidget.isHiddenKey(key), true)
  end
  for _, key in ipairs({ "tags", "source", "supports", "tldr-dg" }) do
    eq(nodeTypeIdPropertyWidget.isHiddenKey(key), false)
  end
end

T["attach: the node type name is shown instead of the id"] = function()
  local plugin, bufnr = openNote(CLAIM_PATH)
  nodeTypeIdPropertyWidget.attach(plugin, bufnr)
  eq(getMarks(bufnr), {
    {
      line = 1,
      lastLine = 1,
      text = "Claim",
      isHidden = false,
      concealed = { 12, 38 },
    },
  })
  eq(vim.wo.conceallevel, 0)
end

T["attach: an unknown node type id or a plain note shows nothing"] = function()
  local plugin, bufnr = openNote(CLAIM_PATH)
  vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "nodeTypeId: node_gone" })
  nodeTypeIdPropertyWidget.attach(plugin, bufnr)
  eq(getMarks(bufnr), {})

  local plainPath = plugin.workspacePath .. "/Notes/Plain note.md"
  local plainBufnr = helpers.editFile(plainPath)
  nodeTypeIdPropertyWidget.attach(plugin, plainBufnr)
  eq(getMarks(plainBufnr), {})
end

T["attach: the name follows edits of the frontmatter"] = function()
  local plugin, bufnr = openNote(CLAIM_PATH)
  nodeTypeIdPropertyWidget.attach(plugin, bufnr)
  vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, {
    "extra: 1",
    "nodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri",
  })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
  local marks = getMarks(bufnr)
  eq(#marks, 1)
  eq({ marks[1].line, marks[1].text }, { 2, "Evidence" })
end

T["refresh: a renamed node type shows in every open note"] = function()
  local plugin, bufnr = openNote(CLAIM_PATH)
  nodeTypeIdPropertyWidget.attach(plugin, bufnr)
  vim.cmd.enew()
  plugin.settings.nodeTypes[2].name = "Assertion"
  nodeTypeIdPropertyWidget.updateFrontmatterStyles(plugin)
  eq(getMarks(bufnr)[1].text, "Assertion")
end

T["attach: plugin keys are concealed when settings hide ids"] = function()
  local plugin, bufnr = openNote(CLAIM_PATH)
  pluginRegistry.saveSettings(plugin, function(settings)
    settings.showIdsInFrontmatter = false
  end)
  nodeTypeIdPropertyWidget.attach(plugin, bufnr)
  eq(getMarks(bufnr), {
    { line = 1, lastLine = 1, isHidden = true },
    { line = 2, lastLine = 2, isHidden = true },
    { line = 5, lastLine = 6, isHidden = true },
  })
  eq(vim.wo.conceallevel, 0)
end

return T
