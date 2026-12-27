local console = require("discourse-graphs.utils.console")
local errors = require("discourse-graphs.utils.errors")
local json = require("discourse-graphs.utils.json")
local localStorage = require("discourse-graphs.utils.localStorage")

local M = {}

M.RETRY_DELAY_MS = 1000

local REQUEST_TIMEOUT_SECONDS = 60
local CONNECT_TIMEOUT_SECONDS = 10
local PROCESS_GRACE_MS = 5000
local MS_PER_SECOND = 1000
local SESSION_EXPIRY_MARGIN_SECONDS = 90
local REFRESH_FAILURE_COOLDOWN_SECONDS = 60
local MAX_RETRIES = 3
local RETRYABLE_STATUS_CODES = { 520, 503 }
local TIMEOUT_EXIT_CODE = 28
local FIRST_SERVER_ERROR_STATUS = 500
local SIGNED_OUT_STATUS_CODES = { 401, 403, 404 }
local UPLOAD_CACHE_CONTROL = "max-age=3600"
local FIRST_SUCCESS_STATUS = 200
local LAST_SUCCESS_STATUS = 299
local WRITE_OUT = "\n%{http_code} %{size_header}"
local TRAILER_PATTERN = "\n(%d+) (%d+)$"
local JSON_CONTENT_TYPE = "application/json"
local CONFIG_ESCAPES = {
  ["\\"] = "\\\\",
  ['"'] = '\\"',
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
  ["\v"] = "\\v",
}
local MESSAGE_KEYS = { "message", "msg", "error_description", "error" }
local RESOLUTION_BY_IGNORE_DUPLICATES = {
  [true] = "resolution=ignore-duplicates",
  [false] = "resolution=merge-duplicates",
}

---@class HttpRequest
---@field method string
---@field url string
---@field headers? table<string, string>
---@field body? string
---@field bodyFile? string
---@field timeoutSeconds? integer

---@class HttpResponse
---@field status integer
---@field headers table<string, string>
---@field body string
---@field data? unknown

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

---@class UpsertOptions
---@field onConflict? string
---@field ignoreDuplicates? boolean
---@field select? string

local quote = function(value)
  return '"' .. (tostring(value):gsub('[\\"\n\r\t\v]', CONFIG_ESCAPES)) .. '"'
end

local toConfig = function(request)
  local lines = {
    "silent",
    "show-error",
    "globoff",
    "dump-header = " .. quote("-"),
    "write-out = " .. quote(WRITE_OUT),
    "max-time = " .. (request.timeoutSeconds or REQUEST_TIMEOUT_SECONDS),
    "connect-timeout = " .. CONNECT_TIMEOUT_SECONDS,
    "request = " .. quote(request.method),
    "url = " .. quote(request.url),
    "header = " .. quote("Expect:"),
  }
  local names = vim.tbl_keys(request.headers or {})
  table.sort(names)
  for _, name in ipairs(names) do
    table.insert(
      lines,
      "header = " .. quote(string.format("%s: %s", name, request.headers[name]))
    )
  end
  if request.bodyFile then
    table.insert(lines, "data-binary = " .. quote("@" .. request.bodyFile))
  end
  if request.body then
    table.insert(lines, "data-raw = " .. quote(request.body))
  end
  return table.concat(lines, "\n") .. "\n"
end

local parseHeaders = function(headerText)
  local headers = {}
  for line in vim.gsplit(headerText, "\r\n", { plain = true }) do
    local name, value = line:match("^([^:]+):%s*(.*)$")
    if name then
      headers[name:lower()] = value
    end
  end
  return headers
end

local decodeBody = function(body)
  if body == "" then
    return nil
  end
  local ok, data = pcall(vim.json.decode, body, {
    luanil = { object = true, array = true },
  })
  if not ok then
    return nil
  end
  return data
end

local toFailureMessage = function(status, body, data)
  if type(data) == "table" then
    for _, key in ipairs(MESSAGE_KEYS) do
      if type(data[key]) == "string" and data[key] ~= "" then
        return data[key]
      end
    end
  end
  if body ~= "" then
    return string.format("Server responded with %d: %s", status, body)
  end
  return string.format("Server responded with %d", status)
end

local toFailure = function(status, headers, body, data)
  local details = type(data) == "table" and data or {}
  return errors.new("network", toFailureMessage(status, body, data), {
    status = status,
    retryAfter = headers["retry-after"],
    code = details.code,
    statusCode = details.statusCode,
    details = details.details,
    hint = details.hint,
    body = body,
  })
end

