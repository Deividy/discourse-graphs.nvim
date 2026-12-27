local helpers = dofile("tests/helpers.lua")
local DiscourseContextView =
  require("discourse-graphs.components.DiscourseContextView")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local json = require("discourse-graphs.utils.json")
local registerCommands = require("discourse-graphs.utils.registerCommands")
local relationsStore = require("discourse-graphs.utils.relationsStore")

local eq = MiniTest.expect.equality

local VIEW_FILETYPE = "discourse-context-view"
local IMPORT_MODULE = "discourse-graphs.utils.importNodes"
local PUBLISH_MODULE = "discourse-graphs.components.PublishGroupDropdown"
local STAND_IN_MODULES = { IMPORT_MODULE, PUBLISH_MODULE }
local originalModules = {}
for _, name in ipairs(STAND_IN_MODULES) do
  originalModules[name] = package.loaded[name] or false
end

local findViewWindow = function()
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    local bufnr = vim.api.nvim_win_get_buf(winid)
    if vim.bo[bufnr].filetype == VIEW_FILETYPE then
      return winid, bufnr
    end
  end
  return nil, nil
end

local restore = function()
  local winid = findViewWindow()
  if winid then
    vim.api.nvim_win_close(winid, true)
  end
  vim.cmd("silent! only")
  for name, module in pairs(originalModules) do
    package.loaded[name] = module or nil
  end
  helpers.cleanup()
  vim.wait(20)
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local CLAIM_PATH = "/DiscourseGraph/CLM - Swallows can carry coconuts.md"
local QUESTION_PATH =
  "/DiscourseGraph/QUE - What is the airspeed of an unladen swallow.md"
local IMPORTED_PATH = "/import/Other Vault/CLM - Imported claim.md"
local PLAIN_PATH = "/Notes/Plain note.md"
local TENTATIVE_RELATION_ID = "019d7380-2a3b-7c4d-8e5f-1b2c3d4e5f60"
local INFORMS_RELATION_ID = "019d7372-cae5-7f83-a4dd-9394fac7757a"
local CLAIM_LINES = {
  "Discourse context",
  "",
  "● Claim",
  "[Create Base view for Claim nodes]",
  "",
  "Relationships",
  "",
  "Current Relationships",
  "→ informs",
  "    QUE - What is the airspeed of an unladen swallow  ×",
  "← is supported by",
  "    @python1975Grail  ×",
  "→ consistent with",
  "    @python1975Grail  ×",
  "",
  "Hide (1) tentative relation",
  "← is supported by",
  "    CLM - Imported claim  (Relation by Ada, imported from space Workspace a1b2c3d4...)  ✓",
  "",
  "[Add a new relation]",
}

local openView = function(workspacePath, path)
  if path then
    helpers.editFile(workspacePath .. path)
  end
  local plugin = helpers.getPlugin(workspacePath)
  DiscourseContextView.toggleDiscourseContextView(plugin)
  return plugin
end

local readView = function()
  local _, bufnr = findViewWindow()
  return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
end

local pressOnLine = function(line, key)
  local winid = findViewWindow()
  vim.api.nvim_set_current_win(winid)
  vim.api.nvim_win_set_cursor(winid, { line, 0 })
  vim.cmd.normal(vim.api.nvim_replace_termcodes(key, true, false, true))
end

local readRelations = function(workspacePath)
  local content =
    helpers.readFile(workspacePath .. "/.discourse-graphs/relations.json")
  return assert(json.decode(content)).relations
end

T["context view: toggling opens a side window on the right"] = function()
  local workspacePath = helpers.makeWorkspace()
  local fileWindow = vim.api.nvim_get_current_win()
  openView(workspacePath, CLAIM_PATH)
  local winid, bufnr = findViewWindow()
  eq(vim.api.nvim_win_get_width(winid), 40)
  eq(vim.fn.win_screenpos(winid)[2] > vim.fn.win_screenpos(fileWindow)[2], true)
  local name = vim.fs.basename(vim.api.nvim_buf_get_name(bufnr))
  eq(name, "discourse-context-view")
  eq(vim.bo[bufnr].modifiable, false)
  eq(vim.api.nvim_get_current_win(), fileWindow)
end

