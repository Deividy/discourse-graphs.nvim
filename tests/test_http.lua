local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local async = require("discourse-graphs.lib.async")
local authSession = require("discourse-graphs.lib.authSession")
local http = require("discourse-graphs.lib.http")
local httpRequest = require("discourse-graphs.lib.httpRequest")
local localStorage = require("discourse-graphs.lib.localStorage")

local eq = MiniTest.expect.equality

local toResponse = support.toResponse
local startServer = support.startServer

local T = MiniTest.new_set({ hooks = { post_case = support.cleanup } })

local SECRET_TOKEN = "secret-access-token"
local TRICKY_BODY = '{"text":"line one\\nquote \\" backslash \\\\ é","n":1}'

local makeClient = function(capture)
  local client = authSession.createClient({
    supabaseUrl = capture.url .. "/",
    supabasePublishableKey = "publishable",
  })
  client.session = {
    accessToken = SECRET_TOKEN,
    expiresAt = os.time() + 3600,
  }
  return client
end

T["http: the body reaches the server byte for byte"] = function()
  local capture = startServer(toResponse("200 OK", '{"ok":true}'))
  local err, response = support.await(function(callback)
    httpRequest.request({
      method = "POST",
      url = capture.url .. "/echo?select=a,b",
      headers = { ["Content-Type"] = "application/json" },
      body = TRICKY_BODY,
    }, callback)
  end)
  eq(err, nil)
  eq(response.status, 200)
  eq(response.data, { ok = true })
  eq(response.headers["content-type"], "application/json")
  eq(vim.endswith(capture.request, "\r\n\r\n" .. TRICKY_BODY), true)
  eq(vim.startswith(capture.request, "POST /echo?select=a,b HTTP/1.1"), true)
end

T["http: tokens never appear in the process arguments"] = function()
  local capture = startServer(toResponse("200 OK", "[]"))
  local system = vim.system
  local seenArguments = nil
  vim.system = function(arguments, ...)
    seenArguments = arguments
    return system(arguments, ...)
  end
  local err = support.await(function(callback)
    http.select(makeClient(capture), "Space", { select = "id" }, callback)
  end)
  vim.system = system
  eq(err, nil)
  eq(seenArguments, { "curl", "--no-verbose", "--config", "-" })
  local hasToken =
    capture.request:find("Authorization: Bearer " .. SECRET_TOKEN, 1, true)
  eq(hasToken ~= nil, true)
  eq(capture.request:find("apikey: publishable", 1, true) ~= nil, true)
end

T["http: a refusal carries the server's message and code"] = function()
  local body = '{"code":"23505","message":"duplicate key value","details":"d"}'
  local capture = startServer(toResponse("409 Conflict", body))
  local err, rows = support.await(function(callback)
    http.insert(makeClient(capture), "FileReference", { a = 1 }, callback)
  end)
  eq(rows, nil)
  eq(err.code, "network")
  eq(err.message, "duplicate key value")
  eq(err.cause.status, 409)
  eq(err.cause.code, "23505")
end

T["http: an unreachable server is a network error"] = function()
  local server = assert(vim.uv.new_tcp())
  assert(server:bind("127.0.0.1", 0))
  local port = server:getsockname().port
  server:close()
  local err = support.await(function(callback)
    httpRequest.request({
      method = "GET",
      url = "http://127.0.0.1:" .. port .. "/",
      timeoutSeconds = 5,
    }, callback)
  end)
  eq(err.code, "network")
end

T["http: a server that never answers times out"] = function()
  local server = assert(vim.uv.new_tcp())
  assert(server:bind("127.0.0.1", 0))
  server:listen(1, function() end)
  support.closeAfterCase(server)
  local err = support.await(function(callback)
    httpRequest.request({
      method = "GET",
      url = "http://127.0.0.1:" .. server:getsockname().port .. "/",
      timeoutSeconds = 1,
    }, callback)
  end)
  eq(err.code, "network")
end

T["http: filters and upsert options become PostgREST parameters"] = function()
  local capture = startServer(toResponse("201 Created", ""))
  local err = support.await(function(callback)
    http.upsert(makeClient(capture), {
      table = "ResourceAccess",
      values = { { account_uid = "group", space_id = 3 } },
      options = { ignoreDuplicates = true },
    }, callback)
  end)
  eq(err, nil)
  local preferHeader = "Prefer: resolution=ignore-duplicates"
  eq(capture.request:find(preferHeader, 1, true) ~= nil, true)
  eq(
    vim.endswith(capture.request, '[{"account_uid":"group","space_id":3}]'),
    true
  )
  local columns = "%?columns=%%22account_uid%%22%%2C%%22space_id%%22 HTTP"
  eq(capture.request:find(columns) ~= nil, true)
end

T["http: a list filter quotes only the reserved characters"] = function()
  eq(http.inList({ "a", 'b"c', "d,e", "a", 4 }), 'in.(a,b"c,"d,e",4)')
  eq(http.inList({}), "in.()")
end

T["http: a select drops its spaces and a GET has no content type"] = function()
  local capture = startServer(toResponse("200 OK", "[]"))
  local err = support.await(function(callback)
    http.select(
      makeClient(capture),
      "Space",
      { select = 'id, "a b",\n url' },
      callback
    )
  end)
  eq(err, nil)
  eq(
    capture.request:find("?select=id%2C%22a%20b%22%2Curl HTTP", 1, true) ~= nil,
    true
  )
  eq(capture.request:lower():find("content-type", 1, true), nil)
end

