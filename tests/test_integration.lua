local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local addToCanvas = require("discourse-graphs.canvas.actions.addToCanvas")
local canvasRecords = require("discourse-graphs.canvas.document.canvasRecords")
local constants = require("discourse-graphs.constants")
local createOrLinkNode = require("discourse-graphs.nodes.createOrLinkNode")
local DiscourseContextView =
  require("discourse-graphs.context.DiscourseContextView")
local discourseNodeAuthor =
  require("discourse-graphs.search.discourseNodeAuthor")
local editorUtils = require("discourse-graphs.host.editor")
local fileChangeListener = require("discourse-graphs.host.fileChangeListener")
local fileChangeSync = require("discourse-graphs.sync.fileChangeSync")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local json = require("discourse-graphs.lib.json")
local metadataCache = require("discourse-graphs.host.metadataCache")
local NodeSearchModal = require("discourse-graphs.search.NodeSearchModal")
local pluginRegistry = require("discourse-graphs.plugin")
local QueryEngine = require("discourse-graphs.search.QueryEngine")
local relationsIndex = require("discourse-graphs.relations.relationsIndex")
local Settings = require("discourse-graphs.settings.Settings")
local sync = require("discourse-graphs.sync.syncDgNodesToSupabase")
local tldraw = require("discourse-graphs.canvas.document.tldraw")
local TldrawView = require("discourse-graphs.canvas.view.TldrawView")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality

local VIEW_FILETYPE = "discourse-context-view"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local CLAIM_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local CLAIM_TYPE = 2
local EVIDENCE_PATH =
  "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local IMPORTED_PATH = "import/Other Vault/CLM - Imported claim.md"
local AUTHORED_PATH = "DiscourseGraph/CLM - Written by someone else.md"
local CANVAS_PATH = "Discourse Canvas/Canvas-2026-12-24-1030.md"
local SUPPORTS_ID = "relation_Av7QpX2mKe9TzLw4NcR0b"
local EVIDENCE_SUPPORTS_CLAIM = "rel3_Fh3ZuN7wKj5YbQe0TkX4g"
local NOT_CONFIGURED =
  "Set supabaseUrl, supabasePublishableKey, nextApiRoot in the discourse-graphs config to use sync features"
local TEST_DEBOUNCE_MS = 20
local WAIT_MS = 5000
local BACKEND_WAIT_MS = 60000

local upstreamSyncDebounceMs = fileChangeSync.DEBOUNCE_DELAY_MS
local upstreamLocalDebounceMs = fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS
local upstreamSyncChanges = sync.syncDiscourseNodeChanges
local uiOpen = vim.ui.open
local plugins = {}

local restore = function()
  local modal = NodeSearchModal.getActive()
  if modal then
    NodeSearchModal.close(modal)
  end
  for _, plugin in ipairs(plugins) do
    fileChangeSync.unload(plugin)
    fileChangeListener.unload(plugin)
  end
  plugins = {}
  fileChangeSync.DEBOUNCE_DELAY_MS = upstreamSyncDebounceMs
  fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS = upstreamLocalDebounceMs
  sync.syncDiscourseNodeChanges = upstreamSyncChanges
  vim.ui.open = uiOpen
  vim.cmd("silent! tabonly | silent! only")
  support.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local makePlugin = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  table.insert(plugins, plugin)
  return plugin
end

local getFile = function(plugin, path)
  return assert(workspace.getFileByPath(plugin, path))
end

local readRelations = function(plugin)
  local content = helpers.readFile(
    plugin.workspacePath .. "/.discourse-graphs/relations.json"
  )
  return assert(json.decode(content)).relations
end

local makeAuthoredNode = function(plugin)
  helpers.writeFile(
    plugin.workspacePath .. "/" .. AUTHORED_PATH,
    "---\nnodeTypeId: node_Hq8-mPz4RtUe1WsXoK6Jv\nauthorId: 424242\n---\n"
  )
  return getFile(plugin, AUTHORED_PATH)
end

