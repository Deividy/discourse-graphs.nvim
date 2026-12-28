local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local contentBuilder =
  require("discourse-graphs.sync.upsertNodesAsContentWithEmbeddings")
local fileChangeListener = require("discourse-graphs.host.fileChangeListener")
local fileChangeSync = require("discourse-graphs.sync.fileChangeSync")
local http = require("discourse-graphs.lib.http")
local nodeAssets = require("discourse-graphs.sync.syncPublishedNodeAssets")
local orphanedNodes = require("discourse-graphs.sync.orphanedNodes")
local pluginModule = require("discourse-graphs.plugin")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local sync = require("discourse-graphs.sync.syncDgNodesToSupabase")
local syncConcepts = require("discourse-graphs.sync.syncConcepts")
local syncMode = require("discourse-graphs.sync.syncMode")

local eq = MiniTest.expect.equality

local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local CLAIM_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local QUESTION_ID = "019d7372-cabd-7711-9949-64e7118e47ba"
local SOURCE_ID = "019d7372-cae0-7c15-8f3e-5b2d9a40c7e1"
local IMPORTED_NODE_ID = "019d7380-1f2a-7b3c-9d4e-0a1b2c3d4e5f"
local TENTATIVE_RELATION_ID = "019d7380-2a3b-7c4d-8e5f-1b2c3d4e5f60"
local DANGLING_RELATION_ID = "019d7373-0b20-7d33-a2bb-3a5f7e9d1c24"
local SYNCED_RELATION_ID = "019d7372-cae5-7f83-a4dd-9394fac7757a"
local CLAIM_TYPE_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local EMBEDDING_TABLE = "ContentEmbedding_openai_text_embedding_3_small_1536"
local TEST_DEBOUNCE_MS = 50
local QUEUE_TIMEOUT_MS = 30000
local upstreamDebounceMs = fileChangeSync.DEBOUNCE_DELAY_MS
local loadedPlugins = {}

local cleanup = function()
  fileChangeSync.DEBOUNCE_DELAY_MS = upstreamDebounceMs
  for _, plugin in ipairs(loadedPlugins) do
    fileChangeSync.unload(plugin)
    fileChangeListener.unload(plugin)
  end
  loadedPlugins = {}
  support.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = cleanup } })

local makeSyncedWorkspace = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
  support.setup()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  table.insert(loadedPlugins, plugin)
  support.awaitOk(function(callback)
    sync.syncAllNodesAndRelations(plugin, {}, callback)
  end)
  local context = support.awaitOk(function(callback)
    supabaseContext.getSupabaseContext(plugin, callback)
  end)
  local client = support.awaitOk(function(callback)
    supabaseContext.getLoggedInClient(plugin, callback)
  end)
  return { plugin = plugin, context = context, client = client }
end

local selectRows = function(workspaceState, tableName, query)
  local spaceQuery = vim.tbl_extend(
    "force",
    { space_id = "eq." .. workspaceState.context.spaceId },
    query
  )
  return support.awaitOk(function(callback)
    http.select(workspaceState.client, tableName, spaceQuery, callback)
  end)
end

local indexBy = function(rows, key)
  local index = {}
  for _, row in ipairs(rows) do
    index[row[key]] = row
  end
  return index
end

local readFullText = function(workspaceState, nodeInstanceId)
  local rows = selectRows(workspaceState, "my_contents", {
    select = "text",
    variant = "eq.full",
    source_local_id = "eq." .. nodeInstanceId,
  })
  return rows[1] and rows[1].text
end

