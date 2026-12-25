local helpers = dofile("tests/helpers.lua")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local LAST_CHECK = "Sync backend"
local REPORT_TIMEOUT_MS = 5000

local hasText = function(report, text)
  return report:find(text, 1, true) ~= nil
end

local readReport = function()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

local checkHealth = function(path)
  helpers.editFile(path)
  vim.cmd("checkhealth discourse-graphs")
  vim.wait(REPORT_TIMEOUT_MS, function()
    return hasText(readReport(), LAST_CHECK)
  end)
  local report = readReport()
  vim.cmd("silent! bwipeout!")
  return report
end

T["health: a good workspace is all ok"] = function()
  local workspacePath = helpers.makeWorkspace()
  local report = checkHealth(workspacePath .. "/Notes/Plain note.md")
  eq(hasText(report, "Notes folder: " .. workspacePath), true)
  eq(hasText(report, "data.json parses: 5 node types, 4 relation types"), true)
  eq(hasText(report, "relations.json parses: version 1, 5 relations"), true)
  eq(hasText(report, "vim.ui.select is used"), true)
  eq(hasText(report, "Sync backend is not configured"), true)
  eq(hasText(report, "ERROR"), false)
end

T["health: malformed files are errors that name the file"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(workspace.getDataFilePath(workspacePath), "{ not json")
  helpers.writeFile(
    workspace.getRelationsFilePath(workspacePath),
    '{"version": "1"}'
  )
  local report = checkHealth(workspacePath .. "/Notes/Plain note.md")
  eq(hasText(report, "ERROR data.json: Unexpected token n"), true)
  eq(hasText(report, "ERROR relations.json does not have version"), true)
end

T["health: a new folder is fine"] = function()
  local folder = helpers.makeTemporaryFolder()
  local report = checkHealth(folder .. "/note.md")
  eq(hasText(report, "data.json does not exist yet"), true)
  eq(hasText(report, "Neovim 0."), true)
end

T["health: a configured backend is reported"] = function()
  require("discourse-graphs").setup({
    supabaseUrl = "http://127.0.0.1:54321",
    supabasePublishableKey = "local-publishable-key",
    nextApiRoot = "http://127.0.0.1:3000/api",
  })
  local report = checkHealth(helpers.makeWorkspace() .. "/Notes/Plain note.md")
  eq(hasText(report, "Sync backend is configured"), true)
end

return T
