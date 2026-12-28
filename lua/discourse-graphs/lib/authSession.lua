local console = require("discourse-graphs.lib.console")
local errors = require("discourse-graphs.lib.errors")
local httpRequest = require("discourse-graphs.lib.httpRequest")
local json = require("discourse-graphs.lib.json")
local localStorage = require("discourse-graphs.lib.localStorage")

local M = {}

local SESSION_EXPIRY_MARGIN_SECONDS = 90
local REFRESH_FAILURE_COOLDOWN_SECONDS = 60
local FIRST_SERVER_ERROR_STATUS = 500
local SIGNED_OUT_STATUS_CODES = { 401, 403, 404 }
local JSON_CONTENT_TYPE = "application/json"

---@class SupabaseSession
---@field accessToken string
---@field refreshToken string
---@field expiresAt integer
---@field userId string
---@field email string

---@class DGSupabaseClient
---@field supabaseUrl string
---@field supabasePublishableKey string
---@field session? SupabaseSession
---@field storageKey? string

---@param client DGSupabaseClient
---@return table<string, string>
function M.toAuthHeaders(client)
  local token = client.session and client.session.accessToken
    or client.supabasePublishableKey
  return {
    apikey = client.supabasePublishableKey,
    Authorization = "Bearer " .. token,
  }
end

local toStoredSession = function(session)
  return json.encode(json.object({
    access_token = session.accessToken,
    refresh_token = session.refreshToken,
    expires_at = session.expiresAt,
    user = json.object({ id = session.userId, email = session.email }),
  }))
end

local fromAuthData = function(data)
  local isSession = type(data) == "table"
    and type(data.access_token) == "string"
    and type(data.refresh_token) == "string"
    and type(data.expires_at or data.expires_in) == "number"
  if not isSession then
    return nil
  end
  local user = data.user or {}
  return {
    accessToken = data.access_token,
    refreshToken = data.refresh_token,
    expiresAt = data.expires_at or os.time() + data.expires_in,
    userId = user.id,
    email = user.email,
  }
end

local loadSession = function(client)
  if not client.storageKey then
    return client.session
  end
  local stored = localStorage.getItem(client.storageKey)
  client.session = stored and fromAuthData(httpRequest.decodeBody(stored))
    or nil
  return client.session
end

local saveSession = function(client, session)
  client.session = session
  client.refreshFailure = nil
  if not client.storageKey then
    return
  end
  local ok, err =
    pcall(localStorage.setItem, client.storageKey, toStoredSession(session))
  if not ok then
    console.error("Could not store the session:", err)
  end
end

local removeSession = function(client)
  client.session = nil
  client.refreshFailure = nil
  if client.storageKey then
    localStorage.removeItem(client.storageKey)
  end
end

local requestToken = function(client, grantType, body, callback)
  httpRequest.request({
    method = "POST",
    url = string.format(
      "%s/auth/v1/token?grant_type=%s",
      client.supabaseUrl,
      grantType
    ),
    headers = {
      apikey = client.supabasePublishableKey,
      Authorization = "Bearer " .. client.supabasePublishableKey,
      ["Content-Type"] = JSON_CONTENT_TYPE,
    },
    body = httpRequest.encodeBody(body),
  }, function(err, response)
    if err then
      callback(err, nil)
      return
    end
    local session = fromAuthData(response.data)
    if not session then
      callback(errors.new("network", "Auth session missing!", {}), nil)
      return
    end
    callback(nil, session)
  end)
end

local isRetryableAuthFailure = function(err)
  local status = err.cause.status
  if status then
    return status >= FIRST_SERVER_ERROR_STATUS
  end
  return err.cause.exitCode ~= nil
end

local keepRefreshFailure = function(client, refreshToken, err)
  local stored = loadSession(client)
  local isStillValid = stored and stored.expiresAt > os.time()
  if not isStillValid and not isRetryableAuthFailure(err) then
    removeSession(client)
  end
  client.refreshFailure = {
    refreshToken = refreshToken,
    error = err,
    expiresAt = os.time() + REFRESH_FAILURE_COOLDOWN_SECONDS,
  }
end

local callRefreshToken = function(client, refreshToken, callback)
  local failure = client.refreshFailure
  if
    failure
    and failure.refreshToken == refreshToken
    and os.time() < failure.expiresAt
  then
    callback(failure.error, nil)
    return
  end
  if client.refreshCallbacks then
    table.insert(client.refreshCallbacks, callback)
    return
  end
  client.refreshCallbacks = { callback }
  requestToken(
    client,
    "refresh_token",
    { refresh_token = refreshToken },
    function(err, session)
      if err then
        keepRefreshFailure(client, refreshToken, err)
      else
        saveSession(client, session)
      end
      local callbacks = client.refreshCallbacks
      client.refreshCallbacks = nil
      for _, done in ipairs(callbacks) do
        done(err, session)
      end
    end
  )
end

---@param supabaseConfig { supabaseUrl: string, supabasePublishableKey: string, storageKey?: string }
---@return DGSupabaseClient
function M.createClient(supabaseConfig)
  return {
    supabaseUrl = (supabaseConfig.supabaseUrl:gsub("/+$", "")),
    supabasePublishableKey = supabaseConfig.supabasePublishableKey,
    storageKey = supabaseConfig.storageKey,
    session = nil,
  }
end

---@param client DGSupabaseClient
---@param callback fun(err?: DgError, session?: SupabaseSession)
function M.getSession(client, callback)
  local session = loadSession(client)
  if
    not session
    or session.expiresAt - os.time() >= SESSION_EXPIRY_MARGIN_SECONDS
  then
    callback(nil, session)
    return
  end
  callRefreshToken(client, session.refreshToken, function(err, refreshed)
    if not err then
      callback(nil, refreshed)
      return
    end
    local stored = loadSession(client)
    if stored and stored.expiresAt > os.time() then
      callback(nil, stored)
      return
    end
    callback(err, nil)
  end)
end

---@param client DGSupabaseClient
---@param callback fun(err?: DgError, session?: SupabaseSession)
function M.refreshSession(client, callback)
  M.getSession(client, function(err, session)
    if err then
      callback(err, nil)
      return
    end
    if not session then
      callback(errors.new("network", "Auth session missing!", {}), nil)
      return
    end
    callRefreshToken(client, session.refreshToken, callback)
  end)
end

---@param client DGSupabaseClient
---@param callback fun(err?: DgError)
function M.signOut(client, callback)
  M.getSession(client, function(sessionError, session)
    if sessionError then
      callback(sessionError)
      return
    end
    if not session then
      removeSession(client)
      callback(nil)
      return
    end
    httpRequest.request({
      method = "POST",
      url = client.supabaseUrl .. "/auth/v1/logout?scope=global",
      headers = M.toAuthHeaders(client),
    }, function(err)
      removeSession(client)
      local isSignedOut = not err
        or vim.list_contains(SIGNED_OUT_STATUS_CODES, err.cause.status)
      callback(not isSignedOut and err or nil)
    end)
  end)
end

---@param client DGSupabaseClient
---@param credentials { email: string, password: string }
---@param callback fun(err?: DgError, session?: SupabaseSession)
function M.signInWithPassword(client, credentials, callback)
  requestToken(client, "password", {
    email = credentials.email,
    password = credentials.password,
  }, function(err, session)
    if err then
      callback(err, nil)
      return
    end
    saveSession(client, session)
    callback(nil, session)
  end)
end

return M
