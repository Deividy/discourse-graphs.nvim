local helpers = dofile("tests/helpers.lua")
local constants = require("discourse-graphs.constants")
local json = require("discourse-graphs.utils.json")
local pluginRegistry = require("discourse-graphs.plugin")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local QUESTION_ID = "node_fX2kQ9wLr7TzN0aVbY3cD"
local SHARED_KEY_COUNT = 5
local SUPPORTS_ID = "relation_Av7QpX2mKe9TzLw4NcR0b"

T["settings: the file is read with defaults for missing keys"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local settings = plugin.settings
  eq(#settings.nodeTypes, 5)
  eq(#settings.relationTypes, 4)
  eq(#settings.discourseRelations, 5)
  eq(settings.nodesFolderPath, "DiscourseGraph")
  eq(settings.nodeTagHotkey, "\\")
  eq(settings.nodeSearchTrigger, "@")
  eq(settings.showHelpMenuStatusBarIcon, false)
  eq(settings.showDiscourseContextOverlay, true)
  eq(settings.userNames["12"], "Ada")
  eq(settings.futureSetting.ratio, 0.25)
end

T["settings: loading takes personal keys out of data.json once"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  local before = helpers.readFile(path)
  local plugin = helpers.getPlugin(workspacePath)
  local afterFirstLoad = helpers.readFile(path)
  eq(afterFirstLoad ~= before, true)
  eq(plugin.settings.nodeSearchTrigger, "@")
  eq(afterFirstLoad:find("nodeSearchTrigger", 1, true), nil)

  pluginRegistry.unload()
  local stats = vim.uv.fs_stat(path)
  helpers.getPlugin(workspacePath)
  eq(helpers.readFile(path), afterFirstLoad)
  eq(vim.uv.fs_stat(path).ino, stats.ino)
end

T["settings: a workspace without data.json gets one on load"] = function()
  local emptyWorkspace = helpers.makeEmptyWorkspace()
  local plugin = helpers.getPlugin(emptyWorkspace)
  local path = workspace.getDataFilePath(emptyWorkspace)
  eq(#plugin.settings.nodeTypes, 4)
  eq(#json.keys(assert(json.decode(helpers.readFile(path)))), SHARED_KEY_COUNT)
end

T["settings: without data.json it gets the upstream defaults"] = function()
  local settings = helpers.getPlugin(helpers.makeEmptyWorkspace()).settings
  local names = vim.tbl_map(function(nodeType)
    return nodeType.name
  end, settings.nodeTypes)
  eq(names, { "Question", "Claim", "Evidence", "Source" })
  eq(settings.nodeTypes[2].format, "CLM - {content}")
  eq(settings.nodeTypes[2].tag, "clm-candidate")
  eq(settings.nodeTypes[4].format, "@{content}")
  eq(settings.nodeTypes[1].id:match("^node_[A-Za-z0-9_-]+$") ~= nil, true)
  eq(settings.relationTypes[4].label, "derived from")
  eq(settings.relationTypes[4].complement, "has derivation")
  eq(settings.relationTypes[1].id:match("^relation_") ~= nil, true)
  eq(#settings.discourseRelations, 4)
  eq(settings.discourseRelations[1].id:match("^rel3_") ~= nil, true)
  eq(settings.discourseRelations[1].sourceId, settings.nodeTypes[3].id)
  eq(settings.discourseRelations[1].destinationId, settings.nodeTypes[1].id)
  eq(settings.syncModeEnabled, false)
  eq(json.encode(settings.spaceNames), "{}")
end

T["settings: defaults of one workspace do not leak into another"] = function()
  local first = helpers.getPlugin(helpers.makeEmptyWorkspace())
  local second = helpers.getPlugin(helpers.makeEmptyWorkspace())
  first.settings.nodeTypes[1].name = "Changed"
  eq(second.settings.nodeTypes[1].name, "Question")
  eq(constants.DEFAULT_SETTINGS.nodeTypes[1].name, "Question")
end

T["settings: the getters find types by id"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(typeUtils.getNodeTypeById(plugin, QUESTION_ID).name, "Question")
  eq(typeUtils.getNodeTypeById(plugin, "node_missing"), nil)
  eq(
    typeUtils.getRelationTypeById(plugin, SUPPORTS_ID).complement,
    "is supported by"
  )
  eq(typeUtils.getRelationTypeById(plugin, "rel_missing"), nil)
  eq(typeUtils.getUserNameById(plugin, 12), "Ada")
  eq(typeUtils.getUserNameById(plugin, 99), "user 99")
end

T["settings: a save keeps every key but the private ones"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  local plugin = helpers.getPlugin(workspacePath)
  local result = pluginRegistry.saveSettings(plugin)
  eq(result.outcome, "written")

  local written = assert(json.decode(helpers.readFile(path)))
  eq(json.keys(written), {
    "nodeTypes",
    "relationTypes",
    "discourseRelations",
    "nodesFolderPath",
    "canvasFolderPath",
    "futureSetting",
  })
  eq(
    json.encode(written.futureSetting),
    '{"nested":[],"note":"\195\169 \\" \226\128\168 \\t tab",'
      .. '"ratio":0.25,"nothing":null}'
  )
  eq(pluginRegistry.saveSettings(plugin).outcome, "written")
end

T["settings: a save changes only what the transform touched"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  local plugin = helpers.getPlugin(workspacePath)
  pluginRegistry.saveSettings(plugin)
  local before = helpers.readFile(path)

  local result = pluginRegistry.saveSettings(plugin, function(settings)
    settings.syncModeEnabled = true
    settings.spaceNames["obsidian:a1b2"] = "Other Vault"
    settings.nodeTypes[1].modified = 1777777777777
  end)
  eq(result.outcome, "written")
  eq(plugin.settings.syncModeEnabled, true)

  local wanted =
    before:gsub('"modified": 1777371323875', '"modified": 1777777777777')
  eq(helpers.readFile(path), wanted)
  local own =
    assert(workspace.readJson(workspace.getLocalDataFilePath(workspacePath)))
  eq(own.syncModeEnabled, true)
  eq(own.spaceNames["obsidian:a1b2"], "Other Vault")
end

T["settings: sync mode in a shared data.json turns nothing on"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  helpers.writeFile(path, '{"syncModeEnabled":true,"username":"Ada"}')
  local settings = helpers.getPlugin(workspacePath).settings
  eq({ settings.syncModeEnabled, settings.username }, { false, nil })
  eq(helpers.readFile(path):find("syncModeEnabled", 1, true), nil)
end

T["settings: the ignore file keeps its own lines"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  local ignorePath = workspacePath .. "/.discourse-graphs/.gitignore"
  helpers.writeFile(ignorePath, "drafts")
  local plugin = helpers.getPlugin(workspacePath)
  for _, name in ipairs({ "Ada", "Grace" }) do
    pluginRegistry.saveSettings(plugin, function(settings)
      settings.username = name
    end)
  end
  eq(helpers.readFile(ignorePath), "drafts\nlocal.json\n")
end

T["settings: the home folder holds no data"] = function()
  local home = helpers.makeTemporaryFolder()
  local original = vim.env.HOME
  vim.env.HOME = home
  local plugin, err = pluginRegistry.getPlugin(home .. "/todo.md")
  vim.env.HOME = original
  eq(plugin, nil)
  eq(err.code, "invalidArgument")
  eq(workspace.exists(home .. "/.discourse-graphs"), false)
end

T["settings: a password in data.json is dropped when it is read"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  eq(helpers.readFile(path):find("spacePassword", 1, true) ~= nil, true)
  local plugin = helpers.getPlugin(workspacePath)
  eq(plugin.settings.spacePassword, nil)
  eq(helpers.readFile(path):find("spacePassword", 1, true), nil)
  eq(helpers.readFile(path):find("accountLocalId", 1, true), nil)
end

T["settings: a save keeps what another program wrote"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  local plugin = helpers.getPlugin(workspacePath)

  local edited = helpers.readFile(path):gsub(
    '"nodesFolderPath": "DiscourseGraph"',
    '"nodesFolderPath": "Nodes"'
  )
  helpers.writeFile(path, edited)
  eq(helpers.getPlugin(workspacePath), plugin)
  eq(plugin.settings.nodesFolderPath, "DiscourseGraph")

  pluginRegistry.saveSettings(plugin, function(settings)
    settings.showIdsInFrontmatter = false
  end)
  local written = assert(workspace.readJson(path))
  eq(written.nodesFolderPath, "Nodes")
  eq(plugin.settings.nodesFolderPath, "Nodes")
  eq(plugin.settings.showIdsInFrontmatter, false)
end

T["settings: missing dates and triple ids are filled"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  helpers.writeFile(
    workspace.getDataFilePath(workspacePath),
    '{"nodeTypes":[{"id":"node_a","name":"A","format":"A - {content}"}],'
      .. '"relationTypes":[],"discourseRelations":[{"sourceId":"node_a",'
      .. '"destinationId":"node_a","relationshipTypeId":"rel_x"}]}'
  )
  local settings = helpers.getPlugin(workspacePath).settings
  eq(settings.nodeTypes[1].created > 1700000000000, true)
  eq(settings.nodeTypes[1].modified, settings.nodeTypes[1].created)
  eq(settings.discourseRelations[1].id:match("^rel3_") ~= nil, true)
  eq(#settings.relationTypes, 0)
end

T["settings: a malformed data.json is reported and kept"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  for _, content in ipairs({ '{"nodeTypes": [', "[1, 2]" }) do
    helpers.writeFile(path, content)
    local plugin, err = pluginRegistry.getPlugin(workspacePath .. "/a.md")
    eq(plugin, nil)
    eq(err ~= nil, true)
    eq(helpers.readFile(path), content)
  end
end

T["settings: null, empty and zero dates and ids are filled"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  helpers.writeFile(
    workspace.getDataFilePath(workspacePath),
    '{"nodeTypes":[{"id":"a","created":null,"modified":""}],'
      .. '"relationTypes":[{"id":"b","created":0,"modified":7}],'
      .. '"discourseRelations":[{"id":null,"created":7,"modified":7}]}'
  )
  local settings = helpers.getPlugin(workspacePath).settings
  eq(settings.nodeTypes[1].created > 1700000000000, true)
  eq(settings.nodeTypes[1].modified, settings.nodeTypes[1].created)
  eq(settings.relationTypes[1].created > 1700000000000, true)
  eq(settings.relationTypes[1].modified, 7)
  eq(settings.discourseRelations[1].id:match("^rel3_") ~= nil, true)
end

T["settings: a save refreshes the tag colours"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local refreshed = {}
  helpers.standIn("utils.tagNodeHandler", {
    refreshDiscourseTagColors = function(target)
      table.insert(refreshed, target)
    end,
  })
  pluginRegistry.saveSettings(plugin)
  eq(#refreshed, 1)
  eq(refreshed[1], plugin)
end

T["settings: a save never writes over a damaged file"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  local plugin = helpers.getPlugin(workspacePath)
  helpers.writeFile(path, "{ not json")
  eq(pluginRegistry.saveSettings(plugin).outcome, "unreadable")
  eq(helpers.readFile(path), "{ not json")
end

T["settings: a null data.json is treated as no data"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  local path = workspace.getDataFilePath(workspacePath)
  helpers.writeFile(path, "null")
  local plugin = helpers.getPlugin(workspacePath)
  eq(#plugin.settings.nodeTypes, 4)
  eq(#assert(workspace.readJson(path)).nodeTypes, 4)
end

T["type utils: import sources are read from the rid"] = function()
  local rid = "orn:obsidian.note:a1b2c3d4e5f60718/019d7380-1f2a"
  eq(typeUtils.getImportInfo(nil), { isImported = false })
  eq(typeUtils.getImportInfo(rid), {
    isImported = true,
    spaceUri = "obsidian:a1b2c3d4e5f60718",
    sourceLocalId = "019d7380-1f2a",
  })
  eq(typeUtils.getAndFormatImportSource(rid), "Workspace a1b2c3d4...")
  eq(
    typeUtils.getAndFormatImportSource(rid, {
      ["obsidian:a1b2c3d4e5f60718"] = "Other Vault",
    }),
    "Other Vault"
  )
  eq(
    typeUtils.formatImportSource("https://example.test/space"),
    "https://example.test/space"
  )
  eq(typeUtils.formatImportSource("roam:graph"), "roam: graph")
  eq(typeUtils.formatImportSource("odd"), "odd")
end

T["type utils: rids go to a space and an id and back"] = function()
  local rid = require("discourse-graphs.utils.rid")
  eq(
    rid.spaceUriAndLocalIdToRid("obsidian:abc", "id-1", "note"),
    "orn:obsidian.note:abc/id-1"
  )
  eq(
    rid.spaceUriAndLocalIdToRid("https://x.test/s", "id-1", "note"),
    "https://x.test/s/id-1"
  )
  eq(rid.ridToSpaceUriAndLocalId("orn:obsidian.note:abc/id-1"), {
    spaceUri = "obsidian:abc",
    sourceLocalId = "id-1",
  })
  eq(
    rid.ridToSpaceUriAndLocalId("orn:obsidian:abc/id-1").spaceUri,
    "obsidian:abc"
  )
  eq(rid.ridToSpaceUriAndLocalId("https://x.test/s/id-1"), {
    spaceUri = "https://x.test/s",
    sourceLocalId = "id-1",
  })
  eq(rid.isRid("orn:obsidian.note:abc/id-1"), true)
  eq(rid.isRid("019d7380-1f2a"), false)
  MiniTest.expect.error(function()
    rid.spaceUriAndLocalIdToRid("nocolon", "id", "note")
  end)
end

T["type utils: imported schemas are provisional until accepted"] = function()
  local imported = { importedFromRid = "orn:obsidian.schema:abc/x" }
  local accepted =
    { importedFromRid = imported.importedFromRid, status = "accepted" }
  eq(typeUtils.isAcceptedSchema({}), true)
  eq(typeUtils.isAcceptedSchema(imported), false)
  eq(typeUtils.isAcceptedSchema(accepted), true)
  eq(typeUtils.isProvisionalSchema({}), false)
  eq(typeUtils.isProvisionalSchema(imported), true)
  eq(typeUtils.isProvisionalSchema(accepted), false)

  local groups = typeUtils.groupByImportSource({ {}, imported, accepted })
  eq(#groups["local"], 1)
  eq(#groups.imported, 2)
  eq(groups.showLocalHeading, true)
  eq(typeUtils.groupByImportSource({ {} }).showLocalHeading, false)
end

T["type utils: repeated labels and complements are flagged"] = function()
  local relationTypes = {
    { id = "a", label = "supports", complement = "is supported by" },
    { id = "b", label = "supports", complement = "backs" },
    { id = "c", label = "informs", complement = "backs" },
    { id = "", label = "supports", complement = "x" },
  }
  eq(typeUtils.isCompleteRelationType(relationTypes[1]), true)
  eq(typeUtils.isCompleteRelationType(relationTypes[4]), false)
  eq(typeUtils.getRelationTypeErrors(relationTypes), {
    [1] = 'Duplicate label "supports"',
    [2] = 'Duplicate label "supports"',
    [3] = 'Duplicate complement "backs"',
  })
end

T["settings: a save keeps what another Neovim wrote in local.json"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local path = workspacePath .. "/.discourse-graphs/local.json"
  local own = vim.json.decode(helpers.readFile(path))
  own.username = "Grace"
  helpers.writeFile(path, vim.json.encode(own))
  pluginRegistry.saveSettings(plugin, function(settings)
    settings.showIdsInFrontmatter = true
  end)
  eq(vim.json.decode(helpers.readFile(path)).username, "Grace")
end

return T
