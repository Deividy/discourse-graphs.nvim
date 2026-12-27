local errors = require("discourse-graphs.utils.errors")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

M.LOCAL_DEBOUNCE_DELAY_MS = 300
M.WATCH_SETTLE_DELAY_MS = 200

local MARKDOWN_SUFFIX = ".md"
local RECURSIVE_WATCH_SYSTEMS = { Darwin = true, Windows_NT = true }
local AUGROUP_PREFIX = "DiscourseGraphsFileChangeListener"
local BUFFER_EVENTS =
  { "BufWritePost", "BufFilePre", "BufFilePost", "BufDelete" }
local CREATE_CHANGE_TYPES = { "title", "content" }

---@alias ChangeType "title" | "content"

---@class FileChange
---@field filePath string
---@field changeTypes ChangeType[]
---@field oldPath? string
---@field isDeleted? boolean

---@class QueuedChange: FileChange
---@field createdToken? string
---@field deletedToken? string

---@alias FileChangeSubscriber fun(change: FileChange)

---@class FileChangeListenerState
---@field plugin DiscourseGraphPlugin
---@field changeQueue table<string, QueuedChange>
---@field queueOrder string[]
---@field subscribers FileChangeSubscriber[]
---@field knownFiles table<string, string>
---@field specialPaths table<string, boolean>
---@field watchers table<string, uv.uv_fs_event_t>
---@field debounceTimer? uv.uv_timer_t
---@field settleTimer? uv.uv_timer_t
---@field rescanTimer? uv.uv_timer_t
---@field isProcessing boolean
---@field isWatching boolean
---@field augroup? integer

---@type table<string, FileChangeListenerState>
local statesByWorkspacePath = {}

local toRelativePath = function(state, path)
  return workspace.toWorkspaceRelativePath(state.plugin, path)
end

local toAbsolutePath = function(state, filePath)
  return vim.fs.joinpath(state.plugin.workspacePath, filePath)
end

local makeSpecialPaths = function(plugin)
  local paths = {
    workspace.getRelationsFilePath(plugin.workspacePath),
    workspace.getDataFilePath(plugin.workspacePath),
    workspace.getLocalDataFilePath(plugin.workspacePath),
  }
  local specialPaths = {}
  for _, path in ipairs(paths) do
    specialPaths[workspace.toWorkspaceRelativePath(plugin, path)] = true
  end
  return specialPaths
end

local getState = function(plugin)
  local state = statesByWorkspacePath[plugin.workspacePath]
  if not state then
    state = {
      plugin = plugin,
      changeQueue = {},
      queueOrder = {},
      subscribers = {},
      knownFiles = {},
      specialPaths = makeSpecialPaths(plugin),
      watchers = {},
      isProcessing = false,
      isWatching = false,
    }
    statesByWorkspacePath[plugin.workspacePath] = state
  end
  return state
end

local isHiddenPath = function(filePath)
  return vim.startswith(filePath, ".") or filePath:find("/.", 1, true) ~= nil
end

local isWatchedPath = function(state, filePath)
  if state.specialPaths[filePath] then
    return true
  end
  return vim.endswith(filePath:lower(), MARKDOWN_SUFFIX)
    and not isHiddenPath(filePath)
end

local makeToken = function(path)
  local stats = vim.uv.fs_stat(path)
  if not stats or stats.type ~= "file" then
    return nil
  end
  return string.format(
    "%d:%d:%d",
    stats.mtime.sec,
    stats.mtime.nsec,
    stats.size
  )
end

local isFolder = function(path)
  local stats = vim.uv.fs_stat(path)
  return stats ~= nil and stats.type == "directory"
end

local dispatch = function(state, change)
  local delivered = {
    filePath = change.filePath,
    changeTypes = change.changeTypes,
    oldPath = change.oldPath,
    isDeleted = change.isDeleted,
  }
  for _, subscriber in ipairs(vim.list_slice(state.subscribers)) do
    errors.guard("File change subscriber", subscriber)(delivered)
  end
end

local processQueue = function(state)
  if state.isProcessing then
    return
  end

  state.isProcessing = true
  while #state.queueOrder > 0 do
    local filePath = table.remove(state.queueOrder, 1)
    local change = state.changeQueue[filePath]
    state.changeQueue[filePath] = nil
    dispatch(state, change)
  end
  state.isProcessing = false
end

local resetDebounceTimer = function(state)
  state.debounceTimer = state.debounceTimer or vim.uv.new_timer()
  state.debounceTimer:stop()
  state.debounceTimer:start(
    M.LOCAL_DEBOUNCE_DELAY_MS,
    0,
    vim.schedule_wrap(errors.guard("Process file changes", function()
      processQueue(state)
    end))
  )
