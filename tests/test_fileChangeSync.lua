local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local fileChangeSync = require("discourse-graphs.utils.fileChangeSync")
local pluginModule = require("discourse-graphs.plugin")
local sync = require("discourse-graphs.utils.syncDgNodesToSupabase")

local eq = MiniTest.expect.equality

local MODULE_NAME = "discourse-graphs.utils.fileChangeListener"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local PLAIN_PATH = "Notes/Plain note.md"
local IMPORTED_PATH = "import/Other Vault/CLM - Imported claim.md"
local TEST_DEBOUNCE_MS = 20
local WAIT_MS = 2000
local upstreamDebounceMs = fileChangeSync.DEBOUNCE_DELAY_MS
local upstreamSync = sync.syncDiscourseNodeChanges
local upstreamCleanup = sync.cleanupOrphanedNodes
local realListener = package.loaded[MODULE_NAME]
local plugins = {}

local restore = function()
  for _, plugin in ipairs(plugins) do
    fileChangeSync.unload(plugin)
  end
  plugins = {}
  fileChangeSync.DEBOUNCE_DELAY_MS = upstreamDebounceMs
  sync.syncDiscourseNodeChanges = upstreamSync
  sync.cleanupOrphanedNodes = upstreamCleanup
  package.loaded[MODULE_NAME] = realListener
  support.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local start = function(options)
  local settings = options or {}
  require("discourse-graphs").setup({
    supabaseUrl = "http://127.0.0.1:54321",
    supabasePublishableKey = "publishable",
    nextApiRoot = "http://127.0.0.1:3000/api",
  })
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  table.insert(plugins, plugin)
  pluginModule.saveSettings(plugin, function(stored)
    stored.syncModeEnabled = settings.syncModeEnabled ~= false
  end)

  local harness = { plugin = plugin, synced = {}, pending = {}, cleanups = 0 }
  package.loaded[MODULE_NAME] = {
    LOCAL_DEBOUNCE_DELAY_MS = settings.listenerDelayMs,
    onChange = function(_, subscriber)
      harness.emit = subscriber
      return function()
        harness.emit = nil
      end
    end,
  }
  sync.syncDiscourseNodeChanges = function(_, changeTypesByPath, callback)
    table.insert(harness.synced, changeTypesByPath)
    if settings.holdUploads then
      table.insert(harness.pending, callback)
      return
    end
    callback(nil)
  end
  sync.cleanupOrphanedNodes = function(_, callback)
    harness.cleanups = harness.cleanups + 1
    callback(nil, 0)
  end
  fileChangeSync.DEBOUNCE_DELAY_MS = TEST_DEBOUNCE_MS
  fileChangeSync.initialize(plugin)
  return harness
end

local waitFor = function(isDone)
  return vim.wait(WAIT_MS, isDone, 5)
end

local settle = function()
  vim.wait(TEST_DEBOUNCE_MS * 5, function()
    return false
  end, 5)
end

T["queue: syncs a change queued while its path is processed"] = function()
  local harness = start({ holdUploads = true })
  harness.emit({ filePath = CLAIM_PATH, changeTypes = { "content" } })
  eq(
    waitFor(function()
      return #harness.pending == 1
    end),
    true
  )

  harness.emit({ filePath = CLAIM_PATH, changeTypes = { "content" } })
  table.remove(harness.pending, 1)(nil)
  eq(
    waitFor(function()
      return #harness.pending == 1
    end),
    true
  )
  table.remove(harness.pending, 1)(nil)

  eq(harness.synced, {
    { [CLAIM_PATH] = { "content" } },
    { [CLAIM_PATH] = { "content" } },
  })
end

