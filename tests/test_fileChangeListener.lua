local helpers = dofile("tests/helpers.lua")
local fileChangeListener = require("discourse-graphs.utils.fileChangeListener")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local TEST_DEBOUNCE_DELAY_MS = 40
local TEST_SETTLE_DELAY_MS = 100
local SETTLE_MARGIN_MS = 50
local WAIT_TIMEOUT_MS = 5000
local WAIT_INTERVAL_MS = 10
local QUIET_PERIOD_MS = 400
local NOTE_PATH = "Notes/Plain note.md"
local DEFAULT_DEBOUNCE_DELAY_MS = fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS
local DEFAULT_SETTLE_DELAY_MS = fileChangeListener.WATCH_SETTLE_DELAY_MS

local watchedPlugins = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS = TEST_DEBOUNCE_DELAY_MS
      fileChangeListener.WATCH_SETTLE_DELAY_MS = TEST_SETTLE_DELAY_MS
    end,
    post_case = function()
      for _, plugin in ipairs(watchedPlugins) do
        fileChangeListener.unload(plugin)
      end
      watchedPlugins = {}
      fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS = DEFAULT_DEBOUNCE_DELAY_MS
      fileChangeListener.WATCH_SETTLE_DELAY_MS = DEFAULT_SETTLE_DELAY_MS
      helpers.cleanup()
    end,
  },
})

local watch = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local changes = {}
  fileChangeListener.onChange(plugin, function(change)
    table.insert(changes, change)
  end)
  fileChangeListener.initialize(plugin)
  table.insert(watchedPlugins, plugin)
  vim.wait(TEST_SETTLE_DELAY_MS + SETTLE_MARGIN_MS, function()
    return false
  end, WAIT_INTERVAL_MS)
  return plugin, changes
end

local waitFor = function(isDone)
  return vim.wait(WAIT_TIMEOUT_MS, isDone, WAIT_INTERVAL_MS)
end

local waitForCount = function(changes, count)
  eq(
    waitFor(function()
      return #changes >= count
    end),
    true
  )
end

local stayQuiet = function()
  vim.wait(QUIET_PERIOD_MS, function()
    return false
  end, WAIT_INTERVAL_MS)
end

local appendTo = function(plugin, filePath, text)
  local path = vim.fs.joinpath(plugin.workspacePath, filePath)
  helpers.writeFile(path, helpers.readFile(path) .. text)
end

T["watcher: a note changed on disk reaches the subscriber"] = function()
  local plugin, changes = watch()
  appendTo(plugin, NOTE_PATH, "\nA new line.\n")
  waitForCount(changes, 1)
  eq(changes, { { filePath = NOTE_PATH, changeTypes = { "content" } } })
end

T["watcher: a new note is a title and a content change"] = function()
  local plugin, changes = watch()
  helpers.writeFile(plugin.workspacePath .. "/Notes/Fresh note.md", "Hello\n")
  waitForCount(changes, 1)
  eq(changes, {
    { filePath = "Notes/Fresh note.md", changeTypes = { "title", "content" } },
  })
end

T["watcher: a deleted note is delivered as deleted"] = function()
  local plugin, changes = watch()
  assert(vim.uv.fs_unlink(vim.fs.joinpath(plugin.workspacePath, NOTE_PATH)))
  waitForCount(changes, 1)
  eq(changes, { { filePath = NOTE_PATH, changeTypes = {}, isDeleted = true } })
end

T["watcher: a rename on disk is a title change with its old path"] = function()
  local plugin, changes = watch()
  local newPath = "Notes/Renamed note.md"
  assert(
    vim.uv.fs_rename(
      vim.fs.joinpath(plugin.workspacePath, NOTE_PATH),
      vim.fs.joinpath(plugin.workspacePath, newPath)
    )
  )
  waitForCount(changes, 1)
  stayQuiet()
  eq(changes, {
    { filePath = newPath, changeTypes = { "title" }, oldPath = NOTE_PATH },
  })
end