end

local dequeue = function(state, filePath)
  state.changeQueue[filePath] = nil
  state.queueOrder = vim.tbl_filter(function(queuedPath)
    return queuedPath ~= filePath
  end, state.queueOrder)
end

---@param state FileChangeListenerState
---@param change QueuedChange
local queueChange = function(state, change)
  local existing = state.changeQueue[change.filePath]
  if not existing then
    existing = { filePath = change.filePath, changeTypes = {} }
    state.changeQueue[change.filePath] = existing
    table.insert(state.queueOrder, change.filePath)
  end

  for _, changeType in ipairs(change.changeTypes) do
    if not vim.list_contains(existing.changeTypes, changeType) then
      table.insert(existing.changeTypes, changeType)
    end
  end
  existing.oldPath = existing.oldPath or change.oldPath
  existing.isDeleted = change.isDeleted
  existing.createdToken = change.createdToken
  existing.deletedToken = change.deletedToken
  resetDebounceTimer(state)
end

local findQueued = function(state, tokenField, token)
  for _, filePath in ipairs(state.queueOrder) do
    local change = state.changeQueue[filePath]
    if change[tokenField] == token and not change.oldPath then
      return change
    end
  end
  return nil
end

local queueDelete = function(state, filePath, knownToken)
  local created = findQueued(state, "createdToken", knownToken)
  if created then
    created.changeTypes = { "title" }
    created.oldPath = filePath
    created.createdToken = nil
    return
  end
  queueChange(state, {
    filePath = filePath,
    changeTypes = {},
    isDeleted = true,
    deletedToken = knownToken,
  })
end

local queueCreate = function(state, filePath, token)
  local deleted = findQueued(state, "deletedToken", token)
  if deleted then
    dequeue(state, deleted.filePath)
    queueChange(state, {
      filePath = filePath,
      changeTypes = { "title" },
      oldPath = deleted.filePath,
    })
    return
  end
  queueChange(state, {
    filePath = filePath,
    changeTypes = CREATE_CHANGE_TYPES,
    createdToken = token,
  })
end

local checkPath = function(state, filePath)
  if not filePath or not isWatchedPath(state, filePath) then
    return
  end

  local token = makeToken(toAbsolutePath(state, filePath))
  local knownToken = state.knownFiles[filePath]
  if token == knownToken then
    return
  end

  state.knownFiles[filePath] = token
  if not token then
    queueDelete(state, filePath, knownToken)
    return
  end
  if not knownToken then
    queueCreate(state, filePath, token)
    return
  end
  queueChange(state, { filePath = filePath, changeTypes = { "content" } })
end

local listWatchedPaths = function(state)
  local paths = vim.tbl_map(function(file)
    return file.path
  end, workspace.getMarkdownFiles(state.plugin))
  for filePath in pairs(state.specialPaths) do
    table.insert(paths, filePath)
  end
  return paths
end

local scan = function(state)
  state.knownFiles = {}
  for _, filePath in ipairs(listWatchedPaths(state)) do
    state.knownFiles[filePath] = makeToken(toAbsolutePath(state, filePath))
  end
end

local listFolders
listFolders = function(folder, folders)
  table.insert(folders, folder)
  for name, kind in vim.fs.dir(folder) do
    if kind == "directory" and not workspace.isIgnoredName(name) then
      listFolders(vim.fs.joinpath(folder, name), folders)
    end
  end
  return folders
end

local listWatchedFolders = function(state)
  local folders = listFolders(state.plugin.workspacePath, {})
  for filePath in pairs(state.specialPaths) do
    local folder = vim.fs.dirname(toAbsolutePath(state, filePath))
    if isFolder(folder) and not vim.list_contains(folders, folder) then
      table.insert(folders, folder)
    end
  end
  return folders
end

local stopTimer = function(state, name)
  local timer = state[name]
  state[name] = nil
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end

local rescan

local isIgnoredPath = function(state, filePath)
  if state.specialPaths[filePath] then
    return false
  end
  for name in vim.gsplit(filePath, "/", { plain = true }) do
    if workspace.isIgnoredName(name) then
      return filePath ~= vim.fs.dirname(next(state.specialPaths))
    end
  end
  return false
end

local rescanSoon = function(state)
  stopTimer(state, "rescanTimer")
  state.rescanTimer = vim.defer_fn(
    errors.guard("Watch file changes", function()
      if state.isWatching then
        rescan(state)
      end
    end),
    M.WATCH_SETTLE_DELAY_MS
  )
end

local hasKnownChild = function(state, folderPath)
  local prefix = folderPath .. "/"
  for filePath in pairs(state.knownFiles) do
    if vim.startswith(filePath, prefix) then
      return true
    end
  end
  return false