T["queue: changes to one path merge into one upload"] = function()
  local harness = start()
  harness.emit({ filePath = CLAIM_PATH, changeTypes = { "content" } })
  harness.emit({
    filePath = CLAIM_PATH,
    changeTypes = { "title" },
    oldPath = "DiscourseGraph/CLM - Old name.md",
  })
  eq(#harness.synced, 0)
  eq(
    waitFor(function()
      return #harness.synced == 1
    end),
    true
  )
  eq(harness.synced, { { [CLAIM_PATH] = { "content", "title" } } })
end

T["queue: a failed upload is dropped and the next path still goes"] = function()
  local harness = start()
  vim.cmd("messages clear")
  local errors = require("discourse-graphs.utils.errors")
  sync.syncDiscourseNodeChanges = function(_, changeTypesByPath, callback)
    table.insert(harness.synced, changeTypesByPath)
    callback(errors.new("network", "refused"))
  end
  harness.emit({ filePath = CLAIM_PATH, changeTypes = { "content" } })
  harness.emit({
    filePath = "Sources/@python1975Grail.md",
    changeTypes = { "content" },
  })
  eq(
    waitFor(function()
      return #harness.synced == 2
    end),
    true
  )
  settle()
  eq(#harness.synced, 2)
  local added = vim.api.nvim_exec2("messages", { output = true }).output
  eq(
    added:find(
      string.format("Error processing file %s, will retry later:", CLAIM_PATH),
      1,
      true
    ) ~= nil,
    true
  )
end

T["queue: notes and imported nodes are never uploaded"] = function()
  local harness = start()
  harness.emit({ filePath = PLAIN_PATH, changeTypes = { "content" } })
  harness.emit({ filePath = IMPORTED_PATH, changeTypes = { "content" } })
  harness.emit({ filePath = "relations.json", changeTypes = { "content" } })
  settle()
  eq(harness.synced, {})
end

T["queue: any truthy importedFromRid keeps a node out"] = function()
  local harness = start()
  local path = "DiscourseGraph/CLM - Odd import.md"
  local write = function(value)
    helpers.writeFile(
      harness.plugin.workspacePath .. "/" .. path,
      string.format(
        "---\nnodeTypeId: node_Hq8-mPz4RtUe1WsXoK6Jv\n"
          .. "importedFromRid: %s\n---\nBody.\n",
        value
      )
    )
    harness.emit({ filePath = path, changeTypes = { "content" } })
    settle()
  end
  for _, value in ipairs({ "7", "true", "\n  - orn:a:b/c" }) do
    write(value)
    eq({ value, #harness.synced }, { value, 0 })
  end
  for index, value in ipairs({ '""', "0", "false" }) do
    write(value)
    eq({ value, #harness.synced }, { value, index })
  end
end

T["queue: the listener's delay counts towards the five seconds"] = function()
  local harness = start({ listenerDelayMs = 400 })
  fileChangeSync.DEBOUNCE_DELAY_MS = 500
  vim.uv.update_time()
  local startedAt = vim.uv.hrtime()
  harness.emit({ filePath = CLAIM_PATH, changeTypes = { "content" } })
  eq(
    waitFor(function()
      return #harness.synced == 1
    end),
    true
  )
  local elapsedMs = (vim.uv.hrtime() - startedAt) / 1e6
  eq(elapsedMs >= 90 and elapsedMs < 400, true)
end

T["queue: a created file that becomes a node later is sent whole"] = function()
  local harness = start()
  local path = "DiscourseGraph/CLM - Fresh.md"
  helpers.writeFile(harness.plugin.workspacePath .. "/" .. path, "Body.\n")
  harness.emit({ filePath = path, changeTypes = { "title", "content" } })
  settle()
  eq(harness.synced, {})

  helpers.writeFile(
    harness.plugin.workspacePath .. "/" .. path,
    "---\nnodeTypeId: node_Hq8-mPz4RtUe1WsXoK6Jv\n---\nBody.\n"
  )
  harness.emit({ filePath = path, changeTypes = { "content" } })
  eq(
    waitFor(function()
      return #harness.synced == 1
    end),
    true
  )
  eq(harness.synced, { { [path] = { "content", "title" } } })
end

T["queue: a deleted note deletes nothing from the database"] = function()
  local harness = start()
  harness.emit({ filePath = PLAIN_PATH, changeTypes = {}, isDeleted = true })
  settle()
  eq(harness.cleanups, 0)
  eq(harness.synced, {})
end

T["queue: nothing is subscribed while sync mode is off"] = function()
  local harness = start({ syncModeEnabled = false })
  eq(harness.emit, nil)
end

return T
