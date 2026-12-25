local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local contextFunctions = require("discourse-graphs.utils.contextFunctions")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local files = require("discourse-graphs.utils.files")
local localStorage = require("discourse-graphs.utils.localStorage")
local mimeType = require("discourse-graphs.utils.mimeType")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = support.cleanup } })

local VALID_SPACE = {
  name = "Workspace",
  url = "obsidian:0123456789abcdef",
  platform = "Obsidian",
  password = "12345678",
}

T["identity: the account id is the bare workspace name plus six"] = function()
  local accountLocalId =
    supabaseContext.generateAccountLocalId("My Workspace-2 é")
  eq(accountLocalId:match("^MyWorkspace2[0-9A-Z]+$") ~= nil, true)
  eq(#accountLocalId, #"MyWorkspace2" + 6)
end

T["identity: a notes folder has one id, kept across restarts"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local id = supabaseContext.getWorkspaceId(plugin)
  eq(id:match("^%x+$") ~= nil and #id, 16)
  eq(supabaseContext.getWorkspaceId(plugin), id)
  eq(supabaseContext.getLocalSpaceUri(plugin), "obsidian:" .. id)
  plugin.space = nil
  eq(supabaseContext.getWorkspaceId(plugin), id)

  local other = helpers.getPlugin(helpers.makeWorkspace())
  eq(supabaseContext.getWorkspaceId(other) ~= id, true)
end

T["identity: the password never enters the notes folder"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local id = supabaseContext.getWorkspaceId(plugin)
  local password = assert(localStorage.getItem("space-password-" .. id))
  eq(#password, 36)
  local folder = plugin.workspacePath .. "/.discourse-graphs"
  for name in vim.fs.dir(folder) do
    local content = helpers.readFile(folder .. "/" .. name)
    eq(content:find(password, 1, true), nil)
  end
  local mode =
    vim.uv.fs_stat(localStorage.getFolder() .. "/space-password-" .. id).mode
  eq(bit.band(mode, tonumber("777", 8)), tonumber("600", 8))
end

T["identity: git does not see the file with the space"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  supabaseContext.getWorkspaceId(plugin)
  local run = function(arguments)
    local command = { "git", "-C", plugin.workspacePath }
    return vim.system(vim.list_extend(command, arguments)):wait()
  end
  eq(run({ "init", "-q" }).code, 0)
  eq(run({ "check-ignore", "-q", ".discourse-graphs/local.json" }).code, 0)
  eq(run({ "check-ignore", "-q", ".discourse-graphs/data.json" }).code, 1)
end

T["identity: a missing password is explained, no space is made"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local id = supabaseContext.getWorkspaceId(plugin)
  localStorage.removeItem("space-password-" .. id)
  local err = support.await(function(callback)
    supabaseContext.getSupabaseContext(plugin, callback)
  end)
  eq(err.code, "notConfigured")
  eq(err.message:find("password", 1, true) ~= nil, true)
  eq(supabaseContext.getWorkspaceId(plugin), id)
end

T["identity: the sign-in email is upstream's"] = function()
  eq(
    contextFunctions.spaceAnonUserEmail("Obsidian", 12),
    "obsidian-12-anon@database.discoursegraphs.com"
  )
end

T["identity: a space needs name, url, platform, password"] = function()
  local with = function(fields)
    return vim.tbl_extend("force", {}, VALID_SPACE, fields)
  end
  eq(contextFunctions.spaceValidator(VALID_SPACE), nil)
  eq(
    contextFunctions.spaceValidator(with({ name = " " })),
    "Missing or invalid name."
  )
  eq(
    contextFunctions.spaceValidator(with({ url = "" })),
    "Missing or invalid URL."
  )
  eq(
    contextFunctions.spaceValidator(with({ platform = "Vim" })),
    "Missing or invalid platform."
  )
  eq(
    contextFunctions.spaceValidator(with({ password = "short" })),
    "password must be at least 8 characters"
  )
end

T["identity: without a configured backend nothing is contacted"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local err, context = support.await(function(callback)
    supabaseContext.getSupabaseContext(plugin, callback)
  end)
  eq(context, nil)
  eq(err.code, "notConfigured")
  eq(
    err.message,
    "Set supabaseUrl, supabasePublishableKey, nextApiRoot in the discourse-graphs config to use sync features"
  )
end

local connect = function(plugin)
  return support.awaitOk(function(callback)
    supabaseContext.getLoggedInClient(plugin, callback)
  end)
end

local listRequests = function(run)
  return vim.tbl_map(function(request)
    return request.url
  end, support.captureRequests(run))
end

T["session: a restart reuses the session and the space"] = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
  support.setup()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local client = connect(plugin)
  local accessToken = client.session.accessToken
  supabaseContext.unload()
  client.session = nil

  local urls = listRequests(function()
    eq(connect(plugin).session.accessToken, accessToken)
  end)
  eq(#urls, 2)
  eq(vim.startswith(urls[1], "rest/v1/Space?"), true)
  eq(urls[2], "rest/v1/rpc/create_account_in_space")
end

T["session: an expired one is renewed with its refresh token"] = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
  support.setup()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local client = connect(plugin)
  local accessToken = client.session.accessToken
  local stored = vim.json.decode(localStorage.getItem(client.storageKey))
  stored.expires_at = os.time() - 1
  localStorage.setItem(client.storageKey, vim.json.encode(stored))

  local urls = listRequests(function()
    connect(plugin)
  end)
  eq(urls, { "auth/v1/token?grant_type=refresh_token" })
  eq(client.session.accessToken ~= accessToken, true)
  eq(client.session.expiresAt > os.time(), true)
end

T["session: another space's account is signed out first"] = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
  support.setup()
  local first = helpers.getPlugin(helpers.makeWorkspace())
  local second = helpers.getPlugin(helpers.makeWorkspace())
  local client = connect(first)
  local firstToken = localStorage.getItem(client.storageKey)
  local otherClient = connect(second)
  localStorage.setItem(otherClient.storageKey, firstToken)
  supabaseContext.unload()

  local urls = listRequests(function()
    connect(second)
  end)
  eq(vim.list_contains(urls, "auth/v1/logout?scope=global"), true)
  eq(vim.list_contains(urls, "functions/v1/create-space"), true)
  eq(urls[2], "auth/v1/token?grant_type=refresh_token")
end

T["identity: a duplicate grant is the only ignorable upsert error"] = function()
  local errors = require("discourse-graphs.utils.errors")
  local duplicate = errors.new("network", "duplicate", { code = "23505" })
  local refused = errors.new("network", "refused", { code = "42501" })
  eq(contextFunctions.isIgnorableUpsertError(nil), true)
  eq(contextFunctions.isIgnorableUpsertError(duplicate), true)
  eq(contextFunctions.isIgnorableUpsertError(refused), false)
end

T["dates: milliseconds and timestamps convert both ways"] = function()
  eq(crossAppConverters.toISOString(0), "1970-01-01T00:00:00.000Z")
  eq(crossAppConverters.toISOString(1798195200123), "2026-12-25T10:40:00.123Z")
  eq(crossAppConverters.toEpochMs("2026-12-25T10:40:00.123456"), 1798195200123)
  eq(crossAppConverters.toEpochMs("2026-12-25T10:40:00"), 1798195200000)
  eq(crossAppConverters.toEpochMs("2024-02-29T23:59:59.9+00:00"), 1709251199900)
end

T["files: the hash is SHA-256 in lowercase hex"] = function()
  eq(
    files.sha256("abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  )
  eq(
    files.sha256(""),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  )
  eq(
    files.sha256(string.rep("a", 1000)),
    "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3"
  )
end

T["files: the mime type comes from the last extension"] = function()
  eq(mimeType.getMimeTypeForPath("attachments/Figure.PNG"), "image/png")
  eq(mimeType.getMimeTypeForPath("Notes/a.b.md"), "text/markdown")
  eq(mimeType.getMimeTypeForPath(".gitignore"), "application/octet-stream")
  eq(mimeType.getMimeTypeForPath("x.constructor"), "application/octet-stream")
end

return T
