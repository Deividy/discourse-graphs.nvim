local authSession = require("discourse-graphs.lib.authSession")
local errors = require("discourse-graphs.lib.errors")
local httpRequest = require("discourse-graphs.lib.httpRequest")
local json = require("discourse-graphs.lib.json")

local M = {}

M.RETRY_DELAY_MS = 1000
local MS_PER_SECOND = 1000
local MAX_RETRIES = 3
local RETRYABLE_STATUS_CODES = { 520, 503 }
local TIMEOUT_EXIT_CODE = 28
local UPLOAD_CACHE_CONTROL = "max-age=3600"
local JSON_CONTENT_TYPE = "application/json"
local RESOLUTION_BY_IGNORE_DUPLICATES = {
  [true] = "resolution=ignore-duplicates",
  [false] = "resolution=merge-duplicates",
}

---@class UpsertOptions
---@field onConflict? string
---@field ignoreDuplicates? boolean
---@field select? string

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
    for _, key in ipairs(json.keys(httpRequest.toJsonValue(row))) do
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
  httpRequest.request(request, function(err, response)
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
  authSession.getSession(client, function()
    local headers = authSession.toAuthHeaders(client)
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
      body = params.values ~= nil and httpRequest.encodeBody(params.values)
        or nil,
    }, 0, callback)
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
  authSession.getSession(client, function()
    local headers = authSession.toAuthHeaders(client)
    headers["Content-Type"] = JSON_CONTENT_TYPE
    httpRequest.request({
      method = "POST",
      url = string.format(
        "%s/functions/v1/%s",
        client.supabaseUrl,
        functionName
      ),
      headers = headers,
      body = httpRequest.encodeBody(body),
    }, toDataCallback(callback))
  end)
end

---@param client DGSupabaseClient
---@param params { bucket: string, path: string, filePath: string, contentType: string }
---@param callback fun(err?: DgError, data?: unknown)
function M.upload(client, params, callback)
  authSession.getSession(client, function()
    local headers = authSession.toAuthHeaders(client)
    headers["Content-Type"] = params.contentType
    headers["Cache-Control"] = UPLOAD_CACHE_CONTROL
    headers["x-upsert"] = "false"
    httpRequest.request({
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
  authSession.getSession(client, function()
    httpRequest.request({
      method = "GET",
      url = string.format(
        "%s/storage/v1/object/%s/%s",
        client.supabaseUrl,
        params.bucket,
        encodePath(params.path)
      ),
      headers = authSession.toAuthHeaders(client),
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