local openContextView = function(plugin, path)
  helpers.editFile(plugin.workspacePath .. "/" .. path)
  DiscourseContextView.toggleDiscourseContextView(plugin)
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    local bufnr = vim.api.nvim_win_get_buf(winid)
    if vim.bo[bufnr].filetype == VIEW_FILETYPE then
      vim.api.nvim_set_current_win(winid)
    end
  end
end

local enableSyncMode = function(plugin)
  pluginRegistry.saveSettings(plugin, function(settings)
    settings.syncModeEnabled = true
  end)
end

local captureNoticesUntil = function(count, waitMs, run)
  local notices
  notices = helpers.captureNotices(function()
    local messages = {}
    local notify = vim.notify
    vim.notify = function(message)
      table.insert(messages, message)
    end
    run()
    vim.wait(waitMs, function()
      return #messages >= count
    end, 10)
    vim.notify = notify
    for _, message in ipairs(messages) do
      vim.notify(message)
    end
  end)
  return notices
end

local skipWithoutBackend = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
  support.setup()
end

T["seam: refresh and publish in the view stop when unconfigured"] = function()
  local plugin = makePlugin()
  enableSyncMode(plugin)
  helpers.captureNotices(function()
    openContextView(plugin, IMPORTED_PATH)
  end)
  eq(
    helpers.captureNotices(function()
      helpers.press("r")
    end),
    { "Refresh failed: " .. NOT_CONFIGURED }
  )
  helpers.press("q")

  openContextView(plugin, CLAIM_PATH)
  eq(
    helpers.captureNotices(function()
      helpers.press("p")
    end),
    { NOT_CONFIGURED }
  )
end

