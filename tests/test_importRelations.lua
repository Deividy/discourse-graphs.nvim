local helpers = dofile("tests/helpers.lua")
local support = dofile("tests/fixtures/sync/support.lua")
local dbToCrossAppConverters =
  require("discourse-graphs.utils.dbToCrossAppConverters")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local http = require("discourse-graphs.utils.http")
local importFolderMetadata =
  require("discourse-graphs.utils.importFolderMetadata")
local ImportNodesModal = require("discourse-graphs.components.ImportNodesModal")
local importNodes = require("discourse-graphs.utils.importNodes")
local importPreview = require("discourse-graphs.utils.importPreview")
local importRelations = require("discourse-graphs.utils.importRelations")
local importSelection = require("discourse-graphs.utils.importSelection")
local importedNodeContent =
  require("discourse-graphs.utils.importedNodeContent")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local pluginModule = require("discourse-graphs.plugin")
local rid = require("discourse-graphs.utils.rid")
local sourceTriple = require("discourse-graphs.utils.sourceTriple")
local spaceAuthorDisplay = require("discourse-graphs.utils.spaceAuthorDisplay")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")
local templateImport = require("discourse-graphs.utils.templateImport")
local tripleMatching = require("discourse-graphs.utils.tripleMatching")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = support.cleanup } })

local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local QUESTION_PATH =
  "DiscourseGraph/QUE - What is the airspeed of an unladen swallow.md"
local CLAIM_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local QUESTION_ID = "019d7372-cabd-7711-9949-64e7118e47ba"
local CLAIM_INFORMS_QUESTION_ID = "rel3_Ik6CxQ0zNm8BeTh3WnA7j"
local OTHER_SPACE_URI = "obsidian:a1b2c3d4e5f60718"

local REQUIRED_MODULES = {
  "utils.syncDgNodesToSupabase",
  "utils.publishGroupSelection",
  "utils.groups",
  "utils.relationsStore",
  "services.QueryEngine",
}

local skipWithoutBackend = function()
  if not support.isBackendConfigured() then
    MiniTest.skip(support.SKIP_MESSAGE)
  end
  for _, name in ipairs(REQUIRED_MODULES) do
    if not lazyRequire.optional(name) then
      MiniTest.skip(name .. " is not written yet")
    end
  end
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
  local groups = require("discourse-graphs.utils.groups")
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

local makeRelation = function(id, source, destination)
  return {
    id = id,
    space_id = 7,
    schema_id = 70,
    reference_content = { source = source.id, destination = destination.id },
    concepts_of_relation = { source, destination },
  }
end

T["import: a node key joins the space id and the instance id"] = function()
  eq(
    importSelection.getImportableNodeKey({ spaceId = 5, nodeInstanceId = "n" }),
    "5:n"
  )
end

T["import: selected nodes keep the order of their groups"] = function()
  local first = { spaceId = 1, nodeInstanceId = "a" }
  local second = { spaceId = 1, nodeInstanceId = "b" }
  local third = { spaceId = 2, nodeInstanceId = "a" }
  eq(
    importSelection.getSelectedNodes({
      groupsWithNodes = {
        { nodes = { first, second } },
        { nodes = { third } },
      },
      selectedNodeKeys = { ["2:a"] = true, ["1:a"] = true },
    }),
    { first, third }
  )
end

T["import: Obsidian spaces name the author in the header"] = function()
  eq(spaceAuthorDisplay.authorNamePlacement("Obsidian"), "header")
  eq(spaceAuthorDisplay.authorNamePlacement("Roam"), "nodes")
end

T["import: node content needs both the title and the full text"] = function()
  local direct = {
    variant = "direct",
    text = "CLM - A",
    author_id = 3,
    metadata = { filePath = "Folder/CLM - A.md" },
  }
  local full = {
    variant = "full",
    text = "Body",
    created = "2026-04-09T18:13:16.133+00:00",
    last_modified = "2026-04-09T18:13:17+00:00",
    author_id = 4,
  }
  eq(importedNodeContent.resolveImportedNodeContent({ direct }), nil)
  eq(importedNodeContent.resolveImportedNodeContent({ full }), nil)
  eq(importedNodeContent.resolveImportedNodeContent({ full, direct }), {
    fileName = "CLM - A",
    content = "Body",
    createdAt = 1775758396133,
    modifiedAt = 1775758397000,
    filePath = "Folder/CLM - A.md",
    authorId = 4,
  })
end

