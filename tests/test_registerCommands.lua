local helpers = dofile("tests/helpers.lua")
local nodeForm = dofile("tests/nodeForm.lua")
local createOrLinkNode = require("discourse-graphs.nodes.createOrLinkNode")
local editorUtils = require("discourse-graphs.host.editor")
local registerCommands = require("discourse-graphs.commands.registerCommands")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local UPSTREAM_COMMANDS = {
  { "create-discourse-node", "Create discourse node" },
  {
    "convert-current-page-to-discourse-node",
    "Convert current page to discourse node",
  },
  { "bulk-identify-discourse-nodes", "Bulk identify discourse nodes" },
  { "open-node-search", "Open node search" },
  { "import-nodes-from-another-space", "Import nodes from another space" },
  { "refresh-imported-nodes", "Fetch latest content from imported nodes" },
  { "export-dg-schema", "Export discourse graph schema" },
  { "import-dg-schema", "Import discourse graph schema" },
  { "toggle-discourse-context", "Toggle discourse context" },
  { "send-feedback", "Send feedback" },
  { "open-discourse-graph-settings", "Open Discourse Graphs settings" },
  { "switch-to-tldraw-edit", "Switch to discourse markdown edit" },
  { "switch-to-tldraw-preview", "Switch to Discourse Graph canvas view" },
  { "create-discourse-graph-canvas", "Create new Discourse Graph canvas" },
  { "sync-discourse-nodes-to-supabase", "Sync discourse nodes to Supabase" },
  { "create-base-for-node-type", "Create Base view for node type" },
  { "publish-discourse-node", "Publish current node to lab space" },
}

local CLAIM = "/DiscourseGraph/CLM - Swallows can carry coconuts.md"
local CLAIM_INSTANCE_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local PLAIN_NOTE = "/Notes/Plain note.md"
local CANVAS = "/Discourse Canvas/Canvas-2026-12-24-1030.md"

local CONFIRM_CHOICE = 1
local CANCEL_CHOICE = 2
local SYNC_MODE_NOTICE = { "Sync mode is not enabled" }
local NOT_A_CANVAS_NOTICE = { "This file is not a Discourse Graph canvas" }
local CANCELLED_NOTICES = setmetatable({
  ["import-nodes-from-another-space"] = SYNC_MODE_NOTICE,
  ["refresh-imported-nodes"] = SYNC_MODE_NOTICE,
  ["sync-discourse-nodes-to-supabase"] = SYNC_MODE_NOTICE,
  ["publish-discourse-node"] = SYNC_MODE_NOTICE,
  ["send-feedback"] = {
    "Set nextApiRoot in the discourse-graphs config to send feedback",
  },
  ["add-discourse-relation-to-canvas"] = NOT_A_CANVAS_NOTICE,
  ["open-canvas-visual-view"] = NOT_A_CANVAS_NOTICE,
  ["switch-to-tldraw-edit"] = NOT_A_CANVAS_NOTICE,
  ["switch-to-tldraw-preview"] = NOT_A_CANVAS_NOTICE,
  ["add-relation"] = { "Not a discourse node (no nodeTypeId)" },
  ["turn-into-discourse-node"] = { "Select some text first" },
  ["create-node-from-tag"] = { "No node tag under the cursor" },
  ["convert-to-node"] = { "There is no image under the cursor" },
  ["modify-discourse-node"] = { "Not a discourse node (no nodeTypeId)" },
  ["open-discourse-context-popover"] = { "No link under the cursor" },
}, {
  __index = function()
    return {}
  end,
})

local run = function(command)
  return helpers.captureNotices(function()
    vim.cmd(command)
  end)
end

T["commands: the upstream commands keep id and name"] = function()
  for index, wanted in ipairs(UPSTREAM_COMMANDS) do
    local command = registerCommands.COMMANDS[index]
    eq({ command.id, command.name }, wanted)
    eq(type(command.callback), "function")
  end
end

