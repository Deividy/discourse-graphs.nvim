local discourseLinkFrontmatter =
  require("discourse-graphs.utils.discourseLinkFrontmatter")
local errors = require("discourse-graphs.utils.errors")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local overlayPostProcessor =
  require("discourse-graphs.utils.discourseContextOverlayPostProcessor")
local pluginRegistry = require("discourse-graphs.plugin")
local relationsIndex = require("discourse-graphs.utils.relationsIndex")
local relationsStore = require("discourse-graphs.utils.relationsStore")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local AUGROUP_PREFIX = "DiscourseGraphsContextOverlayRefresh"
local FEATURE = "Refresh discourse context overlay"

M.REFRESH_DEBOUNCE_MS = 300
M.ATTACHED_BUFFER_VARIABLE = "discourse_graphs_context_overlay"

---@class OverlayRefreshState
---@field timer uv.uv_timer_t
---@field augroup integer
---@field knownNodePaths table<string, boolean>
---@field unsubscribes fun()[]

---@type table<string, OverlayRefreshState>
local statesByWorkspacePath = {}

local isDiscourseNodeFile = function(plugin, file)
  return discourseLinkFrontmatter.getNodeTypeIdFromFrontmatter(
    discourseLinkFrontmatter.getFileFrontmatter(plugin, file)
  ) ~= nil
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.refreshBuffer(plugin, bufnr)
  if not plugin.settings.showDiscourseContextOverlay then
    overlayPostProcessor.removeDiscourseContextBadges(bufnr)
    return
  end
  local file = workspace.getActiveFile(plugin, bufnr)
  if not file then
    return
  end
  overlayPostProcessor.applyDiscourseContextBadges({
    plugin = plugin,
    bufnr = bufnr,
    sourcePath = file.path,
  })
end

---@param plugin DiscourseGraphPlugin
function M.refreshDiscourseContextOverlaySurfaces(plugin)
  plugin = pluginRegistry.getPlugin(plugin.workspacePath) or plugin
  overlayPostProcessor.clearCache(plugin)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local isAttached = vim.api.nvim_buf_is_loaded(bufnr)
      and vim.b[bufnr][M.ATTACHED_BUFFER_VARIABLE] == plugin.workspacePath
    if isAttached then
      M.refreshBuffer(plugin, bufnr)
    end
  end
end

local makeDebouncedRefresh = function(plugin, timer)
  local run = vim.schedule_wrap(errors.guard(FEATURE, function()
    M.refreshDiscourseContextOverlaySurfaces(plugin)
  end))
  return function()
    timer:stop()
    timer:start(M.REFRESH_DEBOUNCE_MS, 0, run)
  end
end

local seedKnownNodePaths = function(plugin, knownNodePaths)
  local queryEngine = relationsStore.getQueryEngine(plugin)
  for _, file in ipairs(queryEngine:getFilesWithNodeTypeId()) do
    knownNodePaths[file.path] = true
  end
end

---@param plugin DiscourseGraphPlugin
function M.registerDiscourseContextOverlayRefresh(plugin)
  M.unregisterDiscourseContextOverlayRefresh(plugin)
  local state = {
    timer = assert(vim.uv.new_timer()),
    augroup = vim.api.nvim_create_augroup(
      AUGROUP_PREFIX .. plugin.workspacePath:gsub("%W", "_"),
      { clear = true }
    ),
    knownNodePaths = {},
    unsubscribes = {},
  }
  statesByWorkspacePath[plugin.workspacePath] = state
  local refresh = makeDebouncedRefresh(plugin, state.timer)

  table.insert(state.unsubscribes, relationsIndex.onChange(plugin, refresh))
  vim.schedule(errors.guard(FEATURE, function()
    if statesByWorkspacePath[plugin.workspacePath] == state then
      seedKnownNodePaths(plugin, state.knownNodePaths)
    end
  end))

  local onMetadataChanged = function(filePath)
    local file = filePath and workspace.getFileByPath(plugin, filePath)
    if file and isDiscourseNodeFile(plugin, file) then
      state.knownNodePaths[filePath] = true
      refresh()
      return
    end
    if filePath and state.knownNodePaths[filePath] then
      state.knownNodePaths[filePath] = nil
      refresh()
    end
  end

  local fileChangeListener = lazyRequire.optional("utils.fileChangeListener")
  if fileChangeListener and fileChangeListener.onChange then
    table.insert(
      state.unsubscribes,
      fileChangeListener.onChange(plugin, function(change)
        onMetadataChanged(change.filePath)
      end)
    )
  end
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = state.augroup,
    callback = errors.guard(FEATURE, function(event)
      onMetadataChanged(workspace.toWorkspaceRelativePath(plugin, event.match))
    end),
  })
end

---@param plugin DiscourseGraphPlugin
function M.unregisterDiscourseContextOverlayRefresh(plugin)
  local state = statesByWorkspacePath[plugin.workspacePath]
  if not state then
    return
  end
  statesByWorkspacePath[plugin.workspacePath] = nil
  for _, unsubscribe in ipairs(state.unsubscribes) do
    unsubscribe()
  end
  state.timer:stop()
  state.timer:close()
  vim.api.nvim_del_augroup_by_id(state.augroup)
end

return M
