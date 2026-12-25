local constants = require("discourse-graphs.constants")
local console = require("discourse-graphs.utils.console")
local contextFunctions = require("discourse-graphs.utils.contextFunctions")
local errors = require("discourse-graphs.utils.errors")
local http = require("discourse-graphs.utils.http")
local localStorage = require("discourse-graphs.utils.localStorage")
local pluginModule = require("discourse-graphs.plugin")

local M = {}

local PLATFORM = "Obsidian"
local DEFAULT_WORKSPACE_NAME = "notes"
local ACCOUNT_SUFFIX_LENGTH = 6
local ACCOUNT_SUFFIX_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
local SPACE_LOCAL_ID_BYTES = 8
local MISSING_PASSWORD_MESSAGE = "The password of this folder's space is not "
  .. "on this computer. To start a new space, remove spaceLocalId from "
  .. ".discourse-graphs/local.json and restart Neovim"
local UUID_BYTES = 16
local UUID_VERSION_BYTE = 7
local UUID_VARIANT_BYTE = 9
local UUID_FORMAT = "%s%s%s%s-%s%s-%s%s-%s%s-%s%s%s%s%s%s"

---@class LocalSpace
---@field spaceLocalId string
---@field accountLocalId string

---@class SupabaseContext
---@field platform "Obsidian"
---@field spaceId integer
---@field userId integer
---@field spacePassword string

---@type table<string, SupabaseContext>
local contextCache = {}

---@type table<string, DGSupabaseClient>
local loggedInClients = {}

---@type table<string, DGSupabaseClient>
local singletonClients = {}

---@type table<string, fun(err?: DgError, context?: SupabaseContext)[]>
local pendingCallbacks = {}

local isFatal = function(err)
  return errors.code(err) == "notConfigured"
end

local randomUUID = function()
  local bytes = { vim.uv.random(UUID_BYTES):byte(1, UUID_BYTES) }
  local version = bit.band(bytes[UUID_VERSION_BYTE], 0x0f)
  local variant = bit.band(bytes[UUID_VARIANT_BYTE], 0x3f)
  bytes[UUID_VERSION_BYTE] = bit.bor(version, 0x40)
  bytes[UUID_VARIANT_BYTE] = bit.bor(variant, 0x80)
  local hexBytes = vim.tbl_map(function(byte)
    return string.format("%02x", byte)
  end, bytes)
  return string.format(UUID_FORMAT, unpack(hexBytes))
end

