local constants = require("discourse-graphs.constants")
local date = require("discourse-graphs.utils.date")
local console = require("discourse-graphs.utils.console")
local errors = require("discourse-graphs.utils.errors")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local json = require("discourse-graphs.utils.json")
local localStorage = require("discourse-graphs.utils.localStorage")
local notice = require("discourse-graphs.utils.notice").notice
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local DATA_FILE_INDENT = 2
local HOME_FOLDER_MESSAGE = "The home folder cannot hold a discourse graph. "
  .. "Open a file in a project folder"
local SYNC_MODE_OFF_MESSAGE = "Sync mode is off: it was not turned on from "
  .. "this computer. Turn it on in the settings to use it"
local TYPE_LIST_KEYS = { "nodeTypes", "relationTypes", "discourseRelations" }

---@class DiscourseGraphPlugin
---@field workspacePath string
---@field settings Settings
---@field localContent? string
---@field dataContent? string

---@type table<string, DiscourseGraphPlugin>
local pluginsByWorkspacePath = {}

local SETTINGS_REFRESHES = {
  {
    module = "components.nodeTypeIdPropertyWidget",
    name = "updateFrontmatterStyles",
  },
  { module = "utils.tagNodeHandler", name = "refreshDiscourseTagColors" },
  {
    module = "utils.discourseContextOverlayRefresh",
    name = "refreshDiscourseContextOverlaySurfaces",
  },
}

local isMissing = function(value)
  return value == nil or value == vim.NIL or value == "" or value == 0
end

local migrateSettings = function(settings)
  local hasChanged = false
  local now = date.now()
  for _, key in ipairs(TYPE_LIST_KEYS) do
    for _, typeObject in ipairs(settings[key]) do
      if isMissing(typeObject.created) then
        typeObject.created = now
        hasChanged = true
      end
      if isMissing(typeObject.modified) then
        typeObject.modified = now
        hasChanged = true
      end
    end
  end
  for _, typeObject in ipairs(settings.discourseRelations) do
    if isMissing(typeObject.id) then
      typeObject.id = generateUid("rel3")
      hasChanged = true
    end
  end
  return hasChanged
end

local readData = function(path)
  if not workspace.exists(path) then
    return nil, nil
  end
  local data, err = workspace.readJson(path)
  if err then
    return nil, err
  end
  if isMissing(data) or data == false then
    return nil, nil
  end
  if not json.isObject(data) then
    local message = vim.fs.basename(path) .. " is not a JSON object"
    return nil, errors.new("malformedJson", message)
  end
  return data, nil
end

local isLocalKey = function(key)
  return vim.list_contains(constants.LOCAL_SETTINGS_KEYS, key)
    or key == constants.PASSWORD_SETTING_KEY
end

local assignSettings = function(loadedData, localData)
  local settings = json.object({}, constants.SHARED_SETTINGS_KEYS)
  for _, key in ipairs(constants.SHARED_SETTINGS_KEYS) do
    local value = loadedData[key]
    if value == nil then
      value = json.copy(constants.DEFAULT_SETTINGS[key])
    end
    settings[key] = value
  end
  for _, key in ipairs(json.keys(loadedData)) do
    if settings[key] == nil and not isLocalKey(key) then
      settings[key] = loadedData[key]
    end
  end
  for _, key in ipairs(constants.LOCAL_SETTINGS_KEYS) do
    local value = localData[key]
    if value == nil then
      value = json.copy(constants.DEFAULT_SETTINGS[key])
    end
    settings[key] = value
  end
  return settings
end

local hasSpaceOnThisComputer = function(settings)
  local spaceLocalId = settings.spaceLocalId
  return type(spaceLocalId) == "string"
    and localStorage.getItem(
        constants.SPACE_PASSWORD_KEY_PREFIX .. spaceLocalId
      )
      ~= nil
end

local refuseForeignSyncMode = function(settings)
  if not settings.syncModeEnabled or hasSpaceOnThisComputer(settings) then
    return
  end
  settings.syncModeEnabled = false
  notice(SYNC_MODE_OFF_MESSAGE)
end

local hasLocalKeys = function(loadedData)
  for _, key in ipairs(json.keys(loadedData)) do
    if isLocalKey(key) then
      return true
    end
  end
  return false
end

local splitSettings = function(settings)
  local shared = json.object({}, constants.SHARED_SETTINGS_KEYS)
  local own = json.object({}, constants.LOCAL_SETTINGS_KEYS)
  for _, key in ipairs(json.keys(settings)) do
    local target = isLocalKey(key) and own or shared
    target[key] = settings[key]
  end
  return shared, own
end

local ignoreInGit = function(path)
  local ignorePath = vim.fs.joinpath(vim.fs.dirname(path), ".gitignore")
  local name = vim.fs.basename(path)
  local content = workspace.exists(ignorePath) and workspace.read(ignorePath)
    or ""
  if vim.list_contains(vim.split(content, "\r?\n"), name) then
    return true, nil
  end
  if content ~= "" and not vim.endswith(content, "\n") then
    content = content .. "\n"
  end
  return workspace.modify(ignorePath, content .. name .. "\n")
end

local readRaw = function(path)
  return workspace.exists(path) and workspace.read(path) or nil
end

