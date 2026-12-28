local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local assetLinks = require("discourse-graphs.import.updateMarkdownAssetLinks")
local authSession = require("discourse-graphs.lib.authSession")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local http = require("discourse-graphs.lib.http")
local importAssets = require("discourse-graphs.import.importAssetsForNode")
local importFolderMetadata =
  require("discourse-graphs.import.importFolderMetadata")
local importNodes = require("discourse-graphs.import.importNodes")
local ImportNodesModal = require("discourse-graphs.import.ImportNodesModal")
local importPreview = require("discourse-graphs.import.importPreview")
local json = require("discourse-graphs.lib.json")
local nodeTypeMapping = require("discourse-graphs.import.mapNodeTypeIdToLocal")
local remoteInfo = require("discourse-graphs.import.remoteInfo")
local sharedNodes = require("discourse-graphs.import.sharedNodes")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = support.cleanup } })

local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local CLAIM_TITLE = "CLM - Swallows can carry coconuts"
local CLAIM_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local IMPORTED_PATH = "import/Other Vault/CLM - Imported claim.md"
local CHANGED_BODY = "The swallow grips the coconut by the husk."
local MS_PER_SECOND = 1000
local ASSET_HASH =
  "8dc580175969db9757b7c06c3118570db35acd52f55f97c9220e4e1edbbfc693"
local CREATED_AT = 1577836800000
local MODIFIED_AT = 1609459200000
local MISSING_CONFIG =
  "Set supabaseUrl, supabasePublishableKey, nextApiRoot in the discourse-graphs config to use sync features"
local ASSET_PATH = "DiscourseGraph/attachments/shrubbery.png"
local ASSET_BYTES = "\137PNG\r\n\26\n\0\1\2\255"

local skipWithoutBackend = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
end

local syncAll = function(plugin)
  local sync = require("discourse-graphs.sync.syncDgNodesToSupabase")
  support.awaitOk(function(callback)
    sync.syncAllNodesAndRelations(plugin, {}, callback)
  end)
end

local signIn = function(plugin)
  local client = support.awaitOk(function(callback)
    supabaseContext.getLoggedInClient(plugin, callback)
  end)
  local context = support.awaitOk(function(callback)
    supabaseContext.getSupabaseContext(plugin, callback)
  end)
  return client, context
end

local createGroup = function(client)
  local groups = require("discourse-graphs.sync.groups")
  local name = string.format("dg-nvim-test-%d", vim.uv.hrtime())
  support.awaitOk(function(callback)
    http.invoke(client, "create-group", { name = name }, callback)
  end)
  local myGroups = support.awaitOk(function(callback)
    groups.getMyGroups(client, callback)
  end)
  for _, group in ipairs(myGroups) do
    if group.name == name then
      return group.id
    end
  end
  error("The created group is not among my groups")
end

local makePublishedPair = function(prepareSource)
  support.setup()
  local source = helpers.getPlugin(helpers.makeWorkspace())
  if prepareSource then
    prepareSource(source)
  end
  syncAll(source)
  local sourceClient, sourceContext = signIn(source)
  local groupId = createGroup(sourceClient)

  local target = helpers.getPlugin(helpers.makeEmptyWorkspace())
  local targetClient, targetContext = signIn(target)
  support.awaitOk(function(callback)
    http.insert(sourceClient, "group_membership", {
      group_id = groupId,
      member_id = targetClient.session.userId,
      admin = false,
    }, callback)
  end)

  local file = assert(workspace.getFileByPath(source, CLAIM_PATH))
  local publishNode = require("discourse-graphs.sync.publishNode")
  support.awaitOk(function(callback)
    publishNode.publishNodeToGroup({
      plugin = source,
      file = file,
      frontmatter = assert(frontmatterUtils.getFrontmatter(file)),
      myGroup = groupId,
    }, callback)
  end)
  return {
    source = source,
    sourceClient = sourceClient,
    sourceContext = sourceContext,
    sourceFile = file,
    target = target,
    targetClient = targetClient,
    targetContext = targetContext,
    groupId = groupId,
  }
end

local findImportable = function(groupsWithNodes, nodeInstanceId)
  for _, group in ipairs(groupsWithNodes) do
    for _, node in ipairs(group.nodes) do
      if node.nodeInstanceId == nodeInstanceId then
        return node, group
      end
    end
  end
  return nil
end

local loadImportable = function(plugin)
  return support.awaitOk(function(callback)
    ImportNodesModal.loadImportableNodes(plugin, callback)
  end)
