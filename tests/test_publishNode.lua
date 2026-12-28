local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local groupAccess = require("discourse-graphs.sync.groupAccess")
local groups = require("discourse-graphs.sync.groups")
local http = require("discourse-graphs.lib.http")
local nodeAssets = require("discourse-graphs.sync.syncPublishedNodeAssets")
local publishGroupSelection =
  require("discourse-graphs.sync.publishGroupSelection")
local PublishGroupSuggestModal =
  require("discourse-graphs.sync.PublishGroupSuggestModal")
local publishNewRelation = require("discourse-graphs.sync.publishNewRelation")
local publishNode = require("discourse-graphs.sync.publishNode")
local publishRelations = require("discourse-graphs.sync.publishRelations")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local storeNewRelation = require("discourse-graphs.relations.storeNewRelation")
local storeNewRelation = require("discourse-graphs.relations.storeNewRelation")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality
local originalHttp = vim.tbl_extend("force", {}, http)
local originalClient = supabaseContext.getLoggedInClient
local originalContext = supabaseContext.getSupabaseContext
local originalGroupIds = groups.getAvailableGroupIds

local cleanup = function()
  for name, fn in pairs(originalHttp) do
    http[name] = fn
  end
  supabaseContext.getLoggedInClient = originalClient
  supabaseContext.getSupabaseContext = originalContext
  groups.getAvailableGroupIds = originalGroupIds
  support.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = cleanup } })

local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local QUESTION_PATH =
  "DiscourseGraph/QUE - What is the airspeed of an unladen swallow.md"
local EVIDENCE_PATH =
  "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local CLAIM_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local QUESTION_ID = "019d7372-cabd-7711-9949-64e7118e47ba"

local getNode = function(plugin, path)
  local file = assert(workspace.getFileByPath(plugin, path))
  return file, assert(frontmatterUtils.getFrontmatter(file))
end

local skipWithoutBackend = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
end

local makeSyncedWorkspace = function()
  support.setup()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local sync = require("discourse-graphs.sync.syncDgNodesToSupabase")
  support.awaitOk(function(callback)
    sync.syncAllNodesAndRelations(plugin, {}, callback)
  end)
  local client = support.awaitOk(function(callback)
    supabaseContext.getLoggedInClient(plugin, callback)
  end)
  local context = support.awaitOk(function(callback)
    supabaseContext.getSupabaseContext(plugin, callback)
  end)
  return plugin, client, context
end

local createGroup = function(client)
  local name = string.format("dg-nvim-test-%d", vim.uv.hrtime())
  support.awaitOk(function(callback)
    http.invoke(client, "create-group", { name = name }, callback)
  end)
  local myGroups = support.awaitOk(function(callback)
    groups.getMyGroups(client, callback)
  end)
  for _, group in ipairs(myGroups) do
    if group.name == name then
      return group.id
    end
  end
  error("The created group is not among my groups")
end

local selectAccessIds = function(client, groupId, spaceId)
  local rows = support.awaitOk(function(callback)
    http.select(client, "ResourceAccess", {
      select = "source_local_id",
      account_uid = "eq." .. groupId,
      space_id = "eq." .. spaceId,
    }, callback)
  end)
  local ids = {}
  for _, row in ipairs(rows) do
    ids[row.source_local_id] = true
  end
  return ids
end

T["publish: published groups keep only strings from a list"] = function()
  eq(
    groupAccess.getPublishedToGroups({ publishedToGroups = { "a", 1, "b" } }),
    { "a", "b" }
  )
  eq(groupAccess.getPublishedToGroups({ publishedToGroups = "a" }), {})
  eq(groupAccess.getPublishedToGroups({}), {})
end