local toResult = function(completed)
  if completed.code ~= 0 then
    local message = vim.trim(completed.stderr or "")
    if message == "" then
      message = string.format("curl exited with code %d", completed.code)
    end
    return errors.new("network", message, { exitCode = completed.code }), nil
  end

  local output = completed.stdout or ""
  local trailerStart, _, statusText, headerSize = output:find(TRAILER_PATTERN)
  if not trailerStart then
    return errors.new("network", "Unreadable response from curl", {}), nil
  end
  local status = tonumber(statusText)
  local body = output:sub(tonumber(headerSize) + 1, trailerStart - 1)
  local headers = parseHeaders(output:sub(1, tonumber(headerSize)))
  local data = decodeBody(body)
  if status < FIRST_SUCCESS_STATUS or status > LAST_SUCCESS_STATUS then
    return toFailure(status, headers, body, data), nil
  end
  return nil,
    {
      status = status,
      headers = headers,
      body = body,
      data = data,
    }
end

local encodePathSegment = function(value)
  return (
    tostring(value):gsub("[^%w%-_%.~]", function(character)
      return string.format("%%%02X", character:byte())
    end)
  )
end

local encodePath = function(path)
  local segments = vim.split(path, "/", { plain = true })
  return table.concat(vim.tbl_map(encodePathSegment, segments), "/")
end

local withoutUnquotedSpaces = function(columns)
  local isQuoted = false
  return (
    columns:gsub('[%s"]', function(character)
      if character == '"' then
        isQuoted = not isQuoted
        return character
      end
      return isQuoted and character or ""
    end)
  )
end

local toQueryString = function(query)
  local names = vim.tbl_keys(query or {})
  table.sort(names)
  local pairsList = {}
  for _, name in ipairs(names) do
    local values = query[name]
    if type(values) ~= "table" then
      values = { values }
    end
    for _, value in ipairs(values) do
      if name == "select" then
        value = withoutUnquotedSpaces(value)
      end
      table.insert(
        pairsList,
        string.format("%s=%s", name, encodePathSegment(value))
      )
    end
  end
  if #pairsList == 0 then
    return ""
  end
  return "?" .. table.concat(pairsList, "&")
end

local toJsonValue
toJsonValue = function(value)
  if type(value) ~= "table" or value == vim.NIL then
    return value
  end
  if json.isObject(value) then
    local object = json.object({}, json.keys(value))
    for _, key in ipairs(json.keys(value)) do
      object[key] = toJsonValue(value[key])
    end
    return object
  end
  if type(next(value)) == "string" then
    local keys = vim.tbl_keys(value)
    table.sort(keys)
    local object = json.object({}, keys)
    for _, key in ipairs(keys) do
      object[key] = toJsonValue(value[key])
    end
    return object
  end
  return vim.tbl_map(toJsonValue, value)
end

local toAuthHeaders = function(client)
  local token = client.session and client.session.accessToken
    or client.supabasePublishableKey
  return {
    apikey = client.supabasePublishableKey,
    Authorization = "Bearer " .. token,
  }
end

local toDataCallback = function(callback)
  return function(err, response)
    if err then
      callback(err, nil)
      return
    end
    callback(nil, response.data)
  end
end

local toColumnsParameter = function(values)
  if not vim.islist(values) or #values == 0 then
    return nil
  end
  local isKnown = {}
  local columns = {}
  for _, row in ipairs(values) do
    for _, key in ipairs(json.keys(toJsonValue(row))) do
      if not isKnown[key] then
        isKnown[key] = true
        table.insert(columns, string.format('"%s"', key))
      end
    end
  end
  return #columns > 0 and table.concat(columns, ",") or nil
end

local isRetryable = function(err)
  if err.cause.status then
    return vim.list_contains(RETRYABLE_STATUS_CODES, err.cause.status)
  end
  return err.cause.exitCode ~= nil and err.cause.exitCode ~= TIMEOUT_EXIT_CODE
end

local toRetryDelay = function(err, attemptCount)
  local retryAfter = err.cause.retryAfter
  if retryAfter then
    local seconds = tonumber(retryAfter:match("^%s*(%d+)")) or 0
    return seconds * MS_PER_SECOND
  end
  return M.RETRY_DELAY_MS * 2 ^ attemptCount
end

local requestWithRetry
requestWithRetry = function(request, attemptCount, callback)
  if attemptCount > 0 then
    request.headers["X-Retry-Count"] = tostring(attemptCount)
  end
  M.request(request, function(err, response)
    local canRetry = request.method == "GET" and attemptCount < MAX_RETRIES
    if not err or not canRetry or not isRetryable(err) then
      callback(err, response)
      return
    end
    vim.defer_fn(
      errors.guard("Network request", function()
        requestWithRetry(request, attemptCount + 1, callback)
      end),
      toRetryDelay(err, attemptCount)
    )
  end)
