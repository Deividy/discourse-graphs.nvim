local M = {}

local EXTENSIONS = {
  "utils.templateSettingsSync",
  "components.nodeTypeIdPropertyWidget",
  "utils.syncDgNodesToSupabase",
  "utils.fileChangeListener",
  "utils.relationsIndex",
  "utils.codeReferences",
  "utils.discourseContextOverlayExtension",
  "utils.tagNodeHandler",
  "utils.nodeSummonExtension",
  "components.canvas.TldrawView",
}

local DEFAULT_FAILURE = "Failed to load plugin discourse-graphs:"
local FAILURES = {
  ["utils.syncDgNodesToSupabase"] = "Failed to initialize Supabase sync:",
  ["utils.fileChangeListener"] = "Failed to initialize FileChangeListener:",
}
local MARKDOWN_FILETYPE = "markdown"

---@class DiscourseGraphsExtension
---@field initialize? fun(plugin: DiscourseGraphPlugin)
---@field attach? fun(plugin: DiscourseGraphPlugin, bufnr: integer)
---@field unload? fun(plugin: DiscourseGraphPlugin)

---@type table<string, DiscourseGraphPlugin>
local loadedPluginsByWorkspacePath = {}

---@type table<string, fun()>
local stopReloadByWorkspacePath = {}

local callExtensions = function(functionName, ...)
  local errors = require("discourse-graphs.utils.errors")
  local lazyRequire = require("discourse-graphs.utils.lazyRequire")
  for _, name in ipairs(EXTENSIONS) do
    local message = FAILURES[name] or DEFAULT_FAILURE
    errors.logged(message, function(...)
      local extension = lazyRequire.optional(name)
      if extension and extension[functionName] then
        extension[functionName](...)
      end
    end)(...)
  end
end

---@param options? table
function M.setup(options)
  require("discourse-graphs.config").setup(options)
end

---@param target? integer|string
---@return DiscourseGraphPlugin?
---@return DgError?
function M.getPlugin(target)
  return require("discourse-graphs.plugin").getPlugin(target)
end

local attachBuffer = function(plugin, bufnr)
  local workspace = require("discourse-graphs.utils.workspace")
  local file = workspace.makeFile(plugin, vim.api.nvim_buf_get_name(bufnr))
  if not file then
    return
  end
  if vim.bo[bufnr].filetype == MARKDOWN_FILETYPE then
    callExtensions("attach", plugin, bufnr)
    return
  end
  require("discourse-graphs.components.codeReferenceOverlay").attach(
    plugin,
    bufnr
  )
end

local isFileBuffer = function(bufnr)
  return vim.api.nvim_buf_get_name(bufnr) ~= "" and vim.bo[bufnr].buftype == ""
end

local isPluginInstalled = function(workspacePath)
  if require("discourse-graphs.config").get().workspacePath then
    return true
  end
  local workspace = require("discourse-graphs.utils.workspace")
  local folder = vim.fs.dirname(workspace.getDataFilePath(workspacePath))
  return vim.fn.isdirectory(folder) == 1
end

local getInstalledPlugin = function(path)
  local workspacePath =
    require("discourse-graphs.utils.workspace").findWorkspacePath(path)
  if not isPluginInstalled(workspacePath) then
    return nil
  end
  local plugin, pluginError = M.getPlugin(path)
  if not plugin then
    error(pluginError, 0)
  end
  return plugin
end

local reloadWhenChanged = function(plugin)
  local pluginRegistry = require("discourse-graphs.plugin")
  local workspace = require("discourse-graphs.utils.workspace")
  local settingsPaths = vim.tbl_map(function(path)
    return workspace.toWorkspaceRelativePath(plugin, path)
  end, {
    workspace.getDataFilePath(plugin.workspacePath),
    workspace.getLocalDataFilePath(plugin.workspacePath),
  })
  local listener = require("discourse-graphs.utils.fileChangeListener")
  return listener.onChange(plugin, function(change)
    local isSettings = vim.list_contains(settingsPaths, change.filePath)
    if not isSettings or change.isDeleted then
      return
    end
    local ok, reloadError = pluginRegistry.reloadSettings(plugin)
    if not ok then
      error(reloadError, 0)
    end
  end)
end

---@param plugin DiscourseGraphPlugin
function M.onload(plugin)
  if loadedPluginsByWorkspacePath[plugin.workspacePath] then
    return
  end
  loadedPluginsByWorkspacePath[plugin.workspacePath] = plugin
  callExtensions("initialize", plugin)
  stopReloadByWorkspacePath[plugin.workspacePath] = reloadWhenChanged(plugin)
end

---@param plugin DiscourseGraphPlugin
function M.onunload(plugin)
  if not loadedPluginsByWorkspacePath[plugin.workspacePath] then
    return
  end
  loadedPluginsByWorkspacePath[plugin.workspacePath] = nil
  stopReloadByWorkspacePath[plugin.workspacePath]()
  stopReloadByWorkspacePath[plugin.workspacePath] = nil
  callExtensions("unload", plugin)
  require("discourse-graphs.components.codeReferenceOverlay").unload(plugin)
end

---@return DiscourseGraphPlugin[]
function M.getLoadedPlugins()
  return vim.tbl_values(loadedPluginsByWorkspacePath)
end

---@param bufnr integer
function M.attach(bufnr)
  local isAttachEnabled = require("discourse-graphs.config").get().attach
  if not isAttachEnabled or not isFileBuffer(bufnr) then
    return
  end
  local plugin = getInstalledPlugin(vim.api.nvim_buf_get_name(bufnr))
  if not plugin then
    return
  end
  M.onload(plugin)
  attachBuffer(plugin, bufnr)
end

---@param plugin DiscourseGraphPlugin
function M.enable(plugin)
  if loadedPluginsByWorkspacePath[plugin.workspacePath] then
    return
  end
  M.onload(plugin)
  if not require("discourse-graphs.config").get().attach then
    return
  end
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and isFileBuffer(bufnr) then
      attachBuffer(plugin, bufnr)
    end
  end
end

function M.onVimEnter()
  if not require("discourse-graphs.config").get().attach then
    return
  end
  local plugin = getInstalledPlugin(vim.uv.cwd())
  if plugin then
    M.enable(plugin)
  end
end

function M.onVimLeave()
  for _, plugin in ipairs(M.getLoadedPlugins()) do
    M.onunload(plugin)
  end
end

return M
