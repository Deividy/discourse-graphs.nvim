local authSession = require("discourse-graphs.lib.authSession")
local config = require("discourse-graphs.config")
local console = require("discourse-graphs.lib.console")
local errors = require("discourse-graphs.lib.errors")
local http = require("discourse-graphs.lib.http")
local json = require("discourse-graphs.lib.json")
local jsString = require("discourse-graphs.lib.jsString")

local M = {}

local MIN_PASSWORD_LENGTH = 8
local SERVER_ERROR_STATUS = 500
local UNIQUE_VIOLATION_CODE = "23505"
local NULL_SUPABASE_URL = "http://null"
local SPACE_KEYS = { "password", "url", "name", "platform" }
local PLATFORMS = { "Roam", "Obsidian" }

---@class SpaceCreationInput
---@field name string
---@field url string
---@field platform "Roam" | "Obsidian"
---@field password string

---@class SpaceRecord
---@field id integer
---@field name string
---@field url string
---@field platform string

---@type table<string, DGSupabaseClient>
local clientsByStorageKey = {}

local isBlank = function(value)
  return type(value) ~= "string" or jsString.trim(value) == ""
end

local toHostname = function(url)
  return url:match("^%a[%w+.-]*://([^/:?#]+)") or "null"
end

local createSingletonClient = function(uniqueKey)
  local options = config.get()
  local configError = config.getSyncConfigError()
  if configError then
    return nil, configError
  end
  if not clientsByStorageKey[uniqueKey] then
    clientsByStorageKey[uniqueKey] = authSession.createClient({
      supabaseUrl = options.supabaseUrl,
      supabasePublishableKey = options.supabasePublishableKey,
      storageKey = string.format("sb-%s-auth-token", uniqueKey),
    })
  end
  return clientsByStorageKey[uniqueKey], nil
end

local toFunctionFailure = function(err)
  local cause = err.cause or {}
  if not cause.status then
    return "Failed to send a request to the Edge Function"
  end
  return "Edge Function returned a non-2xx status code" .. (cause.body or "")
end

---@param platform string
---@param spaceId integer
---@return string
function M.spaceAnonUserEmail(platform, spaceId)
  return string.format(
    "%s-%d-anon@database.discoursegraphs.com",
    platform:lower(),
    spaceId
  )
end

---@param message string
---@param code string
---@param status? integer
---@return DgError
function M.asPostgrestFailure(message, code, status)
  return errors.new("network", message, {
    code = code,
    details = "",
    hint = code,
    status = status or 400,
  })
end

---@param err? DgError
---@return boolean
function M.isIgnorableUpsertError(err)
  if not err then
    return true
  end
  return type(err.cause) == "table" and err.cause.code == UNIQUE_VIOLATION_CODE
end

---@param space SpaceCreationInput
---@return string?
function M.spaceValidator(space)
  if type(space) ~= "table" then
    return "Invalid request body: expected a JSON object."
  end
  if isBlank(space.name) then
    return "Missing or invalid name."
  end
  if isBlank(space.url) then
    return "Missing or invalid URL."
  end
  if not vim.list_contains(PLATFORMS, space.platform) then
    return "Missing or invalid platform."
  end
  if
    type(space.password) ~= "string"
    or #space.password < MIN_PASSWORD_LENGTH
  then
    return "password must be at least 8 characters"
  end
  return nil
end

---@param data SpaceCreationInput
---@param callback fun(err?: DgError, space?: SpaceRecord, client?: DGSupabaseClient)
function M.fetchOrCreateSpaceDirect(data, callback)
  local validationError = M.spaceValidator(data)
  if validationError ~= nil then
    callback(M.asPostgrestFailure(validationError, "invalid space"), nil, nil)
    return
  end
  data.url = jsString.trim(data.url):gsub("/$", "")

  local supabaseUrl = config.get().supabaseUrl or NULL_SUPABASE_URL
  local supabaseUrlFirstFragment =
    vim.split(toHostname(supabaseUrl), ".", { plain = true })[1]
  local urlSlug = supabaseUrlFirstFragment .. ":" .. data.url:gsub("[^%w_]", "")
  local supabase, configError = createSingletonClient(urlSlug)
  if not supabase then
    callback(configError, nil, nil)
    return
  end

  local createSpace = function()
    local body = json.object(vim.deepcopy(data), SPACE_KEYS)
    http.invoke(supabase, "create-space", body, function(err, space)
      if err or type(space) ~= "table" then
        callback(
          M.asPostgrestFailure(
            err and toFunctionFailure(err) or "",
            "Failed to create space"
          ),
          nil,
          nil
        )
        return
      end
      callback(nil, space, supabase)
    end)
  end

  authSession.getSession(supabase, function(_, session)
    if not session then
      createSpace()
      return
    end
    http.maybeSingle(
      supabase,
      "Space",
      { select = "*", url = "eq." .. data.url },
      function(err, space)
        if err and ((err.cause or {}).status or 0) >= SERVER_ERROR_STATUS then
          callback(err, nil, nil)
          return
        end
        if space ~= nil then
          callback(nil, space, supabase)
          return
        end
        console.warn(
          string.format(
            "Creating a space while already logged in as %s; logging out",
            session.email
          )
        )
        authSession.refreshSession(supabase, createSpace)
      end
    )
  end)
end

---@param params { client: DGSupabaseClient, platform: string, spaceId: integer, password: string }
---@param callback fun(err?: DgError, client?: DGSupabaseClient)
function M.createLoggedInClient(params, callback)
  local client = params.client
  local email = M.spaceAnonUserEmail(params.platform, params.spaceId)
  local signIn = function()
    authSession.signInWithPassword(
      client,
      { email = email, password = params.password },
      function(err)
        if err then
          callback(
            errors.new(
              "network",
              "Authentication failed: " .. errors.message(err),
              err
            ),
            nil
          )
          return
        end
        callback(nil, client)
      end
    )
  end

  authSession.getSession(client, function(_, session)
    if not session then
      signIn()
      return
    end
    if session.email == email then
      callback(nil, client)
      return
    end
    console.warn("Email crosstalk")
    authSession.signOut(client, signIn)
  end)
end

---@param params { client: DGSupabaseClient, platform: string, accountLocalId: string, name: string, email?: string, spaceId: integer, password: string }
---@param callback fun(err?: DgError, userId?: integer)
function M.fetchOrCreatePlatformAccount(params, callback)
  M.createLoggedInClient({
    client = params.client,
    platform = params.platform,
    spaceId = params.spaceId,
    password = params.password,
  }, function(err, supabase)
    if err then
      callback(err, nil)
      return
    end
    http.rpc(supabase, "create_account_in_space", {
      space_id_ = params.spaceId,
      account_local_id_ = params.accountLocalId,
      name_ = params.name,
      email_ = params.email,
    }, callback)
  end)
end

return M
