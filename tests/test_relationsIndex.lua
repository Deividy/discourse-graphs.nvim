local helpers = dofile("tests/helpers.lua")
local fileChangeListener = require("discourse-graphs.host.fileChangeListener")
local json = require("discourse-graphs.lib.json")
local relationsEndpointIndex =
  require("discourse-graphs.relations.relationsEndpointIndex")
local relationsIndex = require("discourse-graphs.relations.relationsIndex")
local storeNewRelation = require("discourse-graphs.relations.storeNewRelation")

local eq = MiniTest.expect.equality

local WAIT_TIMEOUT_MS = 15000

local loadedPlugins = {}

local restore = function()
  for _, plugin in ipairs(loadedPlugins) do
    relationsIndex.unload(plugin)
    fileChangeListener.unload(plugin)
  end
  loadedPlugins = {}
  helpers.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local CLAIM_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local QUESTION_ID = "019d7372-cabd-7711-9949-64e7118e47ba"
local SOURCE_ID = "019d7372-cae0-7c15-8f3e-5b2d9a40c7e1"
local OPPOSES = "relation_Bd3WnY8sJf1UxMv6PgT5c"

local getPlugin = function(workspacePath)
  local plugin = helpers.getPlugin(workspacePath)
  table.insert(loadedPlugins, plugin)
  return plugin
end

local listIds = function(relations)
  return vim.tbl_map(function(relation)
    return relation.id
  end, relations)
end

local makeRelations = function()
  return json.object({
    a = { id = "a", source = "x", destination = "y" },
    b = { id = "b", source = "y", destination = "z" },
    c = { id = "c", source = "x", destination = "x" },
    d = { id = "d", source = "", destination = "z" },
  }, { "a", "b", "c", "d" })
end

T["endpoint index: relations are filed under both ends"] = function()
  local index = relationsEndpointIndex.buildEndpointIndex(makeRelations())
  eq(listIds(index.x), { "a", "c" })
  eq(listIds(index.y), { "a", "b" })
  eq(listIds(index.z), { "b", "d" })
  eq(index[""], nil)
end

T["endpoint index: a self relation is filed once"] = function()
  local index = relationsEndpointIndex.buildEndpointIndex(makeRelations())
  eq(#vim.tbl_filter(function(relation)
    return relation.id == "c"
  end, index.x), 1)
end

T["endpoint index: collecting dedupes a relation matched twice"] = function()
  local index = relationsEndpointIndex.buildEndpointIndex(makeRelations())
  local collected = relationsEndpointIndex.collectRelations({
    index = index,
    endpointIds = { "x", "y", "unknown" },
  })
  eq(listIds(collected), { "a", "c", "b" })
end

T["relations index: before loading there are no relations"] = function()
  local plugin = getPlugin(helpers.makeWorkspace())
  eq(relationsIndex.getVersion(plugin), 0)
  eq(relationsIndex.getRelationsForEndpointIds(plugin, { CLAIM_ID }), {})
end

T["relations index: initialize loads and bumps the version"] = function()
  local plugin = getPlugin(helpers.makeWorkspace())
  relationsIndex.initialize(plugin)
  eq(relationsIndex.getVersion(plugin), 1)
  eq(#relationsIndex.getRelationsForEndpointIds(plugin, { CLAIM_ID }), 5)
  eq(#relationsIndex.getRelationsForEndpointIds(plugin, { SOURCE_ID }), 2)
end

T["relations index: loading again unchanged keeps the version"] = function()
  local plugin = getPlugin(helpers.makeWorkspace())
  relationsIndex.initialize(plugin)
  relationsIndex.ensureLoaded(plugin)
  eq(relationsIndex.getVersion(plugin), 1)
end

T["relations index: a write by the store notifies subscribers"] = function()
  local plugin = getPlugin(helpers.makeWorkspace())
  relationsIndex.initialize(plugin)
  local calls = 0
  relationsIndex.onChange(plugin, function()
    calls = calls + 1
  end)
  storeNewRelation.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = QUESTION_ID,
    destination = SOURCE_ID,
  })
  eq(calls, 1)
  eq(relationsIndex.getVersion(plugin), 2)
  eq(#relationsIndex.getRelationsForEndpointIds(plugin, { SOURCE_ID }), 3)
end

T["relations index: an unsubscribed subscriber is not called"] = function()
  local plugin = getPlugin(helpers.makeWorkspace())
  relationsIndex.initialize(plugin)
  local calls = 0
  local unsubscribe = relationsIndex.onChange(plugin, function()
    calls = calls + 1
  end)
  unsubscribe()
  relationsIndex.invalidate(plugin)
  eq(calls, 0)
end

local OTHER_RELATIONS = json.encode({
  version = 1,
  lastModified = 9,
  relations = { other = { id = "other", source = "p", destination = "q" } },
})

T["relations index: a change on disk comes with the file event"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = getPlugin(workspacePath)
  fileChangeListener.initialize(plugin)
  relationsIndex.initialize(plugin)
  local claimRelations =
    listIds(relationsIndex.getRelationsForEndpointIds(plugin, { CLAIM_ID }))
  vim.wait(fileChangeListener.WATCH_SETTLE_DELAY_MS + 100, function()
    return false
  end)
  helpers.writeFile(
    workspacePath .. "/.discourse-graphs/relations.json",
    OTHER_RELATIONS
  )
  eq(
    listIds(relationsIndex.getRelationsForEndpointIds(plugin, { CLAIM_ID })),
    claimRelations
  )
  local isReloaded = vim.wait(WAIT_TIMEOUT_MS, function()
    return #relationsIndex.getRelationsForEndpointIds(plugin, { "p" }) == 1
  end, 10)
  eq(isReloaded, true)
  eq(relationsIndex.getRelationsForEndpointIds(plugin, { CLAIM_ID }), {})
end

T["relations index: gaining focus does not read the file again"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = getPlugin(workspacePath)
  relationsIndex.initialize(plugin)
  helpers.writeFile(
    workspacePath .. "/.discourse-graphs/relations.json",
    OTHER_RELATIONS
  )
  vim.api.nvim_exec_autocmds("FocusGained", {})
  relationsIndex.ensureLoaded(plugin)
  eq(relationsIndex.getVersion(plugin), 1)
  eq(relationsIndex.getRelationsForEndpointIds(plugin, { "p" }), {})
end

T["relations index: a deleted relations.json empties the snapshot"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = getPlugin(workspacePath)
  relationsIndex.initialize(plugin)
  vim.uv.fs_unlink(workspacePath .. "/.discourse-graphs/relations.json")
  relationsIndex.invalidate(plugin)
  eq(relationsIndex.getRelationsForEndpointIds(plugin, { CLAIM_ID }), {})
end

T["relations index: unloading drops snapshot and subscribers"] = function()
  local plugin = getPlugin(helpers.makeWorkspace())
  relationsIndex.initialize(plugin)
  local calls = 0
  relationsIndex.onChange(plugin, function()
    calls = calls + 1
  end)
  relationsIndex.unload(plugin)
  eq(relationsIndex.getRelationsForEndpointIds(plugin, { CLAIM_ID }), {})
  relationsIndex.invalidate(plugin)
  eq(calls, 0)
end

return T