local writeLocalSettings = function(plugin, content)
  local path = workspace.getLocalDataFilePath(plugin.workspacePath)
  if plugin.localContent == content then
    return true, nil
  end
  local isIgnored, ignoreError = ignoreInGit(path)
  if not isIgnored then
    return nil, ignoreError
  end
  local ok, err = workspace.modify(path, content)
  if ok then
    plugin.localContent = content
    plugin.localFileContent = content
  end
  return ok, err
end

local encodeLocalSettings = function(settings)
  local _, own = splitSettings(settings)
  return json.encode(own, DATA_FILE_INDENT)
end

local writeSettings = function(plugin)
  local path = workspace.getDataFilePath(plugin.workspacePath)
  local _, readError = readData(path)
  if readError then
    return { outcome = "unreadable", error = readError }
  end
  local shared = splitSettings(plugin.settings)
  local content = json.encode(shared, DATA_FILE_INDENT)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local ok, err = workspace.modify(path, content)
  if ok then
    plugin.dataContent = content
    ok, err = writeLocalSettings(plugin, encodeLocalSettings(plugin.settings))
  end
  if not ok then
    return { outcome = "unreadable", error = err }
  end
  return {
    outcome = "written",
    content = content,
    data = plugin.settings,
    target = "disk",
  }
end

local refreshSettingsSurfaces = function(plugin)
  for _, refresh in ipairs(SETTINGS_REFRESHES) do
    local module = package.loaded["discourse-graphs." .. refresh.module]
    if module and module[refresh.name] then
      errors.logged("Failed to refresh settings:", module[refresh.name])(plugin)
    end
  end
  vim.cmd("redrawstatus!")
end

---@param plugin DiscourseGraphPlugin
---@param fn? fun(settings: Settings)
---@return WriteResult
function M.saveSettings(plugin, fn)
  if fn then
    local ok, reloadError = M.reloadSettings(plugin)
    if not ok then
      return { outcome = "unreadable", error = reloadError }
    end
    fn(plugin.settings)
  end
  local result = writeSettings(plugin)
  if vim.in_fast_event() then
    vim.schedule(function()
      refreshSettingsSurfaces(plugin)
    end)
    return result
  end
  refreshSettingsSurfaces(plugin)
  return result
end

---@param plugin DiscourseGraphPlugin
---@return boolean?
---@return DgError?
function M.loadSettings(plugin)
  local loadedData, err =
    readData(workspace.getDataFilePath(plugin.workspacePath))
  if err then
    return nil, err
  end
  local localData, localError =
    readData(workspace.getLocalDataFilePath(plugin.workspacePath))
  if localError then
    return nil, localError
  end

  plugin.settings =
    assignSettings(loadedData or json.object({}), localData or json.object({}))
  refuseForeignSyncMode(plugin.settings)
  plugin.localContent = encodeLocalSettings(plugin.settings)
  plugin.localFileContent =
    readRaw(workspace.getLocalDataFilePath(plugin.workspacePath))
  plugin.dataContent = readRaw(workspace.getDataFilePath(plugin.workspacePath))
  local changed = migrateSettings(plugin.settings)
  if not changed and loadedData and not hasLocalKeys(loadedData) then
    return true, nil
  end

  local result = writeSettings(plugin)
  if result.outcome == "written" then
    return true, nil
  end
  if loadedData then
    console.error("Failed to update settings:", result.error)
    return true, nil
  end
  return nil, result.error
end

---@param target? integer|string
---@return DiscourseGraphPlugin?
---@return DgError?
function M.getPlugin(target)
  local workspacePath = type(target) == "string"
      and workspace.findWorkspacePath(target)
    or workspace.getWorkspacePath(target)
  if pluginsByWorkspacePath[workspacePath] then
    return pluginsByWorkspacePath[workspacePath], nil
  end

  if workspace.isHomeFolder(workspacePath) then
    return nil, errors.new("invalidArgument", HOME_FOLDER_MESSAGE)
  end

  local plugin = { workspacePath = workspacePath }
  local ok, loadError = M.loadSettings(plugin)
  if not ok then
    return nil, loadError
  end
  pluginsByWorkspacePath[workspacePath] = plugin
  return plugin, nil
end

---@param target? integer|string
---@return DiscourseGraphPlugin?
function M.getLoadedPlugin(target)
  local workspacePath = type(target) == "string"
      and workspace.findWorkspacePath(target)
    or workspace.getWorkspacePath(target)
  return pluginsByWorkspacePath[workspacePath]
end

---@param plugin DiscourseGraphPlugin
---@return boolean?
---@return DgError?
function M.reloadSettings(plugin)
  local data = readRaw(workspace.getDataFilePath(plugin.workspacePath))
  local own = readRaw(workspace.getLocalDataFilePath(plugin.workspacePath))
  local isUnchanged = data == plugin.dataContent
    and (not own or own == plugin.localFileContent)
  if not data or isUnchanged then
    return true, nil
  end
  local ok, err = M.loadSettings(plugin)
  if ok then
    refreshSettingsSurfaces(plugin)
  end
  return ok, err
end

---@param workspacePath? string
function M.unload(workspacePath)
  if workspacePath then
    pluginsByWorkspacePath[workspacePath] = nil
    return
  end
  pluginsByWorkspacePath = {}
end

return M
