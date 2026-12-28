local ModifyNodeModal = require("discourse-graphs.nodes.ModifyNodeModal")
local picker = require("discourse-graphs.ui.picker")
local registerCommands = require("discourse-graphs.commands.registerCommands")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

---@class InlineNodeTypePickerOptions
---@field editor Editor
---@field nodeTypes DiscourseNode[]
---@field plugin DiscourseGraphPlugin
---@field selectedText string

local selectItem = function(options, item)
  local plugin, editor = options.plugin, options.editor
  ModifyNodeModal.open({
    nodeTypes = plugin.settings.nodeTypes,
    plugin = plugin,
    initialTitle = options.selectedText,
    initialNodeType = item,
    currentFile = workspace.getActiveFile(plugin, editor.bufnr),
    onSubmit = registerCommands.createModifyNodeModalSubmitHandler(
      plugin,
      editor
    ),
  })
end

---@param options InlineNodeTypePickerOptions
function M.open(options)
  local items = vim.tbl_filter(function(nodeType)
    return type(nodeType.name) == "string" and nodeType.name ~= ""
  end, options.nodeTypes)
  if #items == 0 then
    vim.lsp.util.open_floating_preview(
      { "No node types available" },
      "",
      { border = "rounded", focusable = false }
    )
    return
  end

  picker.select(items, {
    prompt = "Turn into discourse node",
    formatItem = function(nodeType)
      return nodeType.name
    end,
  }, function(item)
    if item then
      selectItem(options, item)
    end
  end)
end

return M