end

local onFsEvent = function(state, folder, fileName)
  if not state.isWatching then
    return
  end
  if not fileName then
    rescan(state)
    return
  end

  local path = vim.fs.normalize(vim.fs.joinpath(folder, fileName))
  local filePath = toRelativePath(state, path)
  if not filePath or isIgnoredPath(state, filePath) then
    return
  end
  if isFolder(path) or hasKnownChild(state, filePath) then
    rescanSoon(state)
    return
  end
  checkPath(state, filePath)
end

local watchFolder = function(state, folder, isRecursive)
  local watcher = assert(vim.uv.new_fs_event())
  local onEvent =
    vim.schedule_wrap(errors.guard("Watch file changes", function(err, fileName)
      if not err then
        onFsEvent(state, folder, fileName)
      end
    end))
  local _, startError =
    watcher:start(folder, { recursive = isRecursive }, onEvent)
  if startError then
    watcher:close()
    error(
      errors.new(
        "unreadable",
        string.format("Cannot watch %s: %s", folder, startError)
      ),
      0
    )
  end
  state.watchers[folder] = watcher
end

local stopWatcher = function(state, folder)
  local watcher = state.watchers[folder]
  state.watchers[folder] = nil
  if watcher and not watcher:is_closing() then
    watcher:stop()
    watcher:close()
  end
end

local watchFolders = function(state)
  local isRecursive = RECURSIVE_WATCH_SYSTEMS[vim.uv.os_uname().sysname] == true
  if isRecursive then
    if not state.watchers[state.plugin.workspacePath] then
      watchFolder(state, state.plugin.workspacePath, true)
    end
    return
  end

  local folders = listWatchedFolders(state)
  for _, folder in ipairs(vim.tbl_keys(state.watchers)) do
    if not vim.list_contains(folders, folder) then
      stopWatcher(state, folder)
    end
  end
  for _, folder in ipairs(folders) do
    if not state.watchers[folder] then
      watchFolder(state, folder, false)
    end
  end
end

rescan = function(state)
  watchFolders(state)
  local paths = listWatchedPaths(state)
  vim.list_extend(paths, vim.tbl_keys(state.knownFiles))
  for _, filePath in ipairs(paths) do
    checkPath(state, filePath)
  end
end

local watchBuffers = function(state)
  state.augroup = vim.api.nvim_create_augroup(
    AUGROUP_PREFIX .. state.plugin.workspacePath:gsub("%W", "_"),
    { clear = true }
  )
  vim.api.nvim_create_autocmd(BUFFER_EVENTS, {
    group = state.augroup,
    callback = errors.guard("Watch buffer changes", function(args)
      local name = vim.api.nvim_buf_get_name(args.buf)
      if name ~= "" and vim.bo[args.buf].buftype == "" then
        checkPath(state, toRelativePath(state, name))
      end
    end),
  })
end

local rescanOnceSettled = function(state)
  state.settleTimer = vim.defer_fn(
    errors.guard("Watch file changes", function()
      if state.isWatching then
        rescan(state)
      end
    end),
    M.WATCH_SETTLE_DELAY_MS
  )
end

---@param plugin DiscourseGraphPlugin
---@param subscriber FileChangeSubscriber
---@return fun()
function M.onChange(plugin, subscriber)
  local state = getState(plugin)
  table.insert(state.subscribers, subscriber)
  return function()
    state.subscribers = vim.tbl_filter(function(candidate)
      return candidate ~= subscriber
    end, state.subscribers)
  end
end

---@param plugin DiscourseGraphPlugin
---@return boolean
function M.isWatching(plugin)
  local state = statesByWorkspacePath[plugin.workspacePath]
  return state ~= nil and state.isWatching
end

---@param plugin DiscourseGraphPlugin
function M.initialize(plugin)
  local state = getState(plugin)
  if state.isWatching then
    return
  end
  state.isWatching = true
  scan(state)
  watchBuffers(state)
  watchFolders(state)
  rescanOnceSettled(state)
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  local state = statesByWorkspacePath[plugin.workspacePath]
  if not state then
    return
  end

  state.isWatching = false
  stopTimer(state, "debounceTimer")
  stopTimer(state, "settleTimer")
  stopTimer(state, "rescanTimer")
  for _, folder in ipairs(vim.tbl_keys(state.watchers)) do
    stopWatcher(state, folder)
  end
  if state.augroup then
    vim.api.nvim_del_augroup_by_id(state.augroup)
    state.augroup = nil
  end
  state.changeQueue = {}
  state.queueOrder = {}
  state.knownFiles = {}
  state.isProcessing = false
end

return M