T["commands: every command has a completion and a plug mapping"] = function()
  local completions = vim.fn.getcompletion("DiscourseGraphs ", "cmdline")
  local ids = vim.tbl_map(function(command)
    return command.id
  end, registerCommands.COMMANDS)
  eq(completions, ids)
  eq(
    vim.fn.getcompletion("DG toggle", "cmdline"),
    { "toggle-discourse-context" }
  )
  for _, id in ipairs(ids) do
    local plug = string.format("<Plug>(dg-%s)", id)
    eq(vim.fn.maparg(plug, "n") ~= "", true)
    eq(vim.fn.maparg(plug, "x") ~= "", true)
  end
  eq(vim.fn.maparg("<Plug>(DiscourseGraphs)", "n") ~= "", true)
  eq(vim.fn.maparg("<Plug>(DiscourseGraphs)", "x") ~= "", true)
end

T["commands: each one runs on the real modules without waiting"] = function()
  local workspacePath = helpers.makeWorkspace()
  local openUrl = vim.ui.open
  MiniTest.finally(function()
    vim.ui.open = openUrl
  end)
  vim.ui.open = function()
    return {}, nil
  end
  for _, command in ipairs(registerCommands.COMMANDS) do
    vim.cmd("silent! tabonly | silent! only")
    helpers.editFile(workspacePath .. PLAIN_NOTE)
    helpers.answerSelectWith({})
    helpers.answerInputWith({})
    helpers.answerConfirmWith(CANCEL_CHOICE)
    local notices = run("DiscourseGraphs " .. command.id)
    eq({ command.id, notices }, { command.id, CANCELLED_NOTICES[command.id] })
    vim.cmd("stopinsert")
  end
end

T["commands: they run in any folder and an unknown one is named"] = function()
  local folder = helpers.makeTemporaryFolder()
  helpers.editFile(folder .. "/note.md")
  eq(run("DG toggle-discourse-context"), {})
  eq(
    run("DG no-such-command"),
    { "Unknown Discourse Graphs command: no-such-command" }
  )
end

T["commands: a view buffer runs them on its workspace and file"] = function()
  local workspacePath = helpers.makeWorkspace()
  local canvas = workspacePath .. CANVAS
  helpers.editFile(canvas)
  eq(run("DG switch-to-tldraw-preview"), {})
  eq(vim.bo.buftype, "nofile")
  eq(run("DG switch-to-tldraw-edit"), {})
  eq(vim.api.nvim_buf_get_name(0), canvas)

  helpers.editFile(workspacePath .. CLAIM)
  eq(run("DG toggle-discourse-context"), {})
  vim.cmd("wincmd l")
  eq(vim.bo.filetype, "discourse-context-view")
  local seen
  helpers.standIn("nodes.ModifyNodeModal", {
    open = function(params)
      seen = params
    end,
  })
  eq(run("DG modify-discourse-node"), {})
  eq(seen.initialFile.path, CLAIM:sub(2))
  eq(run("DG toggle-discourse-context"), {})

  eq(run("DG open-discourse-graph-settings"), {})
  eq(vim.bo.buftype ~= "", true)
  eq(run("DG modify-discourse-node"), {})
  eq(seen.plugin.workspacePath, workspacePath)
end

