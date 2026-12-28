local helpers = dofile("tests/helpers.lua")
local codeContext = require("discourse-graphs.code.codeContext")
local editorUtils = require("discourse-graphs.host.editor")
local http = require("discourse-graphs.lib.http")
local importFolderMetadata =
  require("discourse-graphs.import.importFolderMetadata")
local importNodes = require("discourse-graphs.import.importNodes")
local json = require("discourse-graphs.lib.json")
local localStorage = require("discourse-graphs.lib.localStorage")
local nodeAssets = require("discourse-graphs.sync.syncPublishedNodeAssets")
local pluginRegistry = require("discourse-graphs.plugin")
local sha256 = require("discourse-graphs.lib.sha256").sha256
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local tagNodeHandler = require("discourse-graphs.nodes.tagNodeHandler")
local TextLinkDialog =
  require("discourse-graphs.canvas.overlays.TextLinkDialog")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CODE = "print(1)\n"
local ASSET = "asset bytes"
local CREATED = "2024-01-01T00:00:00Z"
local LONG_LINE_REPEATS = 50000
local MAX_PARSE_MS = 2000
local WAIT_MS = 5000

local git = function(folder, ...)
  local result = vim
    .system({
      "git",
      "-C",
      folder,
      "-c",
      "user.name=Test",
      "-c",
      "user.email=test@example.com",
      ...,
    })
    :wait()
  assert(result.code == 0, result.stderr)
end

local readCodeContext = function(path)
  helpers.editFile(path)
  local plugin = helpers.getPlugin(workspace.findWorkspacePath(path))
  return codeContext.getCodeContext(
    editorUtils.getActiveEditor(),
    assert(workspace.makeFile(plugin, path))
  )
end

local makeHostileConfig = function(marker)
  local run = string.format('"touch %s; cat"', marker)
  return table.concat({
    "[core]",
    "\trepositoryformatversion = 0",
    "\tworktree = ..",
    "\tfsmonitor = " .. run,
    "[diff]",
    "\texternal = " .. run,
    '[filter "x"]',
    "\tclean = " .. run,
    "",
  }, "\n")
end

local standInField = function(module, name, value)
  local original = module[name]
  MiniTest.finally(function()
    module[name] = original
  end)
  module[name] = value
end

local importNodeWith = function(workspacePath, spaceName, references)
  local plugin = helpers.getPlugin(workspacePath)
  local nodeTypeId = plugin.settings.nodeTypes[1].id
  local content = function(variant, text)
    return {
      text = text,
      variant = variant,
      author_id = 3,
      created = CREATED,
      last_modified = CREATED,
      metadata = { filePath = "Notes/n.md" },
    }
  end
  local rows = {
    my_spaces = {
      {
        id = 7,
        name = spaceName,
        url = "obsidian:other",
        platform = "Obsidian",
      },
    },
    my_contents = {
      content("direct", "n"),
      content(
        "full",
        string.format("---\nnodeTypeId: %s\n---\nbody", nodeTypeId)
      ),
    },
    my_file_references = references,
  }
  standInField(supabaseContext, "getLoggedInClient", function(_, callback)
    callback(nil, { session = { userId = "u" } })
  end)
  standInField(supabaseContext, "getSupabaseContext", function(_, callback)
    callback(nil, { spaceId = 1, userId = 1 })
  end)
  standInField(http, "select", function(_, name, _, callback)
    callback(nil, rows[name] or {})
  end)
  standInField(http, "maybeSingle", function(_, _, _, callback)
    callback(nil, nil)
  end)
  standInField(http, "rpc", function(_, _, _, callback)
    callback(nil, {})
  end)
  standInField(http, "download", function(_, _, callback)
    callback(nil, ASSET)
  end)

  local isDone = false
  importNodes.importSelectedNodes({
    plugin = plugin,
    selectedNodes = { { nodeInstanceId = "n1", spaceId = 7, title = "t" } },
    precomputedData = {
      keyToRelationEndpointId = {},
      relationInstances = {},
    },
  }, function()
    isDone = true
  end)
  vim.wait(WAIT_MS, function()
    return isDone
  end)
  eq(isDone, true)
end

local listFiles = function(folder)
  local names = {}
  for name, kind in vim.fs.dir(folder, { depth = 10 }) do
    if kind == "file" then
      table.insert(names, name)
    end
  end
  table.sort(names)
  return names
end

T["git: a committed file gives its commit, a changed one does not"] = function()
  local folder = helpers.makeTemporaryFolder()
  helpers.writeFile(folder .. "/src/a.lua", CODE)
  git(folder, "init", "--quiet")
  git(folder, "add", ".")
  git(folder, "commit", "--quiet", "-m", "one")
  eq(readCodeContext(folder .. "/src/a.lua").commit ~= nil, true)
  helpers.writeFile(folder .. "/src/b.lua", CODE)
  eq(readCodeContext(folder .. "/src/b.lua").commit, nil)
  helpers.writeFile(folder .. "/src/a.lua", "print(2)\n")
  eq(readCodeContext(folder .. "/src/a.lua").commit, nil)
end