T["sync: enabling it creates the space, the account and a session"] = function()
  local workspaceState = makeSyncedWorkspace()
  local plugin = workspaceState.plugin
  eq(type(workspaceState.context.spaceId), "number")
  eq(type(workspaceState.context.userId), "number")
  eq(
    workspaceState.client.session.email,
    string.format(
      "obsidian-%d-anon@database.discoursegraphs.com",
      workspaceState.context.spaceId
    )
  )
  local spaces = support.awaitOk(function(callback)
    http.select(workspaceState.client, "Space", {
      select = "id,url,platform,name",
      id = "eq." .. workspaceState.context.spaceId,
    }, callback)
  end)
  eq(spaces, {
    {
      id = workspaceState.context.spaceId,
      url = supabaseContext.getLocalSpaceUri(plugin),
      platform = "Obsidian",
      name = vim.fs.basename(plugin.workspacePath),
    },
  })
  local content =
    helpers.readFile(plugin.workspacePath .. "/.discourse-graphs/data.json")
  eq(content:find("assword", 1, true), nil)
end

T["sync: a full sync stores upstream's concept shapes"] = function()
  local workspaceState = makeSyncedWorkspace()
  local concepts = indexBy(
    selectRows(workspaceState, "my_concepts", {
      select = "source_local_id,name,is_schema,is_relation,schema_id,"
        .. "literal_content,reference_content,author_id",
    }),
    "source_local_id"
  )
  eq(vim.tbl_count(concepts), 21)

  local claimType = concepts[CLAIM_TYPE_ID]
  eq(claimType.is_schema, true)
  eq(claimType.name, "Claim")
  eq(claimType.literal_content.format, "CLM - {content}")

  local claim = concepts[CLAIM_ID]
  eq(claim.name, CLAIM_PATH)
  eq(claim.is_schema, false)
  eq(claim.author_id, workspaceState.context.userId)
  eq(claim.literal_content.core_title, "Swallows can carry coconuts")
  eq(claim.literal_content.label, "CLM - Swallows can carry coconuts")
  eq(claim.literal_content.source_data.nodeTypeId, nil)
  eq(type(claim.reference_content.sourceDocument), "number")

  local relation = concepts[SYNCED_RELATION_ID]
  eq(relation.is_relation, true)
  eq(
    relation.name,
    "[[CLM - Swallows can carry coconuts]] -informs-> "
      .. "[[QUE - What is the airspeed of an unladen swallow]]"
  )

  eq(concepts[TENTATIVE_RELATION_ID], nil)
  eq(concepts[DANGLING_RELATION_ID], nil)
  eq(concepts[IMPORTED_NODE_ID], nil)
end