end

local findImportedFile = function(plugin, nodeInstanceId)
  for _, file in ipairs(workspace.getMarkdownFiles(plugin)) do
    local frontmatter = frontmatterUtils.getFrontmatter(file) or {}
    local isImported = frontmatter.nodeInstanceId == nodeInstanceId
      and type(frontmatter.importedFromRid) == "string"
    if isImported then
      return file, frontmatter
    end
  end
  return nil
end

local makeClient = function(url)
  return authSession.createClient({
    supabaseUrl = url,
    supabasePublishableKey = "local-test-key",
  })
end

local writeAsset = function(plugin)
  local path = vim.fs.joinpath(plugin.workspacePath, ASSET_PATH)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  assert(workspace.modify(path, ASSET_BYTES))
  local notePath = vim.fs.joinpath(plugin.workspacePath, CLAIM_PATH)
  local links = "\n![[shrubbery.png]]\n![lost](missing/lost.png)\n"
  assert(workspace.modify(notePath, assert(workspace.read(notePath)) .. links))
  assert(vim.uv.fs_utime(path, CREATED_AT / 1000, CREATED_AT / 1000))
end

local readBody = function(file)
  return frontmatterUtils.parseFrontmatter(assert(workspace.read(file))).body
end

T["import: file names lose the characters a workspace refuses"] = function()
  eq(
    importFolderMetadata.sanitizeFileName('CLM - a/b: "c"  d?*'),
    "CLM - ab c d"
  )
  eq(importFolderMetadata.sanitizeFileName("  <plain|name>  "), "plainname")
  eq(importFolderMetadata.sanitizePathForImport("a/../b/./c:d/e"), "b/cd/e")
end

T["import: the foundation frontmatter parser is exported"] = function()
  eq(frontmatterUtils.parseFrontmatter, frontmatterUtils.parseFrontmatter)
  local parsed =
    frontmatterUtils.parseFrontmatter("---\nnodeTypeId: n1\n---\nBody")
  eq(parsed.frontmatter.nodeTypeId, "n1")
end

T["import: a colliding asset path gains a hash suffix"] = function()
  eq(
    importAssets.disambiguateAssetPath("import/V/a/figure.png", "0123456789ab"),
    "import/V/a/figure-01234567.png"
  )
  eq(
    importAssets.disambiguateAssetPath("import/V/notes", "0123456789ab", 4),
    "import/V/notes-0123"
  )
end

