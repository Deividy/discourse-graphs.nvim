local errors = require("discourse-graphs.lib.errors")
local json = require("discourse-graphs.lib.json")

local M = {}

local REQUEST_TIMEOUT_SECONDS = 60
local CONNECT_TIMEOUT_SECONDS = 10
local PROCESS_GRACE_MS = 5000
local MS_PER_SECOND = 1000
local FIRST_SUCCESS_STATUS = 200
local LAST_SUCCESS_STATUS = 299
local WRITE_OUT = "\n%{http_code} %{size_header}"
local TRAILER_PATTERN = "\n(%d+) (%d+)$"
local CONFIG_ESCAPES = {
  ["\\"] = "\\\\",
  ['"'] = '\\"',
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
  ["\v"] = "\\v",
}
local MESSAGE_KEYS = { "message", "msg", "error_description", "error" }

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

---@param body string
---@return unknown?
function M.decodeBody(body)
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
  local data = M.decodeBody(body)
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

---@param value unknown
---@return unknown
function M.toJsonValue(value)
  if type(value) ~= "table" or value == vim.NIL then
    return value
  end
  if not json.isObject(value) then
    return vim.tbl_map(M.toJsonValue, value)
  end
  local keys = json.keys(value)
  local object = json.object({}, keys)
  for _, key in ipairs(keys) do
    object[key] = M.toJsonValue(value[key])
  end
  return object
end

---@param value unknown
---@return string
function M.encodeBody(value)
  return json.encode(M.toJsonValue(value))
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

return M