T["commands: create passes the selection and the current file"] = function()
  local workspacePath = helpers.makeWorkspace()
  local seen
  helpers.standIn("nodes.ModifyNodeModal", {
    open = function(params)
      seen = params
    end,
  })
  helpers.editFile(workspacePath .. CLAIM)
  vim.cmd("normal! 9GV")
  vim.cmd(vim.api.nvim_replace_termcodes("normal! <Esc>", true, false, true))
  eq(run("'<,'>DiscourseGraphs create-discourse-node"), {})
  eq(seen.initialTitle, "It could grip it by the husk.")
  eq(seen.currentFile.path, CLAIM:sub(2))
  eq(#seen.nodeTypes, 5)
  eq(seen.plugin.workspacePath, workspacePath)
  eq(type(seen.onSubmit), "function")

  run("DiscourseGraphs create-discourse-node")
  eq(seen.initialTitle, nil)
end

T["commands: the submit handler creates, links and relates"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local calls = {}
  helpers.stub("nodes.createNode", {
    createDiscourseNode = function(params)
      table.insert(calls, { "create", params.text, params.nodeType.name })
      return { path = "DiscourseGraph/CLM - New.md", basename = "CLM - New" }
    end,
  })
  helpers.stub("relations.addRelation", {
    addRelationIfRequested = function(_, file, params)
      table.insert(calls, { "relate", file.basename, params.relationshipId })
    end,
  })

  local bufnr = helpers.editFile(workspacePath .. PLAIN_NOTE)
  local editor = editorUtils.getActiveEditor()
  editor.selection = { from = { line = 4, ch = 0 }, to = { line = 4, ch = 5 } }
  local submit = createOrLinkNode.makeSubmitHandler(plugin, editor)

  submit({
    nodeType = plugin.settings.nodeTypes[2],
    title = "New",
    relationshipId = "rel3_a",
  })
  eq(
    calls,
    { { "create", "New", "Claim" }, { "relate", "CLM - New", "rel3_a" } }
  )

  calls = {}
  submit({
    nodeType = plugin.settings.nodeTypes[2],
    title = "ignored",
    selectedExistingNode = { basename = "CLM - Existing" },
  })
  eq(calls, { { "relate", "CLM - Existing" } })
  eq(
    vim.api.nvim_buf_get_lines(bufnr, 4, 5, false)[1]:sub(1, 22),
    "[[CLM - Existing]] to "
  )
end

T["commands: convert refuses a page that is already a node"] = function()
  local workspacePath = helpers.makeWorkspace()
  local seen
  helpers.standIn("nodes.ModifyNodeModal", {
    open = function(params)
      seen = params
    end,
  })
  helpers.editFile(workspacePath .. CLAIM)
  eq(
    run("DG convert-current-page-to-discourse-node"),
    { "Current page is already a discourse node" }
  )
  eq(seen, nil)

  helpers.editFile(workspacePath .. PLAIN_NOTE)
  eq(run("DG convert-current-page-to-discourse-node"), {})
  eq(seen.initialTitle, "Plain note")
  eq(seen.disableExistingNodeSearch, true)

  local converted
  helpers.standIn("nodes.createNode", {
    convertPageToDiscourseNode = function(params)
      converted = params
    end,
  })
  seen.onSubmit({ nodeType = seen.nodeTypes[1], title = "Why" })
  eq(converted.file.path, PLAIN_NOTE:sub(2))
  eq(converted.title, "Why")
  eq(converted.nodeType.name, "Question")
end

T["commands: a failed conversion reaches the modal"] = function()
  local workspacePath = helpers.makeWorkspace()
  local seen
  helpers.standIn("nodes.ModifyNodeModal", {
    open = function(params)
      seen = params
    end,
  })
  helpers.stub("nodes.createNode", {
    createDiscourseNode = function()
      error("no room", 0)
    end,
    convertPageToDiscourseNode = function()
      error("no room", 0)
    end,
  })
  helpers.editFile(workspacePath .. PLAIN_NOTE)
  for _, id in ipairs({
    "create-discourse-node",
    "convert-current-page-to-discourse-node",
  }) do
    run("DG " .. id)
    local ok, err = pcall(seen.onSubmit, { title = "x" })
    eq({ ok, err }, { false, "no room" })
  end
end

T["commands: convert-into picks the type before the title"] = function()
  local workspacePath = helpers.makeWorkspace()
  local seen
  helpers.standIn("nodes.ModifyNodeModal", {
    open = function(params)
      seen = params
    end,
  })
  helpers.editFile(workspacePath .. PLAIN_NOTE)
  helpers.answerSelectWith({ "Claim" })
  eq(run("DG convert-into"), {})
  eq(seen.initialTitle, "Plain note")
  eq(seen.initialNodeType.name, "Claim")
  eq(seen.disableExistingNodeSearch, true)

  seen = nil
  helpers.answerSelectWith({ "Question" })
  eq(run("DG convert-into " .. workspacePath .. "/Notes/No frontmatter.md"), {})
  eq(seen.initialTitle, "No frontmatter")

  seen = nil
  helpers.editFile(workspacePath .. CLAIM)
  local shown = helpers.answerSelectWith({ "Claim" })
  eq(run("DG convert-into"), { "Current page is already a discourse node" })
  eq({ seen, shown }, { nil, {} })
end

T["commands: convert-to-node takes the image under the cursor"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(workspacePath .. "/attachments/swallow.png", "png")
  helpers.writeFile(
    workspacePath .. "/Notes/Image.md",
    "A ![[swallow.png|200]]\n"
  )
  helpers.editFile(workspacePath .. "/Notes/Image.md")
  eq(run("DG convert-to-node"), { "There is no image under the cursor" })
  eq(nodeForm.findWindow(), nil)
  vim.api.nvim_win_set_cursor(0, { 1, 6 })
  eq(run("DG convert-to-node"), {})
  eq(nodeForm.findWindow() ~= nil, true)
end

T["commands: relations are shown when buffers are not attached"] = function()
  require("discourse-graphs").setup({ attach = false })
  local workspacePath = helpers.makeWorkspace()
  helpers.editFile(workspacePath .. PLAIN_NOTE)
  helpers.gotoLine("[[CLM")
  vim.cmd("normal! 0f[")
  eq(run("DG open-discourse-context-popover"), {})
  eq(helpers.hasLine("QUE - What is the airspeed"), true)
  local plugin = helpers.getPlugin(workspacePath)
  local relationsIndex = require("discourse-graphs.relations.relationsIndex")
  eq(
    #relationsIndex.getRelationsForEndpointIds(plugin, { CLAIM_INSTANCE_ID })
      > 0,
    true
  )
end

T["commands: turn-into-discourse-node needs a selection"] = function()
  local workspacePath = helpers.makeWorkspace()
  local seen
  helpers.standIn("nodes.ModifyNodeModal", {
    open = function(params)
      seen = params
    end,
  })
  helpers.editFile(workspacePath .. CLAIM)
  local shown = helpers.answerSelectWith({ "Evidence", "Evidence" })
  eq(run("DG turn-into-discourse-node"), { "Select some text first" })
  eq({ seen, shown }, { nil, {} })

  eq(run("9DG turn-into-discourse-node"), {})
  eq(seen.initialTitle, "It could grip it by the husk.")
  eq(seen.initialNodeType.name, "Evidence")
  eq(seen.currentFile.path, CLAIM:sub(2))
  eq(seen.disableExistingNodeSearch, nil)
end

T["commands: the menu names each command as the palette does"] = function()
  helpers.editFile(helpers.makeWorkspace() .. PLAIN_NOTE)
  local list = vim.api.nvim_list_uis
  vim.api.nvim_list_uis = function()
    return { {} }
  end
  local shown = helpers.answerSelectWith({ false })
  run("DG")
  vim.api.nvim_list_uis = list
  eq(shown[1].labels[1], "Discourse Graph: Create discourse node")
end

T["commands: sync commands run once sync mode is on"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  require("discourse-graphs.plugin").saveSettings(plugin, function(settings)
    settings.syncModeEnabled = true
  end)
  local steps = {}
  local orphans = {}
  helpers.standIn("sync.syncMode", {})
  helpers.standIn("sync.orphanedNodes", {
    findOrphans = function(_, callback)
      callback(nil, orphans)
    end,
    cleanupOrphanedNodes = function(_, callback)
      table.insert(steps, "delete")
      callback(nil, 1)
    end,
  })
  helpers.standIn("sync.syncDgNodesToSupabase", {
    syncAllNodesAndRelations = function(_, options, callback)
      table.insert(steps, { deletesOrphans = options.deletesOrphans })
      callback(nil)
    end,
  })
  helpers.standIn("import.importNodes", {
    refreshAllImportedFiles = function(_, callback)
      callback(nil, { success = 2, failed = 1, errors = {} })
    end,
  })
  local published
  helpers.standIn("sync.publishGroupSelection", {
    openPublishGroupPicker = function(params)
      published = params.file.path
    end,
  })

  helpers.editFile(workspacePath .. CLAIM)
  eq(
    run("DG sync-discourse-nodes-to-supabase"),
    { "Discourse nodes synced successfully" }
  )
  eq(steps, { { deletesOrphans = false } })

  orphans, steps = { "gone" }, {}
  helpers.answerConfirmWith(CANCEL_CHOICE)
  run("DG sync-discourse-nodes-to-supabase")
  eq(steps, { { deletesOrphans = false } })
  steps = {}
  helpers.answerConfirmWith(CONFIRM_CHOICE)
  run("DG sync-discourse-nodes-to-supabase")
  eq(steps, { "delete", { deletesOrphans = true } })
  eq(run("DG refresh-imported-nodes"), {
    "Refresh completed with some issues:\n"
      .. "2 file(s) refreshed successfully\n1 file(s) failed",
  })
  eq(run("DG publish-discourse-node"), {})
  eq(published, CLAIM:sub(2))

  helpers.editFile(
    workspacePath .. "/import/Other Vault/CLM - Imported claim.md"
  )
  eq(run("DG publish-discourse-node"), { "Imported nodes cannot be published" })
  helpers.writeFile(
    workspacePath .. "/Unsynced.md",
    "---\nnodeTypeId: 7\nimportedFromRid: 0\n---\n"
  )
  helpers.editFile(workspacePath .. "/Unsynced.md")
  eq(run("DG publish-discourse-node"), { "Please sync the node first" })
end

T["commands: canvas and base commands reach their modules"] = function()
  local workspacePath = helpers.makeWorkspace()
  local calls = {}
  helpers.standIn("canvas.view.TldrawView", {
    setViewState = function(params)
      table.insert(calls, { params.type, params.file.name })
    end,
  })
  helpers.standIn("canvas.document.createCanvas", {
    createCanvas = function(plugin)
      table.insert(
        calls,
        { "createCanvas", plugin.workspacePath == workspacePath }
      )
    end,
  })
  helpers.editFile(workspacePath .. CANVAS)
  run("DG switch-to-tldraw-preview")
  run("DG switch-to-tldraw-edit")
  run("DG create-discourse-graph-canvas")
  eq(calls, {
    { "tldraw-dg-preview", "Canvas-2026-12-24-1030.md" },
    { "markdown", "Canvas-2026-12-24-1030.md" },
    { "createCanvas", true },
  })
end

T["commands: an error inside a command is one notice"] = function()
  helpers.standIn("context.DiscourseContextView", {
    toggleDiscourseContextView = function()
      error("boom")
    end,
  })
  helpers.editFile(helpers.makeWorkspace() .. PLAIN_NOTE)
  local notices = run("DG toggle-discourse-context")
  eq(#notices, 1)
  eq(notices[1]:find("Toggle discourse context failed: ", 1, true), 1)
  eq(notices[1]:find("boom", 1, true) ~= nil, true)
end

T["commands: looking at the context does not change the note"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspacePath .. "/DiscourseGraph/EVD - No id.md"
  local content = "---\nnodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri\n---\nBody\n"
  helpers.writeFile(path, content)
  helpers.editFile(path)
  run("DG toggle-discourse-context")
  eq(helpers.readFile(path), content)
  eq(vim.api.nvim_buf_is_valid(0), true)
  run("DG toggle-discourse-context")
end

T["commands: a refused title keeps the form open"] = function()
  helpers.editFile(helpers.makeWorkspace() .. PLAIN_NOTE)
  local notices = helpers.captureNotices(function()
    vim.cmd("DG create-discourse-node")
    nodeForm.write("get/set race")
    nodeForm.selectType("Claim")
    nodeForm.press("<CR>")
  end)
  eq(#notices, 1)
  eq(notices[1]:find("invalid character: /", 1, true) ~= nil, true)
  eq(nodeForm.read().content, "get/set race")
end

return T