end

local requestRest = function(client, params, callback)
  M.getSession(client, function()
    local headers = toAuthHeaders(client)
    if params.method ~= "GET" then
      headers["Content-Type"] = JSON_CONTENT_TYPE
    end
    if params.prefer then
      headers.Prefer = params.prefer
    end
    requestWithRetry({
      method = params.method,
      url = string.format(
        "%s/rest/v1/%s%s",
        client.supabaseUrl,
        params.path,
        toQueryString(params.query)
      ),
      headers = headers,
      body = params.values ~= nil and M.encodeBody(params.values) or nil,
    }, 0, callback)
  end)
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
  client.session = stored and fromAuthData(decodeBody(stored)) or nil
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
  M.request({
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
    body = M.encodeBody(body),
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

---@generic T
---@param fn fun(): T
---@param callback fun(err?: DgError, result?: T)
function M.run(fn, callback)
  local thread = coroutine.create(fn)
  local step
  step = function(...)
    local resumed = vim.F.pack_len(coroutine.resume(thread, ...))
    if not resumed[1] then
      local err = resumed[2]
      callback(errors.is(err) and err or errors.new("unknown", tostring(err)))
      return
    end
    if coroutine.status(thread) == "dead" then
      callback(nil, resumed[2])
      return
    end
    local isResumed = false
    local resume = function(...)
      if not isResumed then
        isResumed = true
        step(...)
      end
    end
    local isStarted, startError = pcall(resumed[2], resume)
    if not isStarted then
      if isResumed then
        error(startError, 0)
      end
      resume(startError)
    end
  end
  step()
end

---@param start fun(callback: fun(err?: DgError, result?: unknown))
---@return DgError?
---@return unknown
function M.try(start)
  return coroutine.yield(start)
end

---@param start fun(callback: fun(err?: DgError, result?: unknown))
---@return unknown
function M.await(start)
  local err, result = coroutine.yield(start)
  if err then
    error(err, 0)
  end
  return result
end

---@param value unknown
---@return string
function M.encodeBody(value)
  return json.encode(toJsonValue(value))
end

---@param request HttpRequest
---@param callback fun(err?: DgError, response?: HttpResponse)
function M.request(request, callback)
  local timeoutSeconds = request.timeoutSeconds or REQUEST_TIMEOUT_SECONDS
  vim.system({ "curl", "--no-verbose", "--config", "-" }, {
    stdin = toConfig(request),
    text = false,
    timeout = timeoutSeconds * MS_PER_SECOND + PROCESS_GRACE_MS,
  }, function(completed)
    local err, response = toResult(completed)
    vim.schedule(errors.guard("Network request", function()
      callback(err, response)
    end))
  end)
end

---@param values (string|number)[]
---@return string
function M.inList(values)
  local isKnown = {}
  local items = {}
  for _, value in ipairs(values) do
    if not isKnown[value] then
      isKnown[value] = true
      local text = tostring(value)
      table.insert(items, text:find("[,()]") and '"' .. text .. '"' or text)
    end
  end
  return string.format("in.(%s)", table.concat(items, ","))
end

---@param values (string|number)[]
---@return string
function M.toArrayLiteral(values)
  return string.format("{%s}", table.concat(vim.tbl_map(tostring, values), ","))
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
    M.request({
      method = "POST",
      url = client.supabaseUrl .. "/auth/v1/logout?scope=global",
      headers = toAuthHeaders(client),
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

---@param client DGSupabaseClient
---@param tableName string
---@param query table<string, string|string[]>
---@param callback fun(err?: DgError, rows?: table[])
function M.select(client, tableName, query, callback)
  requestRest(
    client,
    { method = "GET", path = tableName, query = query },
    toDataCallback(callback)
  )
end

---@param client DGSupabaseClient
---@param tableName string
---@param query table<string, string|string[]>
---@param callback fun(err?: DgError, rows?: table[])
function M.selectWithNulls(client, tableName, query, callback)
  requestRest(
    client,
    { method = "GET", path = tableName, query = query },
    function(err, response)
      if err then
        callback(err, nil)
        return
      end
      callback(nil, vim.json.decode(response.body))
    end
  )
end

---@param client DGSupabaseClient
---@param tableName string
---@param query table<string, string|string[]>
---@param callback fun(err?: DgError, row?: table)
function M.maybeSingle(client, tableName, query, callback)
  M.select(client, tableName, query, function(err, rows)
    if err then
      callback(err, nil)
      return
    end
    if #rows > 1 then
      callback(
        errors.new(
          "network",
          "JSON object requested, multiple (or no) rows returned"
        ),
        nil
      )
      return
    end
    callback(nil, rows[1])
  end)
end

---@param client DGSupabaseClient
---@param params { table: string, query: table<string, string|string[]>, limit?: integer }
---@param callback fun(err?: DgError, rows?: table[])
function M.getAllPages(client, params, callback)
  if not params.query.order then
    error("Missing order clause on paginated query", 0)
  end
  local limit = params.limit or 200
  local rows = {}
  local fetchPage
  fetchPage = function(offset)
    local query = vim.tbl_extend("force", {}, params.query, {
      offset = tostring(offset),
      limit = tostring(limit),
    })
    M.select(client, params.table, query, function(err, data)
      if err then
        callback(err, nil)
        return
      end
      vim.list_extend(rows, data)
      if #data < limit then
        callback(nil, rows)
        return
      end
      fetchPage(offset + #data)
    end)
  end
  fetchPage(0)
end

---@param client DGSupabaseClient
---@param tableName string
---@param values table
---@param callback fun(err?: DgError, rows?: table[])
function M.insert(client, tableName, values, callback)
  requestRest(client, {
    method = "POST",
    path = tableName,
    query = { columns = toColumnsParameter(values) },
    values = values,
  }, toDataCallback(callback))
end

---@param client DGSupabaseClient
---@param params { table: string, values: table, options?: UpsertOptions }
---@param callback fun(err?: DgError, rows?: table[])
function M.upsert(client, params, callback)
  local options = params.options or {}
  local prefer =
    { RESOLUTION_BY_IGNORE_DUPLICATES[options.ignoreDuplicates == true] }
  if options.select then
    table.insert(prefer, "return=representation")
  end
  requestRest(client, {
    method = "POST",
    path = params.table,
    query = {
      on_conflict = options.onConflict,
      select = options.select,
      columns = toColumnsParameter(params.values),
    },
    prefer = table.concat(prefer, ","),
    values = params.values,
  }, toDataCallback(callback))
end

---@param client DGSupabaseClient
---@param params { table: string, query: table<string, string|string[]>, values: table }
---@param callback fun(err?: DgError, rows?: table[])
function M.update(client, params, callback)
  requestRest(client, {
    method = "PATCH",
    path = params.table,
    query = params.query,
    values = params.values,
  }, toDataCallback(callback))
end

---@param client DGSupabaseClient
---@param tableName string
---@param query table<string, string|string[]>
---@param callback fun(err?: DgError, rows?: table[])
function M.delete(client, tableName, query, callback)
  requestRest(
    client,
    { method = "DELETE", path = tableName, query = query },
    toDataCallback(callback)
  )
end

---@param client DGSupabaseClient
---@param functionName string
---@param args table
---@param callback fun(err?: DgError, data?: unknown)
function M.rpc(client, functionName, args, callback)
  requestRest(client, {
    method = "POST",
    path = "rpc/" .. functionName,
    values = args,
  }, toDataCallback(callback))
end

---@param client DGSupabaseClient
---@param functionName string
---@param body table
---@param callback fun(err?: DgError, data?: unknown)
function M.invoke(client, functionName, body, callback)
  M.getSession(client, function()
    local headers = toAuthHeaders(client)
    headers["Content-Type"] = JSON_CONTENT_TYPE
    M.request({
      method = "POST",
      url = string.format(
        "%s/functions/v1/%s",
        client.supabaseUrl,
        functionName
      ),
      headers = headers,
      body = M.encodeBody(body),
    }, toDataCallback(callback))
  end)
end

---@param client DGSupabaseClient
---@param params { bucket: string, path: string, filePath: string, contentType: string }
---@param callback fun(err?: DgError, data?: unknown)
function M.upload(client, params, callback)
  M.getSession(client, function()
    local headers = toAuthHeaders(client)
    headers["Content-Type"] = params.contentType
    headers["Cache-Control"] = UPLOAD_CACHE_CONTROL
    headers["x-upsert"] = "false"
    M.request({
      method = "POST",
      url = string.format(
        "%s/storage/v1/object/%s/%s",
        client.supabaseUrl,
        params.bucket,
        encodePath(params.path)
      ),
      headers = headers,
      bodyFile = params.filePath,
    }, toDataCallback(callback))
  end)
end

---@param client DGSupabaseClient
---@param params { bucket: string, path: string }
---@param callback fun(err?: DgError, content?: string)
function M.download(client, params, callback)
  M.getSession(client, function()
    M.request({
      method = "GET",
      url = string.format(
        "%s/storage/v1/object/%s/%s",
        client.supabaseUrl,
        params.bucket,
        encodePath(params.path)
      ),
      headers = toAuthHeaders(client),
    }, function(err, response)
      if err then
        callback(err, nil)
        return
      end
      callback(nil, response.body)
    end)
  end)
end

return M
