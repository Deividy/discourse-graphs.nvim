if vim.g.loaded_discourse_graphs then
  return
end
vim.g.loaded_discourse_graphs = true

local COMMAND_NAMES = { "DiscourseGraphs", "DG" }
local AUGROUP_NAME = "DiscourseGraphs"
local MENU_PLUG_NAME = "<Plug>(DiscourseGraphs)"

local COMMAND_IDS = {
  "create-discourse-node",
  "convert-current-page-to-discourse-node",
  "bulk-identify-discourse-nodes",
  "open-node-search",
  "import-nodes-from-another-space",
  "refresh-imported-nodes",
  "export-dg-schema",
  "import-dg-schema",
  "toggle-discourse-context",
  "send-feedback",
  "open-discourse-graph-settings",
  "switch-to-tldraw-edit",
  "switch-to-tldraw-preview",
  "create-discourse-graph-canvas",
  "sync-discourse-nodes-to-supabase",
  "create-base-for-node-type",
  "publish-discourse-node",
  "convert-into",
  "turn-into-discourse-node",
  "convert-to-node",
  "modify-discourse-node",
  "create-node-from-tag",
  "insert-node-tag",
  "insert-node-link",
  "add-relation",
  "open-discourse-context-popover",
  "show-help-menu",
  "add-discourse-node-to-canvas",
  "add-discourse-relation-to-canvas",
  "open-canvas-visual-view",
  "open-graph-view",
  "export-json-ld",
}

local runCommand = function(commandOptions)
  require("discourse-graphs.commands.registerCommands").runCommand(
    commandOptions
  )
end

local complete = function(argLead, commandLine)
  return require("discourse-graphs.commands.registerCommands").complete(
    argLead,
    commandLine
  )
end

local toPlugName = function(id)
  return string.format("<Plug>(dg-%s)", id)
end

for _, name in ipairs(COMMAND_NAMES) do
  vim.api.nvim_create_user_command(name, runCommand, {
    nargs = "*",
    range = true,
    complete = complete,
    desc = "Discourse Graphs",
  })
end

vim.keymap.set("n", MENU_PLUG_NAME, "<Cmd>DiscourseGraphs<CR>", {
  desc = "Discourse Graphs",
})
vim.keymap.set("x", MENU_PLUG_NAME, ":DiscourseGraphs<CR>", {
  desc = "Discourse Graphs",
  silent = true,
})

for _, id in ipairs(COMMAND_IDS) do
  local command = string.format("DiscourseGraphs %s<CR>", id)
  vim.keymap.set("n", toPlugName(id), "<Cmd>" .. command, { desc = id })
  vim.keymap.set("x", toPlugName(id), ":" .. command, {
    desc = id,
    silent = true,
  })
end

local group = vim.api.nvim_create_augroup(AUGROUP_NAME, { clear = true })

local runGuarded = function(run)
  require("discourse-graphs.lib.errors").guard("Discourse Graphs", run)()
end

vim.api.nvim_create_autocmd("VimEnter", {
  group = group,
  callback = function()
    runGuarded(function()
      require("discourse-graphs").onVimEnter()
    end)
  end,
})

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = group,
  callback = function()
    if package.loaded["discourse-graphs"] then
      require("discourse-graphs").onVimLeave()
    end
  end,
})

vim.api.nvim_create_autocmd("FileType", {
  group = group,
  callback = function(event)
    runGuarded(function()
      require("discourse-graphs").attach(event.buf)
    end)
  end,
})