local toNonEmptyString = function(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local getWorkspaceName = function(plugin)
  local workspaceName = vim.fs.basename(plugin.workspacePath)
  if workspaceName == "" then
    return DEFAULT_WORKSPACE_NAME
  end
  return workspaceName
end

local randomSpaceLocalId = function()
  return (
    vim.uv.random(SPACE_LOCAL_ID_BYTES):gsub(".", function(byte)
      return string.format("%02x", byte:byte())
    end)
  )
end

local getPasswordKey = function(spaceLocalId)
  return constants.SPACE_PASSWORD_KEY_PREFIX .. spaceLocalId
end

local createSpace = function(plugin)
  local spaceLocalId = randomSpaceLocalId()
  localStorage.setItem(getPasswordKey(spaceLocalId), randomUUID())
  local result = pluginModule.saveSettings(plugin, function(settings)
    settings.spaceLocalId = spaceLocalId
    settings.accountLocalId = M.generateAccountLocalId(getWorkspaceName(plugin))
  end)
  if result.error then
    error(result.error, 0)
  end
end

local needSpacePassword = function(spaceLocalId)
  local password = localStorage.getItem(getPasswordKey(spaceLocalId))
  if not password then
    error(errors.new("notConfigured", MISSING_PASSWORD_MESSAGE), 0)
  end
  return password
end

local flushPendingCallbacks = function(workspacePath, err, context)
  local callbacks = pendingCallbacks[workspacePath]
  pendingCallbacks[workspacePath] = nil
  for _, callback in ipairs(callbacks) do
    callback(err, context)
  end
end

local createSupabaseContext = function(plugin, callback)
  local workspaceName = getWorkspaceName(plugin)
  local username = toNonEmptyString(plugin.settings.username) or workspaceName
  local localSpace = M.getLocalSpace(plugin)
  local accountLocalId = localSpace.accountLocalId
  local spacePassword = needSpacePassword(localSpace.spaceLocalId)

  contextFunctions.fetchOrCreateSpaceDirect({
    password = spacePassword,
    url = M.getLocalSpaceUri(plugin),
    name = workspaceName,
    platform = PLATFORM,
  }, function(spaceError, space, client)
    if spaceError then
      callback(spaceError, nil)
      return
    end
    contextFunctions.fetchOrCreatePlatformAccount({
      client = client,
      platform = PLATFORM,
      accountLocalId = accountLocalId,
      name = username,
      email = nil,
      spaceId = space.id,
      password = spacePassword,
    }, function(accountError, userId)
      if accountError then
        callback(accountError, nil)
        return
      end
      singletonClients[plugin.workspacePath] = client
      callback(nil, {
        platform = PLATFORM,
        spaceId = space.id,
        userId = userId,
        spacePassword = spacePassword,
      })
    end)
  end)
end

---@param workspaceName string
---@return string
function M.generateAccountLocalId(workspaceName)
  local bytes =
    { vim.uv.random(ACCOUNT_SUFFIX_LENGTH):byte(1, ACCOUNT_SUFFIX_LENGTH) }
  local randomSuffix = table.concat(vim.tbl_map(function(byte)
    local index = byte % #ACCOUNT_SUFFIX_ALPHABET + 1
    return ACCOUNT_SUFFIX_ALPHABET:sub(index, index)
  end, bytes))
  local sanitizedWorkspaceName = workspaceName:gsub("[^a-zA-Z0-9]", "")
  return sanitizedWorkspaceName .. randomSuffix
end

---@param plugin DiscourseGraphPlugin
---@return LocalSpace
function M.getLocalSpace(plugin)
  local settings = plugin.settings
  local isCreated = toNonEmptyString(settings.spaceLocalId)
    and toNonEmptyString(settings.accountLocalId)
  if not isCreated then
    createSpace(plugin)
  end
  return {
    spaceLocalId = settings.spaceLocalId,
    accountLocalId = settings.accountLocalId,
  }
end

---@param plugin DiscourseGraphPlugin
---@return string
function M.getWorkspaceId(plugin)
  return M.getLocalSpace(plugin).spaceLocalId
end

---@param workspaceId string
---@return string
function M.canonicalSpaceUrl(workspaceId)
  return "obsidian:" .. workspaceId
end

---@param plugin DiscourseGraphPlugin
---@return string
function M.getLocalSpaceUri(plugin)
  return M.canonicalSpaceUrl(M.getWorkspaceId(plugin))
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, context?: SupabaseContext)
function M.getSupabaseContext(plugin, callback)
  local workspacePath = plugin.workspacePath
  if contextCache[workspacePath] then
    callback(nil, contextCache[workspacePath])
    return
  end
  if pendingCallbacks[workspacePath] then
    table.insert(pendingCallbacks[workspacePath], callback)
    return
  end
  pendingCallbacks[workspacePath] = { callback }

  local finish = function(err, context)
    contextCache[workspacePath] = context
    if err then
      console.error(err)
    end
    flushPendingCallbacks(workspacePath, isFatal(err) and err or nil, context)
  end
  local ok, err = pcall(createSupabaseContext, plugin, finish)
  if not ok then
    finish(err, nil)
  end
end

---@param plugin DiscourseGraphPlugin
---@param username string
---@param callback fun(err?: DgError)
function M.updateUsername(plugin, username, callback)
  M.getSupabaseContext(plugin, function(contextError, context)
    if not context then
      callback(contextError)
      return
    end
    M.getLoggedInClient(plugin, function(clientError, client)
      if not client then
        callback(clientError)
        return
      end
      http.update(client, {
        table = "PlatformAccount",
        query = { id = "eq." .. context.userId },
        values = { name = username },
      }, function(err)
        if err then
          console.error(err)
        end
        callback(nil)
      end)
    end)
  end)
end

local renewSession = function(plugin, callback)
  local loggedInClient = loggedInClients[plugin.workspacePath]
  if not loggedInClient then
    callback(nil)
    return
  end
  http.getSession(loggedInClient, function(err)
    if not err then
      callback(loggedInClient)
      return
    end
    console.warn("Session renewal failed, re-authenticating:", err)
    loggedInClients[plugin.workspacePath] = nil
    callback(nil)
  end)
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, client?: DGSupabaseClient)
function M.getLoggedInClient(plugin, callback)
  renewSession(plugin, function(loggedInClient)
    if loggedInClient then
      callback(nil, loggedInClient)
      return
    end
    M.getSupabaseContext(plugin, function(contextError, context)
      if contextError then
        callback(contextError, nil)
        return
      end
      if not context then
        console.error("Could not create Supabase context")
        callback(nil, nil)
        return
      end
      contextFunctions.createLoggedInClient({
        client = singletonClients[plugin.workspacePath],
        platform = context.platform,
        spaceId = context.spaceId,
        password = context.spacePassword,
      }, function(err, client)
        if err then
          console.error(
            "Failed to create logged-in client:",
            errors.message(err)
          )
        end
        loggedInClients[plugin.workspacePath] = client
        callback(nil, client)
      end)
    end)
  end)
end

---@param workspacePath? string
function M.unload(workspacePath)
  if workspacePath then
    contextCache[workspacePath] = nil
    loggedInClients[workspacePath] = nil
    singletonClients[workspacePath] = nil
    return
  end
  contextCache = {}
  loggedInClients = {}
  singletonClients = {}
end

return M