T["sync: every node gets a direct and a full content row"] = function()
  local workspaceState = makeSyncedWorkspace()
  local contents = selectRows(workspaceState, "my_contents", {
    select = "id,source_local_id,variant,scale,content_type,text,metadata",
    source_local_id = "eq." .. CLAIM_ID,
    order = "variant",
  })
  eq(#contents, 2)
  local direct, full = contents[1], contents[2]
  eq(direct.variant, "direct")
  eq(direct.text, "CLM - Swallows can carry coconuts")
  eq(direct.metadata, { filePath = CLAIM_PATH })
  eq(full.variant, "full")
  eq(full.content_type, "text/obsidian+markdown")
  eq(
    full.text,
    helpers.readFile(workspaceState.plugin.workspacePath .. "/" .. CLAIM_PATH)
  )
  eq(full.metadata.nodeInstanceId, CLAIM_ID)

  local embeddings = support.awaitOk(function(callback)
    http.select(workspaceState.client, EMBEDDING_TABLE, {
      select = "target_id,model",
      target_id = "eq." .. direct.id,
    }, callback)
  end)
  eq(#embeddings, 1)
  eq(#selectRows(workspaceState, "my_contents", { select = "id" }), 8)
end

T["sync: a second full sync sends nothing new"] = function()
  local workspaceState = makeSyncedWorkspace()
  local requestCount = #support.startEmbeddingsServer().requests
  local before = selectRows(workspaceState, "my_contents", {
    select = "id,last_modified",
    order = "id",
  })
  support.awaitOk(function(callback)
    sync.syncAllNodesAndRelations(workspaceState.plugin, {}, callback)
  end)
  eq(#support.startEmbeddingsServer().requests, requestCount)
  eq(
    selectRows(workspaceState, "my_contents", {
      select = "id,last_modified",
      order = "id",
    }),
    before
  )
end

T["sync: an embedding failure fails the sync, as upstream"] = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
  support.setup()
  local unusedPort = support.startEmbeddingsServer().port
  support.cleanup()
  require("discourse-graphs").setup({
    supabaseUrl = vim.env.DG_TEST_SUPABASE_URL,
    supabasePublishableKey = vim.env.DG_TEST_SUPABASE_PUBLISHABLE_KEY,
    nextApiRoot = "http://127.0.0.1:" .. unusedPort .. "/api",
  })
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local err = support.await(function(callback)
    sync.syncAllNodesAndRelations(plugin, {}, callback)
  end)
  eq(err.code, "network")
  eq(err.message, "Failed to fetch")
end

T["sync: a refused embedding names the batch and the answer"] = function()
  local answers = {
    ['{"error":{"code":1}}'] = "[object Object]",
    ['{"error":"no credit"}'] = "no credit",
    ["{}"] = "Failed to fetch embeddings",
  }
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  for body, text in pairs(answers) do
    local response = support.toResponse("500 Server Error", body)
    require("discourse-graphs").setup({
      supabaseUrl = "http://127.0.0.1",
      supabasePublishableKey = "publishable",
      nextApiRoot = support.startServer(response).url,
    })
    local err = support.await(function(callback)
      contentBuilder.buildChangedNodeContent({
        plugin = plugin,
        nodes = {
          {
            nodeInstanceId = CLAIM_ID,
            changeTypes = { "title" },
            file = { path = CLAIM_PATH, basename = "CLM - a" },
          },
        },
      }, callback)
    end)
    eq(err.message, "API Error (500) processing batch 1: " .. text)
  end
end

T["sync: without a backend enabling it says what is missing"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  plugin.settings.syncModeEnabled = true
  local notices = helpers.captureNotices(function()
    syncMode.initialize(plugin)
  end)
  eq(notices, {
    "Initial sync failed: "
      .. "Set supabaseUrl, supabasePublishableKey, nextApiRoot in the discourse-graphs config to use sync features",
  })
  syncMode.unload(plugin)
end

T["sync: a type with no modified time does not stop the sync"] = function()
  local workspaceState = makeSyncedWorkspace()
  local settings = workspaceState.plugin.settings
  settings.nodeTypes[1].modified = nil
  settings.relationTypes[1].modified = nil
  settings.discourseRelations[1].modified = nil
  support.awaitOk(function(callback)
    sync.syncAllNodesAndRelations(workspaceState.plugin, {}, callback)
  end)
end

T["sync: a changed file is uploaded with its new content"] = function()
  local workspaceState = makeSyncedWorkspace()
  local plugin = workspaceState.plugin
  local path = plugin.workspacePath .. "/" .. CLAIM_PATH
  helpers.writeFile(path, helpers.readFile(path) .. "\nA new paragraph.\n")
  support.awaitOk(function(callback)
    sync.syncDiscourseNodeChanges(
      plugin,
      { [CLAIM_PATH] = { "content" } },
      callback
    )
  end)
  local fullText = readFullText(workspaceState, CLAIM_ID)
  eq(vim.endswith(fullText, "A new paragraph.\n"), true)
end

T["sync: an edit on disk reaches the database through the queue"] = function()
  local workspaceState = makeSyncedWorkspace()
  local plugin = workspaceState.plugin
  pluginModule.saveSettings(plugin, function(settings)
    settings.syncModeEnabled = true
  end)
  fileChangeSync.DEBOUNCE_DELAY_MS = TEST_DEBOUNCE_MS
  fileChangeListener.initialize(plugin)
  fileChangeSync.initialize(plugin)

  local path = plugin.workspacePath .. "/" .. CLAIM_PATH
  helpers.writeFile(path, helpers.readFile(path) .. "\nEdited on disk.\n")
  local hasArrived = vim.wait(QUEUE_TIMEOUT_MS, function()
    local text = readFullText(workspaceState, CLAIM_ID) or ""
    return vim.endswith(text, "Edited on disk.\n")
  end, 500)
  eq(hasArrived, true)
end

T["sync: cleanup deletes the rows of a node deleted locally"] = function()
  local workspaceState = makeSyncedWorkspace()
  local plugin = workspaceState.plugin
  assert(vim.uv.fs_unlink(plugin.workspacePath .. "/" .. CLAIM_PATH))
  support.awaitOk(function(callback)
    sync.initializeSupabaseSync(plugin, callback)
  end)
  eq(#selectRows(workspaceState, "my_contents", {
    select = "id",
    source_local_id = "eq." .. CLAIM_ID,
  }), 2)
  eq(
    support.awaitOk(function(callback)
      orphanedNodes.findOrphans(plugin, callback)
    end),
    { CLAIM_ID }
  )
  local deletedCount = support.awaitOk(function(callback)
    orphanedNodes.cleanupOrphanedNodes(plugin, callback)
  end)
  eq(deletedCount, 1)
  eq(
    selectRows(workspaceState, "my_contents", {
      select = "id",
      source_local_id = "eq." .. CLAIM_ID,
    }),
    {}
  )
  eq(#selectRows(workspaceState, "my_contents", {
    select = "id",
    source_local_id = http.inList({ QUESTION_ID, SOURCE_ID }),
  }), 4)
end

T["sync: negative upsert_concepts ids are row failures"] = function()
  local workspaceState = makeSyncedWorkspace()
  local err = support.await(function(callback)
    syncConcepts.upsertConceptBatches({
      concepts = {
        {
          source_local_id = "orphan-instance",
          name = "Claim",
          author_id = workspaceState.context.userId,
          schema_represented_by_local_id = CLAIM_TYPE_ID,
        },
      },
      supabaseClient = workspaceState.client,
      spaceId = workspaceState.context.spaceId,
    }, callback)
  end)
  eq(err.code, "network")
  eq(
    vim.startswith(
      err.message,
      "upsert_concepts returned row failures for batch 1/1: -"
    ),
    true
  )
end

T["sync: a refused batch carries the server's error as JSON"] = function()
  local workspaceState = makeSyncedWorkspace()
  local err = support.await(function(callback)
    syncConcepts.upsertConceptBatches({
      concepts = { { name = "Claim" } },
      supabaseClient = workspaceState.client,
      spaceId = "none",
    }, callback)
  end)
  eq(
    err.message,
    table.concat({
      "upsert_concepts failed for batch 1/1: {",
      '  "code": "22P02",',
      '  "details": null,',
      '  "hint": null,',
      '  "message": "invalid input syntax for type bigint: \\"none\\""',
      "}",
    }, "\n")
  )
end

T["sync: an embed that is only mentioned is not an attachment"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  helpers.writeFile(workspacePath .. "/secret.png", "x")
  helpers.writeFile(workspacePath .. "/shown.png", "x")
  helpers.writeFile(
    workspacePath .. "/Note.md",
    table.concat({
      "Not `![[secret.png]]`, nor `![x](secret.png)`",
      "%% ![[secret.png]] %%",
      "<!-- ![[secret.png]] -->",
      "",
      "![[shown.png]]",
    }, "\n")
  )
  local file =
    require("discourse-graphs.host.workspace").getFileByPath(plugin, "Note.md")
  local links = vim.tbl_map(function(attachment)
    return attachment.link
  end, nodeAssets.findEmbeddedAttachments(plugin, file))
  eq(links, { "shown.png" })
end

return T