T["watcher: relations and settings files are covered"] = function()
  local plugin, changes = watch()
  local dataFilePath = workspace.toWorkspaceRelativePath(
    plugin,
    workspace.getDataFilePath(plugin.workspacePath)
  )
  local filePaths = { ".discourse-graphs/relations.json", dataFilePath }
  for _, filePath in ipairs(filePaths) do
    appendTo(plugin, filePath, "\n")
  end
  waitForCount(changes, #filePaths)

  local delivered = vim.tbl_map(function(change)
    return change.filePath
  end, changes)
  table.sort(delivered)
  table.sort(filePaths)
  eq(delivered, filePaths)
end

T["watcher: hidden folders and other file types are ignored"] = function()
  local plugin, changes = watch()
  helpers.writeFile(plugin.workspacePath .. "/.trash/Gone.md", "Gone\n")
  helpers.writeFile(plugin.workspacePath .. "/Notes/data.csv", "a,b\n")
  helpers.writeFile(
    plugin.workspacePath .. "/.discourse-graphs/other.json",
    "{}\n"
  )
  helpers.writeFile(plugin.workspacePath .. "/Notes/Sentinel.md", "Seen\n")
  waitForCount(changes, 1)
  stayQuiet()
  eq(#changes, 1)
  eq(changes[1].filePath, "Notes/Sentinel.md")
end

T["watcher: changes to one path inside the debounce are merged"] = function()
  local plugin, changes = watch()
  fileChangeListener.LOCAL_DEBOUNCE_DELAY_MS = QUIET_PERIOD_MS
  local bufnr =
    helpers.editFile(vim.fs.joinpath(plugin.workspacePath, NOTE_PATH))
  for line = 1, 3 do
    vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "Line " .. line })
    vim.cmd("silent write")
  end
  eq(#changes, 0)
  waitForCount(changes, 1)
  stayQuiet()
  eq(changes, { { filePath = NOTE_PATH, changeTypes = { "content" } } })
end

T["watcher: a change queued during its processing is delivered"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local bufnr =
    helpers.editFile(vim.fs.joinpath(plugin.workspacePath, NOTE_PATH))
  local changes = {}
  fileChangeListener.onChange(plugin, function(change)
    table.insert(changes, change)
    if #changes > 1 then
      return
    end
    vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "Written while" })
    vim.api.nvim_buf_call(bufnr, function()
      vim.cmd("silent write")
    end)
  end)
  fileChangeListener.initialize(plugin)
  table.insert(watchedPlugins, plugin)

  vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "First edit" })
  vim.cmd("silent write")
  waitForCount(changes, 2)
  stayQuiet()

  eq(#changes, 2)
  eq(changes[2], { filePath = NOTE_PATH, changeTypes = { "content" } })
end

T["watcher: a failing subscriber does not stop the others"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local changes = {}
  fileChangeListener.onChange(plugin, function()
    error("subscriber broke")
  end)
  fileChangeListener.onChange(plugin, function(change)
    table.insert(changes, change)
  end)
  fileChangeListener.initialize(plugin)
  table.insert(watchedPlugins, plugin)

  local notices = helpers.captureNotices(function()
    appendTo(plugin, NOTE_PATH, "\nMore.\n")
    waitForCount(changes, 1)
  end)
  eq(#changes, 1)
  eq(notices[1]:find("File change subscriber failed", 1, true) ~= nil, true)
end

T["watcher: an unsubscribed subscriber gets nothing more"] = function()
  local plugin, changes = watch()
  local others = {}
  local unsubscribe = fileChangeListener.onChange(plugin, function(change)
    table.insert(others, change)
  end)
  appendTo(plugin, NOTE_PATH, "\nOne.\n")
  waitForCount(changes, 1)
  eq(#others, 1)

  unsubscribe()
  appendTo(plugin, NOTE_PATH, "\nTwo, longer.\n")
  waitForCount(changes, 2)
  eq(#others, 1)
end

T["watcher: nothing is delivered after unload"] = function()
  local plugin, changes = watch()
  fileChangeListener.unload(plugin)
  appendTo(plugin, NOTE_PATH, "\nUnseen.\n")
  stayQuiet()
  eq(changes, {})
end

return T
