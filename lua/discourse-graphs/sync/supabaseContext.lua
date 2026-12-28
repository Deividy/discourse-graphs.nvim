local async = require("discourse-graphs.lib.async")
local authSession = require("discourse-graphs.lib.authSession")
local console = require("discourse-graphs.lib.console")
local constants = require("discourse-graphs.constants")
local contextFunctions = require("discourse-graphs.sync.contextFunctions")
local errors = require("discourse-graphs.lib.errors")
local http = require("discourse-graphs.lib.http")
local localStorage = require("discourse-graphs.lib.localStorage")
local pluginModule = require("discourse-graphs.plugin")
local uuidv4 = require("discourse-graphs.lib.generateUid").uuidv4
local values = require("discourse-graphs.lib.values")

local M = {}

local PLATFORM = "Obsidian"
local DEFAULT_WORKSPACE_NAME = "notes"
local ACCOUNT_SUFFIX_LENGTH = 6
local ACCOUNT_SUFFIX_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
local SPACE_LOCAL_ID_BYTES = 8
local MISSING_PASSWORD_MESSAGE = "The password of this folder's space is not "
  .. "on this computer. To start a new space, remove spaceLocalId from "
  .. ".discourse-graphs/local.json and restart Neovim"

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
  localStorage.setItem(getPasswordKey(spaceLocalId), uuidv4())
  local result = pluginModule.saveSettings(plugin, function(settings)
    settings.spaceLocalId = spaceLocalId
    settings.accountLocalId = M.generateAccountLocalId(getWorkspaceName(plugin))
  end)
  errors.raiseIf(result.error)
end

local needSpacePassword = function(spaceLocalId)
  local password = localStorage.getItem(getPasswordKey(spaceLocalId))
  if not password then
    errors.raise("notConfigured", MISSING_PASSWORD_MESSAGE)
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
  local username = values.toNonEmptyString(plugin.settings.username)
    or workspaceName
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
  local isCreated = values.toNonEmptyString(plugin.settings.spaceLocalId)
    and values.toNonEmptyString(plugin.settings.accountLocalId)
  if not isCreated then
    createSpace(plugin)
  end
  return {
    spaceLocalId = plugin.settings.spaceLocalId,
    accountLocalId = plugin.settings.accountLocalId,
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
      console.error("Could not create the Supabase context:", err)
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
          console.error("Could not update the username:", err)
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
  authSession.getSession(loggedInClient, function(err)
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

---@param plugin DiscourseGraphPlugin
---@param message? string
---@return DGSupabaseClient
function M.needClient(plugin, message)
  return async.await(M.getLoggedInClient, plugin)
    or errors.raise("network", message or "Cannot get Supabase client")
end

---@param plugin DiscourseGraphPlugin
---@param message? string
---@return SupabaseContext
function M.needContext(plugin, message)
  return async.await(M.getSupabaseContext, plugin)
    or errors.raise("network", message or "Cannot get Supabase context")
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
