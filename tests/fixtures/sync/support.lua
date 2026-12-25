local helpers = dofile("tests/helpers.lua")

local M = {}

local EMBEDDING_DIMENSIONS = 1536
local LOCALHOST = "127.0.0.1"
local AWAIT_TIMEOUT_MS = 60000
local AWAIT_INTERVAL_MS = 20

M.SKIP_MESSAGE = "Set DG_TEST_SUPABASE_URL and DG_TEST_SUPABASE_PUBLISHABLE_KEY"
  .. " to a local Supabase to run this case"

local stateHome = vim.fn.tempname() .. "-state"
vim.env.XDG_STATE_HOME = stateHome

local embeddingsServer = nil

local servers = {}

local toEmbeddingsResponse = function(requestBody)
  local input = vim.json.decode(requestBody).input
  local vector = "[" .. string.rep("0.01", EMBEDDING_DIMENSIONS, ",") .. "]"
  local item = '{"embedding":' .. vector .. "}"
  local body = '{"data":[' .. string.rep(item, #input, ",") .. "]}"
  return table.concat({
    "HTTP/1.1 200 OK",
    "Content-Type: application/json",
    "Content-Length: " .. #body,
    "Connection: close",
    "",
    body,
  }, "\r\n")
end

local readRequestBody = function(received)
  local headerEnd = received:find("\r\n\r\n", 1, true)
  if not headerEnd then
    return nil
  end
  local length = tonumber(received:lower():match("content%-length:%s*(%d+)"))
  local body = received:sub(headerEnd + 4)
  if #body < (length or 0) then
    return nil
  end
  return body
end

---@param status string
---@param body string
---@return string
function M.toResponse(status, body)
  return table.concat({
    "HTTP/1.1 " .. status,
    "Content-Type: application/json",
    "Content-Length: " .. #body,
    "Connection: close",
    "",
    body,
  }, "\r\n")
end

---@param server uv.uv_tcp_t
function M.closeAfterCase(server)
  table.insert(servers, server)
end

local isComplete = function(received)
  local headerEnd = received:find("\r\n\r\n", 1, true)
  if not headerEnd then
    return false
  end
  local length = tonumber(received:lower():match("content%-length:%s*(%d+)"))
  return #received - headerEnd - 3 >= (length or 0)
end

---@param response string
---@return { url: string, request?: string, count?: integer }
function M.startServer(response)
  local server = assert(vim.uv.new_tcp())
  assert(server:bind("127.0.0.1", 0))
  local capture = { url = "http://127.0.0.1:" .. server:getsockname().port }
  server:listen(4, function()
    local socket = assert(vim.uv.new_tcp())
    server:accept(socket)
    local received = ""
    socket:read_start(function(_, chunk)
      received = received .. (chunk or "")
      if not isComplete(received) then
        return
      end
      capture.request = received
      capture.count = (capture.count or 0) + 1
      socket:read_stop()
      socket:write(response, function()
        socket:close()
      end)
    end)
  end)
  M.closeAfterCase(server)
  return capture
end

---@return boolean
function M.isBackendConfigured()
  return (vim.env.DG_TEST_SUPABASE_URL or "") ~= ""
    and (vim.env.DG_TEST_SUPABASE_PUBLISHABLE_KEY or "") ~= ""
end

---@return { port: integer, requests: string[] }
function M.startEmbeddingsServer()
  if embeddingsServer then
    return embeddingsServer
  end
  local server = assert(vim.uv.new_tcp())
  assert(server:bind(LOCALHOST, 0))
  embeddingsServer =
    { handle = server, port = server:getsockname().port, requests = {} }
  server:listen(16, function()
    local socket = assert(vim.uv.new_tcp())
    server:accept(socket)
    local received = ""
    socket:read_start(function(_, chunk)
      received = received .. (chunk or "")
      local body = readRequestBody(received)
      if not body then
        return
      end
      table.insert(embeddingsServer.requests, body)
      socket:read_stop()
      socket:write(toEmbeddingsResponse(body), function()
        socket:close()
      end)
    end)
  end)
  return embeddingsServer
end

function M.setup()
  require("discourse-graphs").setup({
    supabaseUrl = vim.env.DG_TEST_SUPABASE_URL,
    supabasePublishableKey = vim.env.DG_TEST_SUPABASE_PUBLISHABLE_KEY,
    nextApiRoot = string.format(
      "http://%s:%d/api",
      LOCALHOST,
      M.startEmbeddingsServer().port
    ),
  })
end

---@param start fun(callback: fun(err?: DgError, result?: unknown))
---@return DgError?
---@return unknown
function M.await(start)
  local outcome = nil
  start(function(err, result)
    outcome = { err = err, result = result }
  end)
  vim.wait(AWAIT_TIMEOUT_MS, function()
    return outcome ~= nil
  end, AWAIT_INTERVAL_MS)
  assert(outcome, "The operation did not finish in time")
  return outcome.err, outcome.result
end

---@param start fun(callback: fun(err?: DgError, result?: unknown))
---@return unknown
function M.awaitOk(start)
  local err, result = M.await(start)
  assert(not err, err and tostring(err.message))
  return result
end

---@param run fun()
---@return { url: string, body?: string }[]
function M.captureRequests(run)
  local requests = {}
  local system = vim.system
  vim.system = function(arguments, options, ...)
    local body = options.stdin:match('data%-raw = "(.-)"\n')
    table.insert(requests, {
      url = options.stdin:match('url = "[^"]-/(%w+/v1/[^"]+)"'),
      body = body and body:gsub("\\(.)", "%1"),
    })
    return system(arguments, options, ...)
  end
  local ok, err = pcall(run)
  vim.system = system
  assert(ok, err)
  return requests
end

function M.cleanup()
  for _, server in ipairs(servers) do
    server:close()
  end
  servers = {}
  if embeddingsServer then
    embeddingsServer.handle:close()
    embeddingsServer = nil
  end
  require("discourse-graphs.utils.supabaseContext").unload()
  vim.fn.delete(stateHome, "rf")
  helpers.cleanup()
end

return M