T["http: a failed GET is asked again, a failed POST is not"] = function()
  local delay = http.RETRY_DELAY_MS
  http.RETRY_DELAY_MS = 1
  local capture = startServer(toResponse("520 Unknown", "{}"))
  local client = makeClient(capture)
  local selectError = support.await(function(callback)
    http.select(client, "Space", { select = "id" }, callback)
  end)
  eq(selectError.cause.status, 520)
  eq(capture.count, 4)
  eq(capture.request:find("X-Retry-Count: 3", 1, true) ~= nil, true)
  support.await(function(callback)
    http.rpc(client, "file_exists", {}, callback)
  end)
  http.RETRY_DELAY_MS = delay
  eq(capture.count, 5)
end

T["http: an upload sends the storage client's headers"] = function()
  local capture = startServer(toResponse("200 OK", "{}"))
  local filePath = helpers.makeTemporaryFolder() .. "/figure.png"
  helpers.writeFile(filePath, "\0\1\2")
  local err = support.await(function(callback)
    http.upload(makeClient(capture), {
      bucket = "assets",
      path = "folder/a b",
      filePath = filePath,
      contentType = "image/png",
    }, callback)
  end)
  eq(err, nil)
  for _, text in ipairs({
    "POST /storage/v1/object/assets/folder/a%20b HTTP",
    "Cache-Control: max-age=3600",
    "Content-Type: image/png",
    "x-upsert: false",
  }) do
    eq(capture.request:find(text, 1, true) ~= nil, true)
  end
  eq(vim.endswith(capture.request, "\r\n\r\n\0\1\2"), true)
end

local STORAGE_KEY = "sb-127:Workspace-auth-token"

local makeStoredClient = function(capture, expiresIn)
  localStorage.setItem(
    STORAGE_KEY,
    vim.json.encode({
      access_token = "stored-token",
      refresh_token = "stored-refresh",
      expires_at = os.time() + expiresIn,
      user = { id = "1", email = "a@b.c" },
    })
  )
  return authSession.createClient({
    supabaseUrl = capture.url,
    supabasePublishableKey = "publishable",
    storageKey = STORAGE_KEY,
  })
end

local getSession = function(client)
  return support.await(function(callback)
    authSession.getSession(client, callback)
  end)
end

T["session: a stored session is used without a request"] = function()
  local capture = startServer(toResponse("200 OK", "[]"))
  local err, session = getSession(makeStoredClient(capture, 3600))
  eq(err, nil)
  eq(session.accessToken, "stored-token")
  eq(session.email, "a@b.c")
  eq(capture.request, nil)
end

T["session: one close to its expiry is refreshed and stored"] = function()
  local capture = startServer(toResponse(
    "200 OK",
    vim.json.encode({
      access_token = "new-token",
      refresh_token = "new-refresh",
      expires_in = 3600,
      user = { id = "1", email = "a@b.c" },
    })
  ))
  local err, session = getSession(makeStoredClient(capture, 80))
  eq(err, nil)
  eq(session.accessToken, "new-token")
  local line = "POST /auth/v1/token?grant_type=refresh_token HTTP"
  eq(vim.startswith(capture.request, line), true)
  eq(vim.endswith(capture.request, '{"refresh_token":"stored-refresh"}'), true)
  local stored = vim.json.decode(localStorage.getItem(STORAGE_KEY))
  eq(stored.access_token, "new-token")
  eq(stored.refresh_token, "new-refresh")
end

T["session: a refused refresh drops only an expired session"] = function()
  local refused = toResponse("400 Bad Request", '{"msg":"Invalid token"}')
  local capture = startServer(refused)
  local err, session = getSession(makeStoredClient(capture, 60))
  eq(err, nil)
  eq(session.accessToken, "stored-token")

  err, session = getSession(makeStoredClient(capture, -1))
  eq(err.message, "Invalid token")
  eq(session, nil)
  eq(localStorage.getItem(STORAGE_KEY), nil)
end

T["session: only its owner can read the stored file"] = function()
  localStorage.setItem(STORAGE_KEY, "first")
  localStorage.setItem(STORAGE_KEY, "second")
  local folder = localStorage.getFolder()
  eq(localStorage.getItem(STORAGE_KEY), "second")
  eq(vim.startswith(folder, vim.fs.dirname(vim.fn.stdpath("state"))), true)
  eq(vim.uv.fs_stat(folder).mode % 512, tonumber("700", 8))
  local names = vim.tbl_filter(function(name)
    return vim.startswith(name, "sb-")
  end, vim.fn.readdir(folder))
  eq(names, { "sb-127%3AWorkspace-auth-token" })
  eq(vim.uv.fs_stat(folder .. "/" .. names[1]).mode % 512, tonumber("600", 8))
end

T["http: request bodies keep empty objects, nulls and integers"] = function()
  local json = require("discourse-graphs.lib.json")
  eq(
    httpRequest.encodeBody({
      empty = json.object({}),
      list = {},
      missing = vim.NIL,
      stamp = 1798190000123,
    }),
    '{"empty":{},"list":[],"missing":null,"stamp":1798190000123}'
  )
end

T["http: run turns a raised error into the callback's error"] = function()
  local errors = require("discourse-graphs.lib.errors")
  local err, result = support.await(function(callback)
    async.run(function()
      local value = async.await(function(done)
        done(nil, 20)
      end)
      async.await(function(done)
        vim.schedule(function()
          done(errors.new("network", "refused"), nil)
        end)
      end)
      return value
    end, callback)
  end)
  eq(result, nil)
  eq(err.message, "refused")
end

T["http: a request that cannot start reaches the callback once"] = function()
  local received = {}
  async.run(function()
    async.await(function()
      error("EAGAIN", 0)
    end)
  end, function(err)
    table.insert(received, err.message)
  end)
  eq(received, { "EAGAIN" })
end

return T