T["seam: a relation added on a canvas is one in relations.json"] = function()
  local plugin = makePlugin()
  local canvasFile = getFile(plugin, CANVAS_PATH)
  TldrawView.setViewState({
    plugin = plugin,
    file = canvasFile,
    type = constants.VIEW_TYPE_TLDRAW_DG_PREVIEW,
  })
  helpers.captureNotices(function()
    for _, path in ipairs({ EVIDENCE_PATH, CLAIM_PATH }) do
      addToCanvas.addNodeToCanvas({
        plugin = plugin,
        canvasFile = canvasFile,
        nodeFile = getFile(plugin, path),
      })
    end
  end)
  local relationsBefore = #json.keys(readRelations(plugin))

  helpers.gotoLine("    EVD - A five ounce")
  helpers.answerSelectWith({ "CLM - Swallows can carry coconuts", "supports" })
  local notices = helpers.captureNotices(function()
    helpers.press("r")
  end)
  eq(#notices, 1)
  local addedNotice = "Relation Created: Added supports relation between "
    .. "EVD - A five"
  eq(vim.startswith(notices[1], addedNotice), true)

  local relations = readRelations(plugin)
  local relationIds = json.keys(relations)
  eq(#relationIds, relationsBefore + 1)
  local added = relations[relationIds[#relationIds]]
  local evidenceId = frontmatterUtils.getFrontmatter(
    getFile(plugin, EVIDENCE_PATH)
  ).nodeInstanceId
  eq(
    { added.type, added.source, added.destination },
    { SUPPORTS_ID, evidenceId, CLAIM_ID }
  )

  local content = helpers.readFile(canvasFile.absolutePath)
  local model =
    canvasRecords.makeModel(assert(tldraw.parseCanvasFileState(content)).data)
  local arrows = vim.tbl_filter(function(shape)
    return shape.type == "discourse-relation"
  end, model.childrenByParentId["page:page"])
  eq(#arrows, 1)
  eq(arrows[1].meta.relationInstanceId, added.id)
end

T["seam: a saved node file reaches the upload queue"] = function()
  local plugin = makePlugin()
  enableSyncMode(plugin)
  require("discourse-graphs").setup({
    supabaseUrl = "http://127.0.0.1:54321",
    supabasePublishableKey = "publishable",
    nextApiRoot = "http://127.0.0.1:3000/api",
  })
  local synced = {}
  sync.syncDiscourseNodeChanges = function(_, changeTypesByPath, callback)
    table.insert(synced, changeTypesByPath)
    callback(nil)
  end
  fileChangeSync.DEBOUNCE_DELAY_MS = TEST_DEBOUNCE_MS
  fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS = TEST_DEBOUNCE_MS
  fileChangeListener.initialize(plugin)
  fileChangeSync.initialize(plugin)

  local bufnr = helpers.editFile(plugin.workspacePath .. "/" .. CLAIM_PATH)
  vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "African or European?" })
  vim.cmd("silent write")
  vim.wait(WAIT_MS, function()
    return #synced > 0
  end, 10)
  eq(synced[1], { [CLAIM_PATH] = { "content" } })
end

T["seam: a created node is in the index and the search at once"] = function()
  local plugin = makePlugin()
  vim.cmd("filetype on")
  helpers.editFile(plugin.workspacePath .. "/" .. CLAIM_PATH)
  local claimFile = getFile(plugin, CLAIM_PATH)
  local engine = QueryEngine.new(plugin)
  eq(#engine:searchDiscourseNodesByTitle("gripped by the husk"), 0)

  local submit =
    createOrLinkNode.makeSubmitHandler(plugin, editorUtils.getActiveEditor())
  helpers.captureNotices(function()
    submit({
      nodeType = plugin.settings.nodeTypes[3],
      title = "It could be gripped by the husk",
      relationshipId = EVIDENCE_SUPPORTS_CLAIM,
      relationshipTargetFile = claimFile,
    })
  end)

  local found = engine:searchDiscourseNodesByTitle("gripped by the husk")
  eq(#found, 1)
  eq(found[1].path, "DiscourseGraph/EVD - It could be gripped by the husk.md")
  local cache = assert(metadataCache.getFileCache(plugin, found[1]))
  eq(cache.frontmatter.nodeTypeId, plugin.settings.nodeTypes[3].id)

  local newId = frontmatterUtils.getFrontmatter(found[1]).nodeInstanceId
  local relations = relationsIndex.getRelationsForEndpointIds(plugin, { newId })
  eq(#relations, 1)
  eq(
    { relations[1].type, relations[1].source, relations[1].destination },
    { SUPPORTS_ID, newId, CLAIM_ID }
  )
end

T["seam: the sync settings call the sync modules when edited"] = function()
  local plugin = makePlugin()
  vim.g.discourse_graphs = { picker = "select" }
  Settings.open(plugin)
  helpers.gotoLine("(BETA) Sync mode")
  local notices = captureNoticesUntil(1, WAIT_MS, function()
    helpers.press("<CR>")
  end)
  eq(notices, { NOT_CONFIGURED })

  plugin.settings.syncModeEnabled = true
  helpers.press("2")
  helpers.press("1")
  helpers.answerInputWith({ "Arthur" })
  helpers.gotoLine("  Username")
  helpers.press("<CR>")
  eq(plugin.settings.username, "Arthur")

  helpers.gotoLine("Group management")
  eq(
    helpers.captureNotices(function()
      helpers.press("<CR>")
    end),
    { "Failed to connect to the database" }
  )
end

T["seam: shared templates stop with a notice when unconfigured"] = function()
  local plugin = makePlugin()
  enableSyncMode(plugin)
  vim.g.discourse_graphs = { picker = "select" }
  Settings.open(plugin, "nodeTypes")
  helpers.gotoLine("▸ Claim")
  helpers.press("<CR>")
  helpers.answerSelectWith({ "Import template from groups..." })
  helpers.gotoLine("    Template")
  local notices = captureNoticesUntil(1, WAIT_MS, function()
    helpers.press("<CR>")
  end)
  eq(notices, { "Failed to load shared templates: Cannot get Supabase client" })
end

T["seam: author names stay local when the backend is not set"] = function()
  local plugin = makePlugin()
  enableSyncMode(plugin)
  local changes = 0
  local userNames = discourseNodeAuthor.useAuthorNames({
    plugin = plugin,
    candidates = { { file = makeAuthoredNode(plugin) } },
  }, function()
    changes = changes + 1
  end)
  vim.wait(TEST_DEBOUNCE_MS * 5)
  eq(userNames, plugin.settings.userNames)
  eq(changes, 0)
end

T["backend: the sync settings initialize sync and rename the user"] = function()
  skipWithoutBackend()
  local plugin = makePlugin()
  vim.g.discourse_graphs = vim.tbl_extend(
    "force",
    require("discourse-graphs.config").get(),
    { picker = "select" }
  )
  Settings.open(plugin)
  helpers.gotoLine("(BETA) Sync mode")
  local notices = captureNoticesUntil(1, BACKEND_WAIT_MS, function()
    helpers.press("<CR>")
  end)
  eq(notices[#notices], "Sync mode initialized successfully")

  local userName = string.format("dg-nvim-test-%d", vim.uv.hrtime())
  helpers.answerInputWith({ userName })
  helpers.gotoLine("  Username")
  helpers.press("<CR>")
  local http = require("discourse-graphs.lib.http")
  local supabaseContext = require("discourse-graphs.sync.supabaseContext")
  local client = support.awaitOk(function(callback)
    supabaseContext.getLoggedInClient(plugin, callback)
  end)
  local context = support.awaitOk(function(callback)
    supabaseContext.getSupabaseContext(plugin, callback)
  end)
  local rows
  vim.wait(BACKEND_WAIT_MS, function()
    rows = support.awaitOk(function(callback)
      http.select(client, "PlatformAccount", {
        select = "name",
        id = "eq." .. context.userId,
      }, callback)
    end)
    return rows[1] ~= nil and rows[1].name == userName
  end, 200)
  eq(rows[1].name, userName)
end

T["backend: group management opens the handoff link"] = function()
  skipWithoutBackend()
  local plugin = makePlugin()
  enableSyncMode(plugin)
  local opened = {}
  vim.ui.open = function(url)
    table.insert(opened, url)
  end
  local publishGroupSelection =
    require("discourse-graphs.sync.publishGroupSelection")
  publishGroupSelection.openGroupManagement(plugin)
  vim.wait(BACKEND_WAIT_MS, function()
    return #opened > 0
  end, 20)
  eq(#opened, 1)
  eq(vim.startswith(opened[1], "http://127.0.0.1:"), true)
end

T["backend: the view publishes, refreshes and lists templates"] = function()
  skipWithoutBackend()
  local plugin = makePlugin()
  enableSyncMode(plugin)
  support.awaitOk(function(callback)
    sync.syncAllNodesAndRelations(plugin, {}, callback)
  end)

  openContextView(plugin, CLAIM_PATH)
  local shown = helpers.answerSelectWith({ false })
  local publishNotices = captureNoticesUntil(1, BACKEND_WAIT_MS, function()
    helpers.press("p")
  end)
  eq(publishNotices, { "You are not a member of any groups." })
  eq(shown[1].prompt, "Publish to a group")
  helpers.press("q")

  openContextView(plugin, IMPORTED_PATH)
  local refreshNotices = captureNoticesUntil(1, BACKEND_WAIT_MS, function()
    helpers.press("r")
  end)
  eq(#refreshNotices, 1)
  eq(vim.startswith(refreshNotices[1], "Failed to refresh file: "), true)
  helpers.press("q")

  local templateImport = require("discourse-graphs.templates.templateImport")
  local candidates = support.awaitOk(function(callback)
    templateImport.fetchTemplateImportCandidates({
      plugin = plugin,
      nodeTypeName = plugin.settings.nodeTypes[CLAIM_TYPE].name,
    }, callback)
  end)
  eq(candidates, {})
end

T["backend: author names are fetched for a synced workspace"] = function()
  skipWithoutBackend()
  local plugin = makePlugin()
  enableSyncMode(plugin)
  support.awaitOk(function(callback)
    sync.syncAllNodesAndRelations(plugin, {}, callback)
  end)
  local fetched
  discourseNodeAuthor.useAuthorNames({
    plugin = plugin,
    candidates = { { file = makeAuthoredNode(plugin) } },
  }, function(userNames)
    fetched = userNames
  end)
  vim.wait(BACKEND_WAIT_MS, function()
    return fetched ~= nil
  end, 20)
  eq(type(fetched), "table")
  eq(fetched, plugin.settings.userNames)
end

return T