T["import: a known space keeps its folder and takes the new name"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(
    importFolderMetadata.resolveFolderForSpaceUri({
      plugin = plugin,
      spaceUri = OTHER_SPACE_URI,
      spaceName = "Renamed Workspace",
    }),
    "import/Other Vault"
  )
  local metadataPath = plugin.workspacePath
    .. "/import/Other Vault/.dg.metadata"
  eq(workspace.readJson(metadataPath).spaceName, "Renamed Workspace")
  eq(workspace.readJson(metadataPath).spaceUri, OTHER_SPACE_URI)
end

T["import: a new space with a taken folder name gets a suffix"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local folderPath = importFolderMetadata.resolveFolderForSpaceUri({
    plugin = plugin,
    spaceUri = "obsidian:ffffffffffffffff",
    spaceName = "Other Vault",
  })
  eq(folderPath:match("^import/Other Vault%-%w+$") ~= nil, true)
  local metadataPath = string.format(
    "%s/%s/%s",
    plugin.workspacePath,
    folderPath,
    importFolderMetadata.DG_METADATA_FILE
  )
  eq(
    helpers.readFile(metadataPath),
    '{\n  "spaceUri": "obsidian:ffffffffffffffff",\n  "spaceName": "Other Vault"\n}'
  )
end

T["import: a folder without metadata is claimed by its space"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  vim.fn.mkdir(plugin.workspacePath .. "/import/Lab Notes", "p")
  eq(
    importFolderMetadata.resolveFolderForSpaceUri({
      plugin = plugin,
      spaceUri = "obsidian:1111111111111111",
      spaceName = "Lab: Notes",
    }),
    "import/Lab Notes"
  )
end

T["import: node types match strongly by id and weakly by name"] = function()
  eq(
    tripleMatching.matchNodeTypes({ localId = "n1" }, { localId = "n1" }),
    "strong"
  )
  eq(
    tripleMatching.matchNodeTypes(
      { importedFromRid = "orn:a" },
      { rid = "orn:a" }
    ),
    "strong"
  )
  eq(
    tripleMatching.matchNodeTypes({ name = " Claim" }, { name = "claim" }),
    "name"
  )
  eq(tripleMatching.matchNodeTypes({ name = "Claim" }, { name = "Q" }), nil)
end

T["import: the triple with the most strong ends is picked"] = function()
  local ends = {
    source = { localId = "s", name = "Claim" },
    destination = { localId = "d", name = "Question" },
  }
  local byName = {
    candidate = "byName",
    source = { name = "Claim" },
    destination = { name = "Question" },
  }
  local byId = {
    candidate = "byId",
    source = { localId = "s" },
    destination = { localId = "d" },
  }
  eq(tripleMatching.pickTripleCandidate({ byName, byId }, ends), "byId")
  eq(tripleMatching.pickTripleCandidate({ byName, byName }, ends), nil)
  eq(tripleMatching.pickTripleCandidate({}, ends), nil)
end

T["import: a triple name splits around its relation label"] = function()
  local name = "Claim -supports-> Question"
  eq(
    tripleMatching.parseTripleEndNames(name, "supports"),
    { source = "Claim", destination = "Question" }
  )
  eq(tripleMatching.parseTripleEndNames("Claim supports Q", "supports"), nil)
end

T["import: a relation whose schema is a triple takes its rid"] = function()
  local source = { id = 1, space_id = 7, source_local_id = "a", schema_id = 10 }
  local destination =
    { id = 2, space_id = 7, source_local_id = "b", schema_id = 11 }
  local rids = sourceTriple.selectSourceTripleRids({
    relations = { makeRelation(100, source, destination) },
    schemasById = {
      [70] = {
        id = 70,
        space_id = 7,
        source_local_id = "triple-1",
        name = "Claim -supports-> Question",
        reference_content = { source = 10, destination = 11 },
      },
    },
    candidateTriples = {},
    spaceUriById = { [7] = "obsidian:abc" },
  })
  eq(rids, { [100] = "orn:obsidian.schema:abc/triple-1" })
end

T["import: a relation needs both ends among the known nodes"] = function()
  local source = { id = 1, space_id = 7, source_local_id = "a" }
  local destination = { id = 2, space_id = 8, source_local_id = "b" }
  local rel = makeRelation(100, source, destination)
  eq(importRelations.resolveRelationEnds(rel, { ["7:a"] = "rid-a" }), nil)
  eq(
    importRelations.resolveRelationEnds(
      rel,
      { ["7:a"] = "rid-a", ["8:b"] = "local-b" }
    ),
    {
      sourceData = source,
      destData = destination,
      sourceEndpointId = "rid-a",
      destEndpointId = "local-b",
    }
  )
end

T["import: a database node becomes a cross app node with a rid"] = function()
  local node = dbToCrossAppConverters.dbNodeToCrossApp({
    row = {
      concept = {
        is_schema = false,
        schema_id = 10,
        source_local_id = "n1",
        space_id = 7,
        last_modified = "2026-04-09T18:13:18+00:00",
        literal_content = {},
        reference_content = { sourceDocument = 2 },
        concepts_of_relation = {
          { id = 2, space_id = 7, source_local_id = "src" },
        },
      },
      direct = {
        author_id = 3,
        created = "2026-04-09T18:13:16+00:00",
        last_modified = "2026-04-09T18:13:17+00:00",
        text = "CLM - A",
      },
    },
    spaceMap = { [7] = "obsidian:abc" },
    accountMap = { [3] = "author-local" },
    schemaMap = { [10] = "orn:obsidian.schema:abc/type-1" },
    formatMap = { [10] = "CLM - {content}" },
    slotTargetMap = {},
  })
  eq(node, {
    rid = "orn:obsidian.note:abc/n1",
    localId = "n1",
    createdAt = 1775758396000,
    modifiedAt = 1775758398000,
    authorId = "author-local",
    nodeType = "type-1",
    coreTitle = "A",
    content = { direct = { value = "CLM - A" } },
    slots = { sourceDocument = "src" },
  })
end

T["import: a database node without an author is refused"] = function()
  local ok, err = pcall(dbToCrossAppConverters.dbNodeToCrossApp, {
    row = {
      concept = {
        is_schema = false,
        schema_id = 10,
        source_local_id = "n1",
        space_id = 7,
        literal_content = {},
        reference_content = {},
      },
      direct = { created = "2026-04-09T18:13:16+00:00", text = "A" },
    },
    spaceMap = { [7] = "obsidian:abc" },
    accountMap = {},
    schemaMap = {},
    formatMap = {},
    slotTargetMap = {},
  })
  eq(ok, false)
  eq(err.message, "Missing author")
end

T["import: a blank node type name has no template candidates"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(
    support.awaitOk(function(callback)
      templateImport.fetchTemplateImportCandidates(
        { plugin = plugin, nodeTypeName = "  " },
        callback
      )
    end),
    {}
  )
end

T["import: a relation between two imported nodes comes along"] = function()
  skipWithoutBackend()
  support.setup()
  local source = helpers.getPlugin(helpers.makeWorkspace())
  local sync = require("discourse-graphs.utils.syncDgNodesToSupabase")
  support.awaitOk(function(callback)
    sync.syncAllNodesAndRelations(source, {}, callback)
  end)
  local sourceClient, sourceContext = signIn(source)
  local groupId = createGroup(sourceClient)
  local target = helpers.getPlugin(helpers.makeEmptyWorkspace())
  local targetClient = signIn(target)
  support.awaitOk(function(callback)
    http.insert(sourceClient, "group_membership", {
      group_id = groupId,
      member_id = targetClient.session.userId,
      admin = false,
    }, callback)
  end)

  local publishGroupSelection =
    require("discourse-graphs.utils.publishGroupSelection")
  for _, path in ipairs({ CLAIM_PATH, QUESTION_PATH }) do
    support.awaitOk(function(callback)
      publishGroupSelection.publishNodeToAllGroups({
        plugin = source,
        file = assert(workspace.getFileByPath(source, path)),
      }, callback)
    end)
  end

  local groupsWithNodes = support.awaitOk(function(callback)
    ImportNodesModal.loadImportableNodes(target, callback)
  end)
  eq(#groupsWithNodes, 1)
  local selectedNodes = groupsWithNodes[1].nodes
  local nodeInstanceIds = vim.tbl_map(function(node)
    return node.nodeInstanceId
  end, selectedNodes)
  table.sort(nodeInstanceIds)
  eq(nodeInstanceIds, { QUESTION_ID, CLAIM_ID })

  local preview = support.awaitOk(function(callback)
    importPreview.computeImportPreview(
      { plugin = target, selectedNodes = selectedNodes },
      callback
    )
  end)
  eq(preview.selectedNodeCount, 2)
  eq(preview.relationInstanceCount, 1)
  eq(#preview.relationTriplets, 1)

  local relationTypeCount = #target.settings.relationTypes
  eq(
    support.awaitOk(function(callback)
      importNodes.importSelectedNodes({
        plugin = target,
        selectedNodes = selectedNodes,
        precomputedData = preview,
      }, callback)
    end),
    { success = 2, failed = 0 }
  )

  local relationsStore = require("discourse-graphs.utils.relationsStore")
  local relations =
    vim.tbl_values(relationsStore.loadRelations(target).relations)
  eq(#relations, 1)
  local spaceUri = assert(supabaseContext.getLocalSpaceUri(source))
  local relation = relations[1]
  eq(relation.source, rid.spaceUriAndLocalIdToRid(spaceUri, CLAIM_ID, "note"))
  eq(relation.importedFromRid:find("orn:obsidian.relation:", 1, true), 1)
  eq(relation.tentative, false)
  eq(#target.settings.relationTypes >= relationTypeCount, true)
  local triple = vim.tbl_filter(function(candidate)
    return candidate.relationshipTypeId == relation.type
  end, target.settings.discourseRelations)
  eq(#triple >= 1, true)
  eq(sourceContext.spaceId > 0, true)

  local file = assert(
    workspace.getFileByPath(
      target,
      string.format(
        "import/%s/%s",
        vim.fs.basename(source.workspacePath),
        CLAIM_PATH
      )
    )
  )
  eq(frontmatterUtils.getFrontmatter(file).nodeInstanceId, CLAIM_ID)

  local claimTypeId = frontmatterUtils.getFrontmatter(file).nodeTypeId
  local isClaimTriple = function(candidate)
    return candidate.relationshipTypeId == relation.type
      and candidate.sourceId == claimTypeId
  end
  local claimTriples =
    vim.tbl_filter(isClaimTriple, target.settings.discourseRelations)
  eq(#claimTriples, 1)
end

return T
