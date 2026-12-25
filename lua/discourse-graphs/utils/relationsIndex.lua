local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local relationsEndpointIndex =
  require("discourse-graphs.utils.relationsEndpointIndex")
local relationsStore = require("discourse-graphs.utils.relationsStore")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

---@class RelationsIndexState
---@field index? table<string, RelationInstance[]>
---@field stale boolean
---@field version integer
---@field subscribers fun()[]
---@field generation integer
---@field unsubscribe? fun()

---@type table<string, RelationsIndexState>
local statesByWorkspacePath = {}

local getState = function(plugin)
  local state = statesByWorkspacePath[plugin.workspacePath]
  if not state then
    state = {
      index = nil,
      stale = false,
      version = 0,
      subscribers = {},
      generation = 0,
    }
    statesByWorkspacePath[plugin.workspacePath] = state
  end
  return state
end

local notify = function(state)
  for _, subscriber in ipairs(vim.list_slice(state.subscribers)) do
    subscriber()
  end
end

---@param plugin DiscourseGraphPlugin
function M.ensureLoaded(plugin)
  local state = getState(plugin)
  if state.index ~= nil and not state.stale then
    return
  end

  local generation = state.generation
  local relationsFile = relationsStore.loadRelations(plugin)
  if generation ~= state.generation then
    return
  end
  state.index =
    relationsEndpointIndex.buildEndpointIndex(relationsFile.relations or {})
  state.stale = false
  state.version = state.version + 1
  notify(state)
end

---@param plugin DiscourseGraphPlugin
function M.invalidate(plugin)
  local state = getState(plugin)
  state.generation = state.generation + 1
  state.stale = true
  M.ensureLoaded(plugin)
end

local subscribeToFileChanges = function(plugin)
  local fileChangeListener = lazyRequire.optional("utils.fileChangeListener")
  if not fileChangeListener or not fileChangeListener.onChange then
    return nil
  end
  local relationsFilePath = workspace.toWorkspaceRelativePath(
    plugin,
    workspace.getRelationsFilePath(plugin.workspacePath)
  )
  return fileChangeListener.onChange(plugin, function(change)
    local isRelationsFile = change.filePath == relationsFilePath
      or change.oldPath == relationsFilePath
    if isRelationsFile then
      M.invalidate(plugin)
    end
  end)
end

---@param plugin DiscourseGraphPlugin
function M.initialize(plugin)
  local state = getState(plugin)
  state.unsubscribe = subscribeToFileChanges(plugin)
  M.ensureLoaded(plugin)
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  local state = statesByWorkspacePath[plugin.workspacePath]
  if not state then
    return
  end
  if state.unsubscribe then
    state.unsubscribe()
  end
  state.subscribers = {}
  state.index = nil
  state.generation = state.generation + 1
  statesByWorkspacePath[plugin.workspacePath] = nil
end

---@param plugin DiscourseGraphPlugin
---@return integer
function M.getVersion(plugin)
  return getState(plugin).version
end

---@param plugin DiscourseGraphPlugin
---@param subscriber fun()
---@return fun()
function M.onChange(plugin, subscriber)
  local state = getState(plugin)
  if not vim.list_contains(state.subscribers, subscriber) then
    table.insert(state.subscribers, subscriber)
  end
  return function()
    state.subscribers = vim.tbl_filter(function(candidate)
      return candidate ~= subscriber
    end, state.subscribers)
  end
end

---@param plugin DiscourseGraphPlugin
---@param endpointIds string[]
---@return RelationInstance[]
function M.getRelationsForEndpointIds(plugin, endpointIds)
  local state = getState(plugin)
  if state.index == nil then
    return {}
  end
  return relationsEndpointIndex.collectRelations({
    index = state.index,
    endpointIds = endpointIds,
  })
end

return M