T["import: links to imported assets point at their new path"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local targetFile = assert(workspace.getFileByPath(plugin, IMPORTED_PATH))
  local updated = assetLinks.updateMarkdownAssetLinks({
    plugin = plugin,
    content = table.concat({
      "![[attachments/figure.png]]",
      "![alt](attachments/figure.png)",
      "[site](https://example.org/a%20b)",
      "[doc](attachments/my%20file.pdf)",
    }, "\n"),
    oldPathToNewPath = {
      ["attachments/figure.png"] = "import/Other Vault/attachments/figure.png",
      ["attachments/my file.pdf"] = "import/Other Vault/files/my file.pdf",
    },
    targetFile = targetFile,
  })
  eq(vim.split(updated, "\n"), {
    "![[attachments/figure.png|attachments/figure.png]]",
    "![alt](attachments/figure.png)",
    "[site](https://example.org/a%20b)",
    "[doc](files/my%20file.pdf)",
  })
end

T["import: content without links is left as it is"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local content = "Plain body with [brackets] and (parens)."
  eq(
    assetLinks.updateMarkdownAssetLinks({
      plugin = plugin,
      content = content,
      oldPathToNewPath = {},
      targetFile = assert(workspace.getFileByPath(plugin, IMPORTED_PATH)),
    }),
    content
  )
end

T["import: local node instance ids include imported files"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local nodeInstanceIds = importNodes.getLocalNodeInstanceIds(plugin)
  eq(nodeInstanceIds[CLAIM_ID], true)
  eq(nodeInstanceIds["019d7380-1f2a-7b3c-9d4e-0a1b2c3d4e5f"], true)
end

T["import: a long untitled template name is cut to 200 bytes"] = function()
  eq(nodeTypeMapping.getUntitledTemplateFileName({
    nodeTypeName = "Claim",
    sourceSpaceName = "Other: Workspace",
  }) ~= nil, true)
  local long = nodeTypeMapping.getUntitledTemplateFileName({
    nodeTypeName = string.rep("é", 300),
    sourceSpaceName = "Other Vault",
  })
  eq(#long <= 200, true)
  eq(vim.fn.strchars(long) > 0, true)
  eq(
    nodeTypeMapping.getUntitledTemplateFileName({
      nodeTypeName = "Claim",
      sourceSpaceName = string.rep("s", 300),
    }),
    nil
  )
end

T["import: refresh refuses a file without import frontmatter"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = assert(workspace.getFileByPath(plugin, CLAIM_PATH))
  local result = support.awaitOk(function(callback)
    importNodes.refreshImportedFile(
      { plugin = plugin, file = file, client = {} },
      callback
    )
  end)
  eq(result, {
    success = false,
    error = "Missing frontmatter: importedFromRid or nodeInstanceId",
  })
end

T["import: refresh refuses frontmatter ids that are not strings"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = assert(workspace.getFileByPath(plugin, IMPORTED_PATH))
  frontmatterUtils.processFrontMatter(file, function(frontmatter)
    frontmatter.nodeInstanceId = 42
  end)
  local result = support.awaitOk(function(callback)
    importNodes.refreshImportedFile(
      { plugin = plugin, file = file, client = {} },
      callback
    )
  end)
  eq(result, {
    success = false,
    error = "Non-string frontmatter: importedFromRid or nodeInstanceId",
  })
end

T["import: refresh takes a falsy frontmatter id as missing"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = assert(workspace.getFileByPath(plugin, IMPORTED_PATH))
  for _, falsy in ipairs({ false, 0, "" }) do
    frontmatterUtils.processFrontMatter(file, function(frontmatter)
      frontmatter.nodeInstanceId = falsy
    end)
    local result = support.awaitOk(function(callback)
      importNodes.refreshImportedFile(
        { plugin = plugin, file = file, client = {} },
        callback
      )
    end)
    eq(result.error, "Missing frontmatter: importedFromRid or nodeInstanceId")
  end
end

T["import: a link that decodes to invalid UTF-8 stays encoded"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local updated = assetLinks.updateMarkdownAssetLinks({
    plugin = plugin,
    content = "[doc](files/%FF.pdf)",
    oldPathToNewPath = {},
    targetFile = assert(workspace.getFileByPath(plugin, IMPORTED_PATH)),
  })
  eq(updated, "[doc](files/%25FF.pdf)")
end

T["import: node information keeps the order of the database rows"] = function()
  local ids = { "zeta", "mid", "alpha", "omega", "beta" }
  local rows = {}
  for index, id in ipairs(ids) do
    table.insert(rows, { id = index, source_local_id = id })
  end
  local server =
    support.startServer(support.toResponse("200 OK", vim.json.encode(rows)))
  local info = support.awaitOk(function(callback)
    remoteInfo.fetchNodeImportInfoForInstances({
      client = makeClient(server.url),
      spaceId = 9,
      nodeInstanceIds = { "alpha", "beta", "mid", "omega", "zeta" },
    }, callback)
  end)
  eq(json.keys(info), ids)
end

T["import: shared nodes and their spaces keep upstream's order"] = function()
  local makeRow = function(id, title, spaceId, targetSpaceId)
    return {
      id = spaceId,
      name = "Space",
      platform = "Roam",
      url = "https://roamresearch.com/#/app/space" .. spaceId,
      account_local_id = "author",
      author_id = spaceId,
      core_title = title,
      is_schema = false,
      schema_id = spaceId,
      source_local_id = id,
      space_id = spaceId,
      reference_content = vim.empty_dict(),
      concepts_of_relation = {
        { id = 1, space_id = targetSpaceId, source_local_id = "target" },
      },
      text = title,
      variant = "direct",
      created = "2026-01-01T00:00:00",
      last_modified = "2026-01-02T00:00:00",
    }
  end
  local rows = {
    makeRow("first", "banana", 9, 4),
    makeRow("second", "Cherry", 7, 3),
    makeRow("third", "Apple", 9, 1),
  }
  local server =
    support.startServer(support.toResponse("200 OK", vim.json.encode(rows)))
  local listing
  local requests = support.captureRequests(function()
    listing = support.awaitOk(function(callback)
      sharedNodes.listGroupSharedNodes(
        { client = makeClient(server.url), currentSpaceId = 5 },
        callback
      )
    end)
  end)
  local spacesUrl = vim.tbl_filter(function(request)
    return request.url:find("my_spaces", 1, true) ~= nil
  end, requests)[1].url
  eq(vim.uri_decode(spacesUrl):match("id=in%.%(([^)]*)%)"), "9,7,4,3,1,5")
  eq(
    vim.tbl_map(function(node)
      return node.content.direct.value
    end, listing.nodes),
    { "Apple", "banana", "Cherry" }
  )
end

T["import: refresh fails when the backend is not configured"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local err = support.await(function(callback)
    importNodes.refreshAllImportedFiles(plugin, callback)
  end)
  eq(errors.message(err), MISSING_CONFIG)
  local body = readBody(assert(workspace.getFileByPath(plugin, IMPORTED_PATH)))
  eq(vim.trim(body), "Imported body.")
end

T["import: the modal stops with a notice when unconfigured"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local notices = helpers.captureNotices(function()
    ImportNodesModal.open(plugin)
  end)
  eq(notices, { "Failed to load nodes: " .. MISSING_CONFIG })
end

T["import: a space that is not visible refreshes nothing"] = function()
  skipWithoutBackend()
  support.setup()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = assert(workspace.getFileByPath(plugin, IMPORTED_PATH))
  local result = support.awaitOk(function(callback)
    importNodes.refreshImportedFile({ plugin = plugin, file = file }, callback)
  end)
  eq(result, { success = false, error = "Could not get the space Id" })
  local summary = support.awaitOk(function(callback)
    importNodes.refreshAllImportedFiles(plugin, callback)
  end)
  eq(summary, {
    success = 0,
    failed = 1,
    errors = { { file = IMPORTED_PATH, error = "Could not get the space Id" } },
  })
  eq(vim.trim(readBody(file)), "Imported body.")
end

T["import: a member of no group is told so"] = function()
  skipWithoutBackend()
  support.setup()
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  local notices = helpers.captureNotices(function()
    eq(loadImportable(plugin), nil)
  end)
  eq(notices, { "You are not a member of any groups" })
end

T["import: a published node is listed, imported and refreshed"] = function()
  skipWithoutBackend()
  local pair = makePublishedPair()
  local target = pair.target

  local groupsWithNodes = loadImportable(target)
  local node, group = findImportable(groupsWithNodes, CLAIM_ID)
  eq(node ~= nil, true)
  eq(node.title, CLAIM_TITLE)
  eq(node.spaceId, pair.sourceContext.spaceId)
  eq(node.spaceName, vim.fs.basename(pair.source.workspacePath))
  eq(group.groupId, tostring(pair.sourceContext.spaceId))
  eq(group.spacePlatform, "Obsidian")
  eq(#group.nodes, 1)
  local spaceUri = assert(supabaseContext.getLocalSpaceUri(pair.source))
  eq(target.settings.spaceNames[spaceUri], node.spaceName)

  local preview = support.awaitOk(function(callback)
    importPreview.computeImportPreview(
      { plugin = target, selectedNodes = { node } },
      callback
    )
  end)
  eq(preview.selectedNodeCount, 1)
  eq(preview.relationInstanceCount, 0)
  local nodeKey = string.format("%s:%s", node.spaceId, CLAIM_ID)
  eq(preview.nodeKeys[nodeKey], true)

  local progress = {}
  local imported = support.awaitOk(function(callback)
    importNodes.importSelectedNodes({
      plugin = target,
      selectedNodes = { node },
      onProgress = function(current, total)
        table.insert(progress, { current, total })
      end,
      precomputedData = preview,
    }, callback)
  end)
  eq(imported, { success = 1, failed = 0 })
  eq(progress, { { 1, 1 } })

  local file, frontmatter = findImportedFile(target, CLAIM_ID)
  eq(file ~= nil, true)
  eq(
    file.path,
    string.format("import/%s/DiscourseGraph/%s.md", node.spaceName, CLAIM_TITLE)
  )
  eq(frontmatter.nodeInstanceId, CLAIM_ID)
  eq(frontmatter.importedFromRid, preview.keyToRid[nodeKey])
  eq(frontmatter.lastModified, node.modifiedAt)
  eq(type(frontmatter.authorId), "number")
  local sourceBody = readBody(pair.sourceFile)
  eq(readBody(file), sourceBody)
  eq(
    workspace.readJson(
      string.format(
        "%s/import/%s/.dg.metadata",
        target.workspacePath,
        node.spaceName
      )
    ),
    { spaceUri = spaceUri, spaceName = node.spaceName }
  )
  eq(findImportable(loadImportable(target), CLAIM_ID), nil)

  local localEdit = "A local edit that the refresh replaces."
  assert(workspace.modify(file, assert(workspace.read(file)) .. localEdit))
  eq(readBody(file):find(localEdit, 1, true) ~= nil, true)

  vim.uv.sleep(MS_PER_SECOND)
  local sourceContent = assert(workspace.read(pair.sourceFile))
  assert(
    workspace.modify(pair.sourceFile, sourceContent .. "\n" .. CHANGED_BODY)
  )
  syncAll(pair.source)

  local refreshed = support.awaitOk(function(callback)
    importNodes.refreshImportedFile({ plugin = target, file = file }, callback)
  end)
  eq(refreshed, { success = true })
  local refreshedFile = assert(findImportedFile(target, CLAIM_ID))
  eq(refreshedFile.path, file.path)
  local refreshedBody = readBody(refreshedFile)
  eq(refreshedBody:find(CHANGED_BODY, 1, true) ~= nil, true)
  eq(refreshedBody:find(localEdit, 1, true), nil)
  eq(refreshedBody, readBody(pair.sourceFile))

  local summary = support.awaitOk(function(callback)
    importNodes.refreshAllImportedFiles(target, callback)
  end)
  eq(summary, { success = 1, failed = 0, errors = {} })
end

T["import: an embedded asset is uploaded and downloaded"] = function()
  skipWithoutBackend()
  local pair = makePublishedPair(writeAsset)
  local target = pair.target
  local spaceId = pair.sourceContext.spaceId
  local references = support.awaitOk(function(callback)
    http.select(pair.sourceClient, "FileReference", {
      select = "filepath, filehash, source_path",
      space_id = "eq." .. spaceId,
    }, callback)
  end)
  local filehash = ASSET_HASH
  eq(references, {
    {
      filepath = "shrubbery.png",
      filehash = filehash,
      source_path = ASSET_PATH,
    },
  })
  support.awaitOk(function(callback)
    http.insert(pair.sourceClient, "FileReference", {
      space_id = spaceId,
      source_local_id = CLAIM_ID,
      filepath = "missing/lost.png",
      filehash = string.rep("0", 64),
      source_path = "missing/lost.png",
      created = "2020-01-01T00:00:00Z",
      last_modified = "2020-01-01T00:00:00Z",
    }, callback)
  end)

  local node = findImportable(loadImportable(target), CLAIM_ID)
  local importOnce = function()
    return support.awaitOk(function(callback)
      importNodes.importSelectedNodes(
        { plugin = target, selectedNodes = { node } },
        callback
      )
    end)
  end
  eq(importOnce(), { success = 1, failed = 0 })

  local importFolder = "import/" .. node.spaceName
  local assetPath = importFolder .. "/attachments/shrubbery.png"
  local absoluteAssetPath = vim.fs.joinpath(target.workspacePath, assetPath)
  eq(workspace.read(absoluteAssetPath), ASSET_BYTES)
  local assetStats = assert(workspace.stat(absoluteAssetPath))
  eq(assetStats.mtime, CREATED_AT)

  local file, frontmatter = findImportedFile(target, CLAIM_ID)
  eq(frontmatter.importedAssets, { [filehash] = assetPath })
  local body = readBody(file)
  eq(body:find("![[../attachments/shrubbery.png", 1, true) ~= nil, true)
  eq(body:find("![lost](missing/lost.png)", 1, true) ~= nil, true)
  local lostFolder =
    vim.fs.joinpath(target.workspacePath, importFolder, "missing")
  eq(vim.fn.isdirectory(lostFolder), 1)
  eq(vim.fn.readdir(lostFolder), {})

  eq(importOnce(), { success = 1, failed = 0 })
  eq(workspace.stat(absoluteAssetPath), assetStats)
  eq(readBody(file), body)

  local ownPath = target.workspacePath .. "/README.md"
  helpers.writeFile(ownPath, "Ours\n")
  frontmatterUtils.processFrontMatter(file, function(fm)
    fm.importedAssets = { [filehash] = "README.md" }
  end)
  eq(importOnce(), { success = 1, failed = 0 })
  eq(helpers.readFile(ownPath), "Ours\n")
end

T["import: an imported note carries the dates of its source"] = function()
  skipWithoutBackend()
  if vim.uv.os_uname().sysname ~= "Darwin" then
    MiniTest.skip("Only macOS lets a file take an earlier creation date")
  end
  local pair = makePublishedPair(function(plugin)
    local path = vim.fs.joinpath(plugin.workspacePath, CLAIM_PATH)
    local content = assert(workspace.read(path))
    assert(
      workspace.modify(path, (content:gsub("relation_[^\n]*\n[^\n]*\n", "")))
    )
    assert(vim.uv.fs_utime(path, CREATED_AT / 1000, CREATED_AT / 1000))
    assert(vim.uv.fs_utime(path, MODIFIED_AT / 1000, MODIFIED_AT / 1000))
  end)
  local node = findImportable(loadImportable(pair.target), CLAIM_ID)
  eq({ node.createdAt, node.modifiedAt }, { CREATED_AT, MODIFIED_AT })
  support.awaitOk(function(callback)
    importNodes.importSelectedNodes(
      { plugin = pair.target, selectedNodes = { node } },
      callback
    )
  end)
  local stats =
    assert(workspace.stat(assert(findImportedFile(pair.target, CLAIM_ID))))
  eq({ stats.ctime, stats.mtime }, { CREATED_AT, MODIFIED_AT })
end

local answerSelect = function(answer)
  local original = {
    select = http.select,
    client = supabaseContext.getLoggedInClient,
    context = supabaseContext.getSupabaseContext,
  }
  MiniTest.finally(function()
    http.select = original.select
    supabaseContext.getLoggedInClient = original.client
    supabaseContext.getSupabaseContext = original.context
  end)
  http.select = function(_, tableName, query, callback)
    callback(nil, answer(tableName, query))
  end
  supabaseContext.getLoggedInClient = function(_, callback)
    callback(nil, {})
  end
  supabaseContext.getSupabaseContext = function(_, callback)
    callback(nil, { spaceId = 7 })
  end
end

T["import: a remote note that does not parse replaces nothing"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local nodeType = plugin.settings.nodeTypes[1]
  local yaml
  answerSelect(function(tableName, query)
    if tableName == "my_spaces" then
      local space = { id = 9, name = "Remote", platform = "Obsidian" }
      space.url = "obsidian:remote"
      return { space }
    end
    if tableName == "my_contents" then
      local date = "2024-01-01T00:00:00"
      local content = { author_id = 1, created = date, last_modified = date }
      local full = string.format("---\n%s\n---\nRemote body\n", yaml)
      return {
        vim.tbl_extend(
          "error",
          content,
          { text = "Remote", variant = "direct" }
        ),
        vim.tbl_extend("error", content, { text = full, variant = "full" }),
      }
    end
    if tableName ~= "my_concepts" or query.is_relation == "eq.true" then
      return {}
    end
    if query.is_schema == "eq.true" then
      return { { id = 5, source_local_id = nodeType.id, name = nodeType.name } }
    end
    return { { id = 4, source_local_id = "node-1", schema_id = 5 } }
  end)
  local import = function(text)
    yaml = text
    local result
    importNodes.importSelectedNodes({
      plugin = plugin,
      selectedNodes = {
        {
          nodeInstanceId = "node-1",
          spaceId = 9,
          title = "Remote",
          spaceName = "Remote",
          groupId = "",
        },
      },
    }, function(_, value)
      result = value
    end)
    return result
  end

  eq(import("title: [unclosed").failed, 1)
  eq(findImportedFile(plugin, "node-1"), nil)
  eq(import("title: fine").success, 1)
  local before = workspace.read(assert(findImportedFile(plugin, "node-1")))
  eq(import("title: [unclosed").failed, 1)
  eq(workspace.read(assert(findImportedFile(plugin, "node-1"))), before)
end

T["import: the preview matches a type as the import does"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local name = plugin.settings.nodeTypes[1].name:upper()
  answerSelect(function(tableName, query)
    if tableName ~= "my_concepts" then
      return {}
    end
    if query.is_schema == "eq.true" then
      return { { id = 5, source_local_id = "remote", name = name } }
    end
    if query.is_relation == "eq.false" then
      return { { id = 4, source_local_id = "node-1", schema_id = 5 } }
    end
    return {}
  end)
  local preview
  importPreview.computeImportPreview({
    plugin = plugin,
    selectedNodes = { { spaceId = 9, nodeInstanceId = "node-1" } },
  }, function(_, value)
    preview = value
  end)
  eq(preview.newNodeTypeSchemas, {})
end

return T