T["publish: picker items start with publish to all groups"] = function()
  local options = publishGroupSelection.withPublishedState(
    { { id = "g1", name = "Lab" }, { id = "g2", name = "Class" } },
    { "g2" }
  )
  local items = publishGroupSelection.buildPublishGroupPickerItems({
    groups = options,
  })
  eq(#items, 3)
  eq(items[1], {
    id = publishGroupSelection.PUBLISH_TO_ALL_ITEM_ID,
    name = "Publish to all groups",
    isPublished = false,
    isPublishToAll = true,
  })
  eq(items[3], { id = "g2", name = "Class", isPublished = true })
  eq(PublishGroupSuggestModal.getItemText(items[3]), "Class (shared)")
  eq(PublishGroupSuggestModal.renderSuggestion(items[3]), "✓ Class")
  eq(PublishGroupSuggestModal.renderSuggestion(items[1]), items[1].name)
end

T["publish: a node without an instance id is refused"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = assert(
    workspace.getFileByPath(
      plugin,
      "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
    )
  )
  local err = support.await(function(callback)
    publishNode.publishNodeToGroup({
      plugin = plugin,
      file = file,
      frontmatter = assert(frontmatterUtils.getFrontmatter(file)),
      myGroup = "11111111-1111-1111-1111-111111111111",
    }, callback)
  end)
  eq(err.message, "Please sync the node first")
end

T["publish: a group the node is shared with is refused again"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file, frontmatter = getNode(plugin, CLAIM_PATH)
  frontmatter.publishedToGroups = { "g1" }
  local err = support.await(function(callback)
    publishGroupSelection.publishNodeToSelectedGroup({
      plugin = plugin,
      file = file,
      frontmatter = frontmatter,
      groupId = "g1",
    }, callback)
  end)
  eq(err.message, "Already shared with this group")
end

T["publish: the picker stops with a notice when unconfigured"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = getNode(plugin, CLAIM_PATH)
  local notices = helpers.captureNotices(function()
    publishGroupSelection.openPublishGroupPicker({
      plugin = plugin,
      file = file,
    })
  end)
  eq(notices, {
    "Set supabaseUrl, supabasePublishableKey, nextApiRoot in the discourse-graphs config to use sync features",
  })
end

T["publish: a workspace with no groups has nothing to publish to"] = function()
  skipWithoutBackend()
  local plugin, client = makeSyncedWorkspace()
  eq(
    support.awaitOk(function(callback)
      groups.getAvailableGroupIds(client, callback)
    end),
    {}
  )
  local file, frontmatter = getNode(plugin, CLAIM_PATH)
  local err = support.await(function(callback)
    publishNode.publishNode(
      { plugin = plugin, file = file, frontmatter = frontmatter },
      callback
    )
  end)
  eq(err.message, "Cannot get group")
end

T["publish: a node published to a group is granted with its type"] = function()
  skipWithoutBackend()
  local plugin, client, context = makeSyncedWorkspace()
  local groupId = createGroup(client)
  local file, frontmatter = getNode(plugin, CLAIM_PATH)

  support.awaitOk(function(callback)
    publishGroupSelection.publishNodeToSelectedGroup({
      plugin = plugin,
      file = file,
      frontmatter = frontmatter,
      groupId = groupId,
    }, callback)
  end)

  local accessIds = selectAccessIds(client, groupId, context.spaceId)
  eq(accessIds[CLAIM_ID], true)
  eq(accessIds[frontmatter.nodeTypeId], true)
  eq(accessIds[QUESTION_ID], nil)
  eq(
    groupAccess.getPublishedToGroups(
      assert(frontmatterUtils.getFrontmatter(file))
    ),
    { groupId }
  )
  local spaceAccess = support.awaitOk(function(callback)
    groups.ensurePartialSpaceAccess({
      client = client,
      groupIds = { groupId },
      spaceId = context.spaceId,
    }, callback)
  end)
  eq(spaceAccess, { existing = { [groupId] = "partial" } })

  local err = support.await(function(callback)
    publishGroupSelection.publishToSelectedGroupWithNotice(
      { plugin = plugin, file = file, groupId = groupId },
      callback
    )
  end)
  eq(err.message, "Already shared with this group")
end

T["publish: publishing both ends grants the relation between them"] = function()
  skipWithoutBackend()
  local plugin, client, context = makeSyncedWorkspace()
  local groupId = createGroup(client)
  local claimFile = getNode(plugin, CLAIM_PATH)
  local questionFile = getNode(plugin, QUESTION_PATH)

  eq(
    support.awaitOk(function(callback)
      publishGroupSelection.publishNodeToAllGroups(
        { plugin = plugin, file = claimFile },
        callback
      )
    end),
    1
  )
  eq(
    support.awaitOk(function(callback)
      publishGroupSelection.publishNodeToAllGroups(
        { plugin = plugin, file = questionFile },
        callback
      )
    end),
    1
  )
  eq(
    support.awaitOk(function(callback)
      publishGroupSelection.publishNodeToAllGroups(
        { plugin = plugin, file = questionFile },
        callback
      )
    end),
    0
  )

  local published = vim.tbl_filter(function(relation)
    return vim.list_contains(relation.publishedToGroupId or {}, groupId)
  end, vim.tbl_values(relationsFile.loadRelations(plugin).relations))
  eq(#published, 1)
  local relation = published[1]
  eq({ relation.source, relation.destination }, { CLAIM_ID, QUESTION_ID })
  local accessIds = selectAccessIds(client, groupId, context.spaceId)
  eq(accessIds[relation.id], true)
  eq(accessIds[relation.type], true)
  eq(accessIds[CLAIM_ID], true)
  eq(accessIds[QUESTION_ID], true)

  local tentative = vim.tbl_extend("force", {}, relation, { tentative = false })
  eq(
    support.awaitOk(function(callback)
      publishNewRelation.publishNewRelation(plugin, tentative, callback)
    end),
    false
  )
  local fresh = vim.tbl_extend("force", {}, relation)
  fresh.publishedToGroupId = { "another-group" }
  local requests = support.captureRequests(function()
    eq(
      support.awaitOk(function(callback)
        publishNewRelation.publishNewRelation(plugin, fresh, callback)
      end),
      true
    )
  end)
  eq(fresh.publishedToGroupId, { "another-group", groupId })
  local grant = requests[#requests]
  eq(vim.startswith(grant.url, "rest/v1/ResourceAccess?columns="), true)
  local grantedIds = vim.tbl_map(function(record)
    return record.source_local_id
  end, vim.json.decode(grant.body))
  eq(#grantedIds, 3)
  eq({ grantedIds[1], grantedIds[2] }, { relation.id, relation.type })
  eq(vim.startswith(grantedIds[3], "rel3_"), true)
end

T["publish: a relation added between published nodes is granted"] = function()
  skipWithoutBackend()
  local plugin, client, context = makeSyncedWorkspace()
  local groupId = createGroup(client)
  for _, path in ipairs({ EVIDENCE_PATH, QUESTION_PATH }) do
    local file = getNode(plugin, path)
    support.awaitOk(function(callback)
      publishGroupSelection.publishNodeToAllGroups(
        { plugin = plugin, file = file },
        callback
      )
    end)
  end

  plugin.settings.syncModeEnabled = true
  local _, evidence = getNode(plugin, EVIDENCE_PATH)
  local params = {
    type = "relation_Ce9ZrK4tHg2VyNb7QhU1d",
    source = evidence.nodeInstanceId,
    destination = QUESTION_ID,
  }
  local added = support.awaitOk(function(callback)
    storeNewRelation.addRelation(plugin, params, callback)
  end)
  eq(added.alreadyExisted, false)

  local stored = relationsFile.loadRelations(plugin).relations[added.id]
  eq(stored.publishedToGroupId, { groupId })
  local accessIds = selectAccessIds(client, groupId, context.spaceId)
  eq(accessIds[added.id], true)
  eq(accessIds[params.type], true)
  local concepts = support.awaitOk(function(callback)
    http.select(client, "my_concepts", {
      select = "is_relation",
      space_id = "eq." .. context.spaceId,
      source_local_id = "eq." .. added.id,
    }, callback)
  end)
  eq(concepts, { { is_relation = true } })
end

T["publish: groups are read for ends with no group in common"] = function()
  skipWithoutBackend()
  local plugin = makeSyncedWorkspace()
  local relation = vim.tbl_filter(function(candidate)
    return candidate.source == CLAIM_ID and candidate.destination == QUESTION_ID
  end, vim.tbl_values(relationsFile.loadRelations(plugin).relations))[1]
  local setGroup = function(path, groupId)
    frontmatterUtils.processFrontMatter(getNode(plugin, path), function(fm)
      fm.publishedToGroups = { groupId }
    end)
  end
  local publish = function()
    return support.captureRequests(function()
      eq(
        support.awaitOk(function(callback)
          publishNewRelation.publishNewRelation(plugin, relation, callback)
        end),
        false
      )
    end)
  end
  setGroup(CLAIM_PATH, "one")
  eq(publish(), {})
  setGroup(QUESTION_PATH, "two")
  local requests = publish()
  eq(#requests, 1)
  eq(vim.startswith(requests[1].url, "rest/v1/group_membership?"), true)
end

T["publish: group management opens the site the API lives on"] = function()
  skipWithoutBackend()
  local plugin = makeSyncedWorkspace()
  require("discourse-graphs").setup({
    supabaseUrl = vim.env.DG_TEST_SUPABASE_URL,
    supabasePublishableKey = vim.env.DG_TEST_SUPABASE_PUBLISHABLE_KEY,
    nextApiRoot = "http://127.0.0.1:3000/preview/api",
  })
  local open = vim.ui.open
  local opened = nil
  vim.ui.open = function(url)
    opened = url
  end
  local err = support.await(function(callback)
    publishGroupSelection.openGroupManagement(plugin, callback)
  end)
  vim.ui.open = open
  eq(err, nil)
  eq(opened:match("^(.-)%?t="), "http://127.0.0.1:3000/auth/token")
  eq(vim.endswith(opened, "&url=/auth/group"), true)
end

local answerRequests = function(rowsByTable)
  local writes = {}
  http.select = function(_, tableName, query, callback)
    local rows = rowsByTable[tableName] or {}
    callback(nil, type(rows) == "function" and rows(query) or rows)
  end
  http.maybeSingle = function(_, tableName, _, callback)
    callback(nil, (rowsByTable[tableName] or {})[1])
  end
  http.upsert = function(_, params, callback)
    table.insert(writes, { table = params.table, values = params.values })
    callback(nil)
  end
  http.delete = function(_, tableName, query, callback)
    table.insert(writes, { table = tableName, deleted = query })
    callback(nil)
  end
  supabaseContext.getLoggedInClient = function(_, callback)
    callback(nil, {})
  end
  supabaseContext.getSupabaseContext = function(_, callback)
    callback(nil, { spaceId = 7 })
  end
  return writes
end

T["publish: access, relations and assets come before the note"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local writes = answerRequests({
    my_contents = { { last_modified = "2020-01-01T00:00:00+00:00" } },
    Concept = { { source_local_id = "schema" } },
  })
  local file, frontmatter = getNode(plugin, CLAIM_PATH)
  local results = {}
  local publish = function()
    publishNode.publishNodeToGroup({
      plugin = plugin,
      file = file,
      frontmatter = frontmatter,
      myGroup = "group-1",
    }, function(err)
      table.insert(results, err or "ok")
    end)
  end
  publish()
  eq(results, { "ok" })
  eq(writes[1].table, "SpaceAccess")
  eq(writes[2].values.source_local_id, CLAIM_ID)
  eq(writes[3].values.source_local_id, frontmatter.nodeTypeId)
  local _, published = getNode(plugin, CLAIM_PATH)
  eq(groupAccess.getPublishedToGroups(published), { "group-1" })

  answerRequests({})
  publish()
  eq(results[2].message, "no data while fetching node")
end

T["publish: relations that cannot be read are not granted"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local writes = answerRequests({})
  local path = workspace.getRelationsFilePath(plugin.workspacePath)
  helpers.writeFile(path, "<<<<<<< HEAD")
  local failure
  publishRelations.publishNodeRelations({
    plugin = plugin,
    client = {},
    nodeId = CLAIM_ID,
    myGroup = "group-1",
    spaceId = 7,
  }, function(err)
    failure = err
  end)
  eq(failure.code, "malformedJson")
  eq(writes, {})
  eq(helpers.readFile(path), "<<<<<<< HEAD")
end

T["publish: a full sync corrects groups and keeps new relations"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local add = function(source, groupIds)
    return storeNewRelation.addRelationNoCheck(plugin, {
      type = "relation_Ce9ZrK4tHg2VyNb7QhU1d",
      source = source,
      destination = QUESTION_ID,
      publishedToGroupId = groupIds,
    })
  end
  local missing, extra = add(CLAIM_ID), add("private", { "group-1" })
  local data = relationsFile.loadRelations(plugin)
  local addedLater
  local writes = answerRequests({
    Concept = { { source_local_id = missing }, { source_local_id = extra } },
    ResourceAccess = function()
      addedLater = addedLater or add("later")
      return { { source_local_id = extra } }
    end,
    SpaceAccess = { { account_uid = "group-1", permissions = "partial" } },
  })
  groups.getAvailableGroupIds = function(_, callback)
    callback(nil, { "group-1" })
  end

  local shared = { publishedToGroups = { "group-1" } }
  local received = {}
  publishRelations.ensurePublishedRelationsAccuracy({
    client = {},
    context = { spaceId = 7 },
    plugin = plugin,
    allNodesById = {
      [CLAIM_ID] = { frontmatter = shared },
      [QUESTION_ID] = { frontmatter = shared },
      private = { frontmatter = {} },
    },
    relationInstancesData = data,
  }, function(err)
    table.insert(received, err or "ok")
  end)

  eq(received, { "ok" })
  eq(writes[1].deleted.source_local_id, http.inList({ extra }))
  eq(writes[2].values[1].source_local_id, missing)
  local relations = relationsFile.loadRelations(plugin).relations
  eq(relations[missing].publishedToGroupId, { "group-1" })
  eq(relations[extra].publishedToGroupId, {})
  eq(type(relations[addedLater]), "table")
end

T["publish: a relation kept in the backend stays shared"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local writes = answerRequests({
    Concept = { { source_local_id = "kept" } },
    ResourceAccess = { { source_local_id = "kept" } },
  })
  groups.getAvailableGroupIds = function(_, callback)
    callback(nil, { "group-1" })
  end
  local received = {}
  publishRelations.ensurePublishedRelationsAccuracy({
    client = {},
    context = { spaceId = 7 },
    plugin = plugin,
    allNodesById = {},
    relationInstancesData = { relations = {} },
    deletesOrphans = false,
  }, function(err)
    table.insert(received, err or "ok")
  end)
  eq(received, { "ok" })
  eq(writes, {})
end

T["publish: a note that cannot be read keeps its files"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local writes = answerRequests({})
  local file = getNode(plugin, CLAIM_PATH)
  assert(vim.uv.fs_unlink(file.absolutePath))
  local sync = require("discourse-graphs.sync.syncDgNodesToSupabase")
  local failure
  nodeAssets.syncPublishedNodeAssets({
    plugin = plugin,
    client = {},
    nodeId = CLAIM_ID,
    spaceId = 7,
    file = file,
  }, function(err)
    failure = err
  end)
  eq(failure ~= nil, true)
  eq(writes, {})
end

return T