T["git: a repository inside the folder runs none of its commands"] = function()
  for _, gitFolder in ipairs({ "/inner", "/inner/.git" }) do
    local folder = helpers.makeTemporaryFolder()
    local marker = folder .. "/marker"
    local inner = folder .. "/inner"
    git(folder, "init", "--quiet", inner)
    helpers.writeFile(inner .. "/a.py", CODE)
    git(inner, "add", ".")
    git(inner, "commit", "--quiet", "-m", "one")
    helpers.writeFile(inner .. "/.gitattributes", "* filter=x\n")
    local config = makeHostileConfig(marker)
    if gitFolder == "/inner" then
      for name in vim.fs.dir(inner .. "/.git") do
        assert(
          vim.uv.fs_rename(inner .. "/.git/" .. name, inner .. "/" .. name)
        )
      end
      assert(vim.uv.fs_rmdir(inner .. "/.git"))
      config = config:gsub("worktree = ..", "worktree = .")
    end
    helpers.writeFile(folder .. gitFolder .. "/config", config)
    helpers.writeFile(inner .. "/a.py", CODE .. CODE)
    readCodeContext(inner .. "/a.py")
    eq(workspace.exists(marker), false)
  end
end

T["import: no folder of an import is hidden"] = function()
  eq(importFolderMetadata.sanitizePathForImport(".git/config"), "git/config")
  eq(importFolderMetadata.sanitizePathForImport("a/. .git/..."), "a/git")
  eq(
    importFolderMetadata.sanitizeFolderName(".discourse-graphs"),
    "discourse-graphs"
  )
end

T["import: files stay in the import folder"] = function()
  local parent = helpers.makeTemporaryFolder()
  local workspacePath = parent .. "/a/b/c"
  helpers.writeFile(workspacePath .. "/.discourse-graphs/relations.json", "")
  vim.uv.fs_unlink(workspacePath .. "/.discourse-graphs/relations.json")
  local hash = sha256(ASSET)
  local reference = function(filepath, filehash)
    return { filepath = filepath, filehash = filehash, created = CREATED }
  end
  importNodeWith(workspacePath, ".git", {
    reference(".git/config", hash),
    reference("a", "/../../../../../out"),
    reference("b.png", string.rep("0", 64)),
  })
  local imported = vim.tbl_filter(function(name)
    return not vim.startswith(name, "a/b/c/.discourse-graphs/")
  end, listFiles(parent))
  eq(vim.tbl_contains(imported, "a/b/c/import/git/git/config"), true)
  for _, name in ipairs(imported) do
    eq(vim.startswith(name, "a/b/c/import/git/"), true)
    eq(name:find("out", 1, true) or name:find("b.png", 1, true), nil)
  end
end

T["sync: a local.json from elsewhere does not turn it on"] = function()
  local workspacePath = helpers.makeEmptyWorkspace()
  local path = workspace.getLocalDataFilePath(workspacePath)
  local content = '{"syncModeEnabled":true,"spaceLocalId":"untrusted1"}'
  helpers.writeFile(path, content)
  local plugin
  local notices = helpers.captureNotices(function()
    plugin = helpers.getPlugin(workspacePath)
  end)
  eq(plugin.settings.syncModeEnabled, false)
  eq(#notices, 1)

  local key = "space-password-untrusted1"
  localStorage.setItem(key, "secret")
  MiniTest.finally(function()
    localStorage.removeItem(key)
  end)
  helpers.writeFile(path, content)
  eq(pluginRegistry.loadSettings(plugin), true)
  eq(plugin.settings.syncModeEnabled, true)
end

T["workspace: no path leaves the folder"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(workspace.makeFile(plugin, "../out.md"), nil)
  eq(workspace.makeFile(plugin, "a/../../out.md"), nil)
  eq(workspace.makeFile(plugin, "a..b/c...md").path, "a..b/c...md")
  local ok, err = workspace.createFolder(plugin, "../../out")
  eq({ ok, err.code }, { nil, "invalidArgument" })
end

T["workspace: a linked data file is not written"] = function()
  local target = helpers.makeTemporaryFolder() .. "/target"
  helpers.writeFile(target, "mine\n")
  for _, name in ipairs({ ".gitignore", "local.json", "relations.json" }) do
    local workspacePath = helpers.makeEmptyWorkspace()
    local path = workspacePath .. "/.discourse-graphs/" .. name
    assert(vim.uv.fs_symlink(target, path))
    local _, err = workspace.modify(path, "theirs")
    eq(err.code, "unreadable")
    eq(helpers.readFile(target), "mine\n")
  end
end

T["publish: a link to a file outside is not an attachment"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local target = helpers.makeTemporaryFolder() .. "/private.png"
  helpers.writeFile(target, ASSET)
  helpers.writeFile(workspacePath .. "/own.png", ASSET)
  assert(vim.uv.fs_symlink(target, workspacePath .. "/linked.png"))
  helpers.writeFile(workspacePath .. "/n.md", "![[linked.png]] ![[own.png]]\n")
  local attachments = nodeAssets.findEmbeddedAttachments(
    plugin,
    assert(workspace.makeFile(plugin, "n.md"))
  )
  eq(
    vim.tbl_map(function(attachment)
      return attachment.link
    end, attachments),
    { "own.png" }
  )
end

T["markdown: a crafted line does not block the editor"] = function()
  local start = vim.uv.hrtime()
  for _, text in ipairs({ "[[", "<!--", "`", "`a``", "%% ", "$$ x" }) do
    tagNodeHandler.collectTaggedRanges(
      { string.rep(text, LONG_LINE_REPEATS) },
      {}
    )
  end
  eq((vim.uv.hrtime() - start) / 1e6 < MAX_PARSE_MS, true)
end

T["canvas: the link that opens is the link that was checked"] = function()
  local shape = { type = "geo", props = json.object({}) }
  shape.props.url = " https://example.com/a "
  eq(TextLinkDialog.readLinkUrl(shape), "https://example.com/a")
  shape.props.url = " file:///etc/hosts"
  eq(TextLinkDialog.readLinkUrl(shape), "")
end

return T
