local console = require("discourse-graphs.utils.console")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local sync = require("discourse-graphs.utils.syncDgNodesToSupabase")
local getNodeTypeById =
  require("discourse-graphs.utils.typeUtils").getNodeTypeById
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

M.DEBOUNCE_DELAY_MS = 5000

local MARKDOWN_SUFFIX = ".md"

---@class QueuedSyncChange
---@field filePath string
---@field changeTypes ChangeType[]
---@field oldPath? string

---@class FileChangeSyncState
---@field plugin DiscourseGraphPlugin
---@field listener table
---@field changeQueue table<string, QueuedSyncChange>
---@field queueOrder string[]
---@field pendingCreates table<string, true>
---@field debounceTimer? uv.uv_timer_t
---@field isProcessing boolean
---@field unsubscribe? fun()

---@type table<string, FileChangeSyncState>
local statesByWorkspacePath = {}

local processQueue

local isMarkdownPath = function(filePath)
  return vim.endswith(filePath, MARKDOWN_SUFFIX)
end

local isTruthy = function(value)
  return value ~= nil
    and value ~= vim.NIL
    and value ~= false
    and value ~= ""
    and value ~= 0
end

local shouldSyncFile = function(state, filePath)
  if not isMarkdownPath(filePath) then
    return false
  end
  local file = workspace.getFileByPath(state.plugin, filePath)
  if not file then
    return false
  end
  local frontmatter = frontmatterUtils.getFrontmatter(file) or {}
  local nodeTypeId = frontmatter.nodeTypeId
  if type(nodeTypeId) ~= "string" or nodeTypeId == "" then
    return false
  end
  if isTruthy(frontmatter.importedFromRid) then
    return false
  end
  return getNodeTypeById(state.plugin, nodeTypeId) ~= nil
end

local getRemainingDelay = function(state)
  local listenerDelay = state.listener.LOCAL_DEBOUNCE_DELAY_MS or 0
  return math.max(0, M.DEBOUNCE_DELAY_MS - listenerDelay)
end

local resetDebounceTimer = function(state)
  state.debounceTimer = state.debounceTimer or vim.uv.new_timer()
  state.debounceTimer:stop()
  state.debounceTimer:start(
    getRemainingDelay(state),
    0,
    vim.schedule_wrap(errors.guard("Process sync queue", function()
      processQueue(state)
    end))
  )
end

local queueChange = function(state, filePath, changeType, oldPath)
  local existing = state.changeQueue[filePath]
  if not existing then
    existing = { filePath = filePath, changeTypes = {}, oldPath = oldPath }
    state.changeQueue[filePath] = existing
    table.insert(state.queueOrder, filePath)
  end
  if not vim.list_contains(existing.changeTypes, changeType) then
    table.insert(existing.changeTypes, changeType)
  end
  existing.oldPath = existing.oldPath or oldPath
  resetDebounceTimer(state)
end

local queueCreatedNode = function(state, filePath)
  queueChange(state, filePath, "title")
  queueChange(state, filePath, "content")
  state.pendingCreates[filePath] = nil
end

local handleFileCreate = function(state, filePath)
  state.pendingCreates[filePath] = true
  if shouldSyncFile(state, filePath) then
    queueCreatedNode(state, filePath)
  end
end

local handleFileModify = function(state, filePath)
  if not shouldSyncFile(state, filePath) then
    return
  end
  queueChange(state, filePath, "content")
  if state.pendingCreates[filePath] then
    queueCreatedNode(state, filePath)
  end
end

local handleFileRename = function(state, filePath, oldPath)
  if not shouldSyncFile(state, filePath) then
    return
  end
  queueChange(state, filePath, "title", oldPath)
end

local onChange = function(state, change)
  if not isMarkdownPath(change.filePath) then
    return
  end
  if change.isDeleted then
    return
  end
  local hasTitle = vim.list_contains(change.changeTypes, "title")
  local hasContent = vim.list_contains(change.changeTypes, "content")
  if change.oldPath then
    handleFileRename(state, change.filePath, change.oldPath)
  end
  if hasTitle and not change.oldPath then
    handleFileCreate(state, change.filePath)
    return
  end
  if hasContent then
    handleFileModify(state, change.filePath)
  end
end

local processNext
processNext = function(state)
  local filePath = table.remove(state.queueOrder, 1)
  if not filePath then
    state.isProcessing = false
    return
  end
  local change = state.changeQueue[filePath]
  state.changeQueue[filePath] = nil

  sync.syncDiscourseNodeChanges(
    state.plugin,
    { [filePath] = vim.list_slice(change.changeTypes) },
    function(err)
      if err then
        local message = "Error processing file %s, will retry later:"
        console.error(string.format(message, filePath), err)
      end
      processNext(state)
    end
  )
end

processQueue = function(state)
  if state.isProcessing then
    return
  end
  if #state.queueOrder == 0 then
    return
  end
  state.isProcessing = true
  processNext(state)
end

---@param plugin DiscourseGraphPlugin
function M.initialize(plugin)
  if statesByWorkspacePath[plugin.workspacePath] then
    return
  end
  if plugin.settings.syncModeEnabled ~= true then
    return
  end
  local fileChangeListener = lazyRequire.optional("utils.fileChangeListener")
  if not fileChangeListener then
    return
  end

  local state = {
    plugin = plugin,
    listener = fileChangeListener,
    changeQueue = {},
    queueOrder = {},
    pendingCreates = {},
    isProcessing = false,
  }
  statesByWorkspacePath[plugin.workspacePath] = state
  state.unsubscribe = fileChangeListener.onChange(plugin, function(change)
    onChange(state, change)
  end)
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  local state = statesByWorkspacePath[plugin.workspacePath]
  if not state then
    return
  end
  statesByWorkspacePath[plugin.workspacePath] = nil
  if state.debounceTimer then
    state.debounceTimer:stop()
    state.debounceTimer:close()
    state.debounceTimer = nil
  end
  if state.unsubscribe then
    state.unsubscribe()
  end
  state.changeQueue = {}
  state.queueOrder = {}
  state.pendingCreates = {}
  state.isProcessing = false
end

return M