T["context view: the side and width come from the config"] = function()
  local workspacePath = helpers.makeWorkspace()
  require("discourse-graphs").setup({
    discourseContextView = { side = "left", width = 30 },
  })
  local fileWindow = vim.api.nvim_get_current_win()
  openView(workspacePath, CLAIM_PATH)
  local winid = findViewWindow()
  eq(vim.api.nvim_win_get_width(winid), 30)
  eq(vim.fn.win_screenpos(winid)[2] < vim.fn.win_screenpos(fileWindow)[2], true)
end

T["context view: toggling again closes it"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = openView(workspacePath, CLAIM_PATH)
  DiscourseContextView.toggleDiscourseContextView(plugin)
  eq(findViewWindow(), nil)
  eq(#vim.api.nvim_list_wins(), 1)
end

T["context view: the command toggles it"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.editFile(workspacePath .. CLAIM_PATH)
  registerCommands.runCommand({ args = "toggle-discourse-context", range = 0 })
  eq(readView(), CLAIM_LINES)
end

T["context view: a node shows its type and its relationships"] = function()
  local workspacePath = helpers.makeWorkspace()
  openView(workspacePath, CLAIM_PATH)
  eq(readView(), CLAIM_LINES)
end

T["context view: an imported node shows view only and its dates"] = function()
  local workspacePath = helpers.makeWorkspace()
  local importedPath = workspacePath .. IMPORTED_PATH
  vim.uv.fs_utime(importedPath, 1785079800, 1785079800)
  openView(workspacePath, IMPORTED_PATH)
  local lines = readView()
  eq(vim.list_slice(lines, 1, 6), {
    "Discourse context",
    "",
    "● Claim",
    "[Create Base view for Claim nodes]",
    "[🔄 Refresh]",
    "View only  Imported from Workspace a1b2c3d4.... By Ada. Direct edits will be overwritten when refreshed.",
  })
  eq(lines[7]:match("^Created in source: %a+ %d+, %d+$") ~= nil, true)
  eq(
    lines[8],
    "Last modified in source: "
      .. os.date("%b ", 1775759000)
      .. tonumber(os.date("%d", 1775759000))
      .. ", 2026"
  )
  eq(vim.list_slice(lines, 9), {
    "",
    "Relationships",
    "",
    "Hide (1) tentative relation",
    "→ supports",
    "    CLM - Swallows can carry coconuts  (Relation by Ada, imported from space Workspace a1b2c3d4...)  ✓",
    "",
    "[Add a new relation]",
  })
end

T["context view: without a file it says no file is open"] = function()
  local workspacePath = helpers.makeWorkspace()
  vim.cmd.cd(vim.fn.fnameescape(workspacePath))
  openView(workspacePath, nil)
  eq(readView(), { "Discourse context", "", "No file is open" })
  vim.cmd.cd(vim.fn.fnameescape(helpers.ROOT))
end

T["context view: each empty state has upstream's message"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    workspacePath .. "/Notes/Unknown type.md",
    "---\nnodeTypeId: node_gone\n---\n"
  )
  helpers.writeFile(workspacePath .. "/Notes/data.txt", "plain\n")
  openView(workspacePath, PLAIN_PATH)
  eq(readView()[3], "Not a discourse node (no nodeTypeId)")
  helpers.editFile(workspacePath .. "/Notes/No frontmatter.md")
  eq(readView()[3], "No discourse node data found")
  helpers.editFile(workspacePath .. "/Notes/Unknown type.md")
  eq(readView()[3], "Unknown node type: node_gone")
  helpers.editFile(workspacePath .. "/Notes/data.txt")
  eq(readView()[3], "No discourse nodes reference this file")
end

T["context view: it follows the current file"] = function()
  local workspacePath = helpers.makeWorkspace()
  openView(workspacePath, CLAIM_PATH)
  helpers.editFile(workspacePath .. QUESTION_PATH)
  eq(vim.list_slice(readView(), 3, 10), {
    "● Question",
    "[Create Base view for Question nodes]",
    "",
    "Relationships",
    "",
    "Current Relationships",
    "← is informed by",
    "    CLM - Swallows can carry coconuts  ×",
  })
end

T["context view: a file outside the workspace empties the view"] = function()
  openView(helpers.makeWorkspace(), CLAIM_PATH)
  local outside = helpers.makeTemporaryFolder() .. "/outside.md"
  helpers.writeFile(outside, "outside")
  helpers.editFile(outside)
  eq(readView()[3], "No file is open")
end

T["context view: writing a note does not re-render the view"] = function()
  local workspacePath = helpers.makeWorkspace()
  openView(workspacePath, PLAIN_PATH)
  helpers.writeFile(
    workspacePath .. PLAIN_PATH,
    '---\nnodeTypeId: "node_gone"\n---\n'
  )
  local before = readView()
  vim.api.nvim_exec_autocmds("BufWritePost", {})
  eq(readView(), before)
end

T["context view: enter on a row opens the node in the file window"] = function()
  local workspacePath = helpers.makeWorkspace()
  local fileWindow = vim.api.nvim_get_current_win()
  openView(workspacePath, CLAIM_PATH)
  pressOnLine(12, "<CR>")
  eq(vim.api.nvim_get_current_win(), fileWindow)
  eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), "@python1975Grail.md")
  eq(readView()[3], "● Source")
end

T["context view: x on a row deletes the relationship"] = function()
  local workspacePath = helpers.makeWorkspace()
  openView(workspacePath, CLAIM_PATH)
  local notices = helpers.captureNotices(function()
    pressOnLine(10, "x")
  end)
  eq(notices, {
    "Successfully removed informs with QUE - What is the airspeed of an unladen swallow",
  })
  eq(readRelations(workspacePath)[INFORMS_RELATION_ID], nil)
  eq(vim.list_slice(readView(), 8, 10), {
    "Current Relationships",
    "← is supported by",
    "    @python1975Grail  ×",
  })
end

T["context view: x does nothing on a tentative row or a heading"] = function()
  local workspacePath = helpers.makeWorkspace()
  local before =
    helpers.readFile(workspacePath .. "/.discourse-graphs/relations.json")
  openView(workspacePath, CLAIM_PATH)
  pressOnLine(18, "x")
  pressOnLine(9, "x")
  pressOnLine(1, "a")
  eq(
    helpers.readFile(workspacePath .. "/.discourse-graphs/relations.json"),
    before
  )
end

T["context view: a on a tentative row accepts the relationship"] = function()
  local workspacePath = helpers.makeWorkspace()
  openView(workspacePath, CLAIM_PATH)
  pressOnLine(18, "a")
  eq(readRelations(workspacePath)[TENTATIVE_RELATION_ID].tentative, true)
  eq(vim.list_slice(readView(), 11, 17), {
    "← is supported by",
    "    @python1975Grail  ×",
    "    CLM - Imported claim  (Relation by Ada, imported from space Workspace a1b2c3d4...)  ×",
    "→ consistent with",
    "    @python1975Grail  ×",
    "",
    "[Add a new relation]",
  })
end

T["context view: t hides and shows the tentative relations"] = function()
  local workspacePath = helpers.makeWorkspace()
  openView(workspacePath, CLAIM_PATH)
  pressOnLine(1, "t")
  eq(vim.list_slice(readView(), 16), {
    "Show (1) tentative relation",
    "",
    "[Add a new relation]",
  })
  pressOnLine(16, "<CR>")
  eq(readView(), CLAIM_LINES)
end

T["context view: n starts the add relation flow"] = function()
  local workspacePath = helpers.makeWorkspace()
  local prompts = {}
  vim.ui.select = function(_, options, onChoice)
    table.insert(prompts, options.prompt)
    onChoice(nil, nil)
  end
  openView(workspacePath, CLAIM_PATH)
  pressOnLine(1, "n")
  pressOnLine(20, "<CR>")
  eq(prompts, {
    "Relationship Type: Select relation type",
    "Relationship Type: Select relation type",
  })
end

T["context view: a relation added elsewhere re-renders the view"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = openView(workspacePath, QUESTION_PATH)
  relationsStore.addRelationNoCheck(plugin, {
    type = "relation_Bd3WnY8sJf1UxMv6PgT5c",
    source = "019d7372-cae0-7c15-8f3e-5b2d9a40c7e1",
    destination = "019d7372-cabd-7711-9949-64e7118e47ba",
  })
  eq(vim.list_slice(readView(), 11, 12), {
    "← is opposed by",
    "    @python1975Grail  ×",
  })
end

T["context view: r refreshes an imported node from its source"] = function()
  local workspacePath = helpers.makeWorkspace()
  local finish
  package.loaded[IMPORT_MODULE] = {
    refreshImportedFile = function(params, callback)
      eq(params.file.path, "import/Other Vault/CLM - Imported claim.md")
      finish = callback
    end,
  }
  openView(workspacePath, IMPORTED_PATH)
  pressOnLine(1, "r")
  eq(readView()[5], "[Refreshing...]")
  local notices = helpers.captureNotices(function()
    finish(nil, { success = true })
  end)
  eq(notices, { "File refreshed successfully" })
  eq(readView()[5], "[🔄 Refresh]")
end

T["context view: a failed refresh shows upstream's notices"] = function()
  local workspacePath = helpers.makeWorkspace()
  local answers = {
    { nil, { success = false, error = "Could not get the space Id" } },
    { nil, { success = false } },
    { errors.new("network", "offline"), nil },
  }
  package.loaded[IMPORT_MODULE] = {
    refreshImportedFile = function(_, callback)
      callback(unpack(table.remove(answers, 1), 1, 2))
    end,
  }
  openView(workspacePath, IMPORTED_PATH)
  local notices = helpers.captureNotices(function()
    pressOnLine(1, "r")
    pressOnLine(1, "r")
    pressOnLine(1, "r")
  end)
  eq(notices, {
    "Failed to refresh file: Could not get the space Id",
    "Failed to refresh file: Unknown error",
    "Refresh failed: offline",
  })
end

T["context view: r does nothing on a local node"] = function()
  local workspacePath = helpers.makeWorkspace()
  local calls = 0
  package.loaded[IMPORT_MODULE] = {
    refreshImportedFile = function()
      calls = calls + 1
    end,
  }
  openView(workspacePath, CLAIM_PATH)
  pressOnLine(1, "r")
  eq(calls, 0)
end

T["context view: with sync mode on a local node can be published"] = function()
  local workspacePath = helpers.makeWorkspace()
  local published
  package.loaded[PUBLISH_MODULE] = {
    open = function(params)
      published = params.file.basename
    end,
  }
  helpers.editFile(workspacePath .. CLAIM_PATH)
  local plugin = helpers.getPlugin(workspacePath)
  plugin.settings.syncModeEnabled = true
  DiscourseContextView.toggleDiscourseContextView(plugin)
  eq(readView()[5], "[Publish]")
  pressOnLine(1, "p")
  eq(published, "CLM - Swallows can carry coconuts")
end

T["context view: a published node shows its number of groups"] = function()
  local workspacePath = helpers.makeWorkspace()
  package.loaded[PUBLISH_MODULE] = {
    open = function(params)
      frontmatterUtils.processFrontMatter(params.file, function(frontmatter)
        frontmatter.publishedToGroups = { "group-1", "group-2" }
      end)
      params.onPublish()
    end,
  }
  helpers.editFile(workspacePath .. CLAIM_PATH)
  local plugin = helpers.getPlugin(workspacePath)
  plugin.settings.syncModeEnabled = true
  DiscourseContextView.toggleDiscourseContextView(plugin)
  pressOnLine(1, "p")
  eq(readView()[5], "[Published (2)]")
end

T["context view: q closes it"] = function()
  local workspacePath = helpers.makeWorkspace()
  openView(workspacePath, CLAIM_PATH)
  pressOnLine(1, "q")
  eq(findViewWindow(), nil)
end

T["context view: closing the window lets the next toggle open it"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = openView(workspacePath, CLAIM_PATH)
  vim.api.nvim_win_close(findViewWindow(), true)
  vim.wait(20)
  DiscourseContextView.toggleDiscourseContextView(plugin)
  eq(readView(), CLAIM_LINES)
end

T["context view: b opens the Base view of the node type"] = function()
  openView(helpers.makeWorkspace(), CLAIM_PATH)
  pressOnLine(1, "b")
  eq(vim.startswith(helpers.getLines()[1], "Claim Nodes"), true)
end

return T
