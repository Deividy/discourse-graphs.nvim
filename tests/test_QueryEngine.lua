local helpers = dofile("tests/helpers.lua")
local QueryEngine = require("discourse-graphs.services.QueryEngine")
local console = require("discourse-graphs.utils.console")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local QUESTION_TYPE_ID = "node_fX2kQ9wLr7TzN0aVbY3cD"
local CLAIM_TYPE_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local EVIDENCE_TYPE_ID = "node_Zc5Lw_0yBnG7dTfAqE2Ri"
local LEGACY_RELATION_KEY = "relation_Ce9ZrK4tHg2VyNb7QhU1d"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local CLAIM_INSTANCE_ID = "019d7372-cace-7db2-ae9a-112f98f64454"
local EVIDENCE_PATH =
  "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local QUESTION_PATH =
  "DiscourseGraph/QUE - What is the airspeed of an unladen swallow.md"
local SOURCE_PATH = "Sources/@python1975Grail.md"
local IMPORTED_PATH = "import/Other Vault/CLM - Imported claim.md"
local IMPORTED_INSTANCE_ID = "019d7380-1f2a-7b3c-9d4e-0a1b2c3d4e5f"
local IMPORTED_RID = "orn:obsidian.note:a1b2c3d4e5f60718/"
  .. IMPORTED_INSTANCE_ID
local LARGE_WORKSPACE_FILE_COUNT = 2000
local LARGE_WORKSPACE_FOLDER_COUNT = 20
local SETTLED_AGE_SECONDS = 60
local COLD_SCAN_LIMIT_MS = 1500
local WARM_SCAN_LIMIT_MS = 250
local NS_PER_MS = 1000000

local listPaths = function(files)
  return vim.tbl_map(function(file)
    return file.path
  end, files)
end

local listTitles = function(nodes)
  return vim.tbl_map(function(node)
    return node.title
  end, nodes)
end

local makeEngine = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  return QueryEngine.new(plugin), plugin
end

local writeNote = function(plugin, path, content)
  helpers.writeFile(plugin.workspacePath .. "/" .. path, content)
end

local makeTaggedWorkspace = function(lines)
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  plugin.settings.nodeTypes = {
    { id = "claim", name = "Claim", tag = "clm-candidate" },
    { id = "question", name = "Question", tag = "QUE-candidate" },
    { id = "issue", name = "Issue", tag = "" },
  }
  writeNote(plugin, "Inbox.md", table.concat(lines, "\n"))
  return QueryEngine.new(plugin), plugin
end

local measureMs = function(run)
  local startedAt = vim.uv.hrtime()
  local result = run()
  return (vim.uv.hrtime() - startedAt) / NS_PER_MS, result
end

T["QueryEngine: there is no Datacore to be functional with"] = function()
  local engine = makeEngine()
  eq(engine:functional(), false)
end

T["QueryEngine: searchable nodes are files of a configured type"] = function()
  local engine, plugin = makeEngine()
  writeNote(plugin, "Notes/Stale.md", "---\nnodeTypeId: node_deleted\n---\n")
  writeNote(plugin, "Notes/Numeric.md", "---\nnodeTypeId: 42\n---\n")
  local nodes = engine:getSearchableNodes(plugin.settings.nodeTypes)
  eq(listTitles(nodes), {
    "CLM - Imported claim",
    "@python1975Grail",
    "QUE - What is the airspeed of an unladen swallow",
    "EVD - A five ounce bird cannot carry a one pound coconut",
    "CLM - Swallows can carry coconuts",
  })
  eq(nodes[5].nodeTypeId, CLAIM_TYPE_ID)
  eq(nodes[5].file.path, CLAIM_PATH)
  eq(nodes[5].tagLine, nil)
end

T["QueryEngine: candidate nodes are the tagged lines"] = function()
  local engine, plugin = makeEngine()
  local candidates = engine:getCandidateNodes(plugin.settings.nodeTypes)
  eq(
    vim.tbl_map(function(candidate)
      return {
        candidate.file.path,
        candidate.title,
        candidate.nodeTypeId,
        candidate.tagLine,
      }
    end, candidates),
    {
      {
        "Daily Notes/2026-12-24.md",
        "Swallows migrate south in winter",
        CLAIM_TYPE_ID,
        { line = 2, tag = "clm-candidate" },
      },
      {
        "Daily Notes/2026-12-24.md",
        "How heavy is a coconut?",
        QUESTION_TYPE_ID,
        { line = 3, tag = "que-candidate" },
      },
      {
        "Daily Notes/2026-12-24.md",
        "A swallow weighs five ounces",
        EVIDENCE_TYPE_ID,
        { line = 4, tag = "evd-candidate" },
      },
    }
  )
end

T["QueryEngine: candidate titles lose their markers"] = function()
  local engine, plugin = makeTaggedWorkspace({
    "A paragraph line",
    "- [x] A done task #clm-candidate",
    "## A heading #clm-candidate",
    "> 1. A quoted item #clm-candidate",
  })
  local candidates = engine:getCandidateNodes(plugin.settings.nodeTypes)
  eq(listTitles(candidates), { "A done task", "A heading", "A quoted item" })
end

T["QueryEngine: node tags match without regard to case"] = function()
  local engine, plugin = makeTaggedWorkspace({
    "Upper case tag #CLM-Candidate",
    "Lower case tag #que-candidate",
    "Some other tag #someday",
  })
  local candidates = engine:getCandidateNodes(plugin.settings.nodeTypes)
  eq(listTitles(candidates), { "Upper case tag", "Lower case tag" })
  eq(candidates[1].tagLine, { line = 0, tag = "clm-candidate" })
  eq(candidates[2].tagLine, { line = 1, tag = "QUE-candidate" })
end

T["QueryEngine: a line with two node tags is two candidates"] = function()
  local engine, plugin = makeTaggedWorkspace({
    "Both at once #clm-candidate #que-candidate #clm-candidate",
  })
  local candidates = engine:getCandidateNodes(plugin.settings.nodeTypes)
  eq(
    vim.tbl_map(function(candidate)
      return candidate.nodeTypeId
    end, candidates),
    { "claim", "question" }
  )
end

T["QueryEngine: a tagged line with no text is dropped"] = function()
  local engine, plugin = makeTaggedWorkspace({ "- [ ] #clm-candidate #todo" })
  eq(engine:getCandidateNodes(plugin.settings.nodeTypes), {})
  eq(engine:getCandidateNodes({ { id = "issue", name = "Issue" } }), {})
end

T["QueryEngine: title search needs two characters"] = function()
  local engine = makeEngine()
  eq(engine:searchDiscourseNodesByTitle("s"), {})
  eq(engine:searchDiscourseNodesByTitle(""), {})
end

T["QueryEngine: one emoji is long enough for a title search"] = function()
  local engine, plugin = makeEngine()
  local path = "Notes/CLM - A 🥥.md"
  writeNote(plugin, path, "---\nnodeTypeId: node_any\n---\n")
  eq(listPaths(engine:searchDiscourseNodesByTitle("🥥")), { path })
end

T["QueryEngine: title search returns the workspace order reversed"] = function()
  local engine = makeEngine()
  eq(
    listPaths(engine:searchDiscourseNodesByTitle("swallow")),
    { CLAIM_PATH, QUESTION_PATH }
  )
  eq(
    listPaths(engine:searchDiscourseNodesByTitle("swallow", CLAIM_TYPE_ID)),
    { CLAIM_PATH }
  )
  eq(listPaths(engine:searchDiscourseNodesByTitle("plain note")), {})
end

T["QueryEngine: a node is found by its instance id"] = function()
  local engine = makeEngine()
  eq(engine:getDiscourseNodeById(CLAIM_INSTANCE_ID).path, CLAIM_PATH)
  eq(engine:getDiscourseNodeById("019d7372-0000-7000-8000-000000000000"), nil)
end

T["QueryEngine: a malformed instance id is logged, not found"] = function()
  local engine = makeEngine()
  local logged = {}
  local writeError = console.error
  console.error = function(...)
    table.insert(logged, { ... })
  end
  local result = vim.F.pack_len(pcall(function()
    return engine:getDiscourseNodeById('id" or 1=1')
  end))
  console.error = writeError
  eq({ result[1], result[2], result[3] }, { true })
  eq(logged, { { "Malformed id:", 'id" or 1=1' } })
end

T["QueryEngine: compatible search skips the file and its links"] = function()
  local engine, plugin = makeEngine()
  local activeFile = workspace.getFileByPath(plugin, CLAIM_PATH)
  local search = function(selectedRelationType)
    return listPaths(engine:searchCompatibleNodeByTitle({
      query = "swallow",
      compatibleNodeTypeIds = { QUESTION_TYPE_ID, CLAIM_TYPE_ID },
      activeFile = activeFile,
      selectedRelationType = selectedRelationType,
    }))
  end
  eq(search("relation_unused"), { QUESTION_PATH })
  eq(search(LEGACY_RELATION_KEY), {})
  eq(search("source"), { QUESTION_PATH })
end

T["QueryEngine: compatible search keeps to the given types"] = function()
  local engine, plugin = makeEngine()
  local found = engine:searchCompatibleNodeByTitle({
    query = "coconut",
    compatibleNodeTypeIds = { EVIDENCE_TYPE_ID },
    activeFile = workspace.getFileByPath(plugin, QUESTION_PATH),
    selectedRelationType = "",
  })
  eq(listPaths(found), { EVIDENCE_PATH })
  eq(
    engine:searchCompatibleNodeByTitle({
      query = "c",
      compatibleNodeTypeIds = { EVIDENCE_TYPE_ID },
      activeFile = workspace.getFileByPath(plugin, QUESTION_PATH),
      selectedRelationType = "",
    }),
    {}
  )
end

T["QueryEngine: fuzzy search tolerates gaps after a good start"] = function()
  local engine = makeEngine()
  eq(engine:fuzzySearch("Swallows can carry coconuts", "CARRY"), true)
  eq(engine:fuzzySearch("Swallows can carry coconuts", "swlws"), true)
  eq(engine:fuzzySearch("Swallows can carry coconuts", "swallxy"), true)
  eq(engine:fuzzySearch("Swallows can carry coconuts", "swxyz"), false)
  eq(engine:fuzzySearch("Swallows can carry coconuts", "xyz"), false)
  eq(engine:fuzzySearch("Swallows", "Swallows can carry"), false)
  eq(engine:fuzzySearch("Swallows", ""), false)
  eq(engine:fuzzySearch("", "sw"), false)
  eq(engine:fuzzySearch("Señor Ñandú", "ÑANDÚ"), true)
end

T["QueryEngine: bulk scan matches untyped files by pattern"] = function()
  local engine, plugin = makeEngine()
  writeNote(plugin, "Notes/CLM - Untyped claim.md", "No frontmatter")
  writeNote(plugin, "Notes/QUE - Disabled pattern.md", "No frontmatter")
  writeNote(
    plugin,
    "Notes/CLM - Stale type.md",
    "---\nnodeTypeId: node_deleted\n---\n"
  )
  local patterns = {
    {
      nodeTypeId = QUESTION_TYPE_ID,
      alternativePattern = "QUE - {content}",
      enabled = false,
    },
    { nodeTypeId = CLAIM_TYPE_ID, alternativePattern = "  ", enabled = true },
    {
      nodeTypeId = CLAIM_TYPE_ID,
      alternativePattern = "CLM - {content}",
      enabled = true,
    },
  }
  local candidates =
    engine:scanForBulkImportCandidates(patterns, plugin.settings.nodeTypes)
  eq(
    vim.tbl_map(function(candidate)
      return {
        candidate.file.path,
        candidate.matchedNodeType.name,
        candidate.alternativePattern,
        candidate.extractedContent,
        candidate.selected,
      }
    end, candidates),
    {
      {
        "Notes/CLM - Untyped claim.md",
        "Claim",
        "CLM - {content}",
        "Untyped claim",
        false,
      },
      {
        "Notes/CLM - Stale type.md",
        "Claim",
        "CLM - {content}",
        "Stale type",
        false,
      },
    }
  )
  eq(engine:scanForBulkImportCandidates(patterns, {}), {})
end

T["QueryEngine: a pattern of a missing type lets the next one try"] = function()
  local engine, plugin = makeEngine()
  writeNote(plugin, "Notes/CLM - Untyped claim.md", "No frontmatter")
  local candidates = engine:scanForBulkImportCandidates({
    {
      nodeTypeId = "node_deleted",
      alternativePattern = "CLM - {content}",
      enabled = true,
    },
    {
      nodeTypeId = CLAIM_TYPE_ID,
      alternativePattern = "CLM - {content}",
      enabled = true,
    },
  }, plugin.settings.nodeTypes)
  eq(#candidates, 1)
  eq(candidates[1].matchedNodeType.name, "Claim")
end

T["QueryEngine: files are listed by the ids they carry"] = function()
  local engine = makeEngine()
  eq(listPaths(engine:getImportedNodePages()), { IMPORTED_PATH })
  eq(
    listPaths(engine:getFilesWithNodeInstanceId()),
    { IMPORTED_PATH, SOURCE_PATH, QUESTION_PATH, CLAIM_PATH }
  )
  eq(
    listPaths(engine:getFilesWithNodeTypeId()),
    { IMPORTED_PATH, SOURCE_PATH, QUESTION_PATH, EVIDENCE_PATH, CLAIM_PATH }
  )
  eq(
    listPaths(engine:getFilesWithNodeTypeId({ excludeImported = true })),
    { SOURCE_PATH, QUESTION_PATH, EVIDENCE_PATH, CLAIM_PATH }
  )
end

T["QueryEngine: an endpoint is an instance id or an imported rid"] = function()
  local engine = makeEngine()
  eq(engine:getFileByImportedFromRid(IMPORTED_RID).path, IMPORTED_PATH)
  eq(engine:getFileByImportedFromRid("orn:obsidian.note:none/none"), nil)
  eq(engine:getFileByEndpoint(CLAIM_INSTANCE_ID).path, CLAIM_PATH)
  eq(engine:getFileByEndpoint(IMPORTED_RID).path, IMPORTED_PATH)
  eq(engine:getFileByEndpoint("missing"), nil)
  eq(
    engine:findExistingImportedFile(IMPORTED_INSTANCE_ID, IMPORTED_RID).path,
    IMPORTED_PATH
  )
  eq(engine:findExistingImportedFile(CLAIM_INSTANCE_ID, IMPORTED_RID), nil)
end

T["QueryEngine: imported nodes are listed raw"] = function()
  local engine, plugin = makeEngine()
  local expected = {
    { importedFromRid = IMPORTED_RID, nodeInstanceId = IMPORTED_INSTANCE_ID },
  }
  eq(QueryEngine.getImportedNodesRaw({ plugin = plugin }), expected)
  eq(
    QueryEngine.getImportedNodesRaw({ queryEngine = engine, plugin = plugin }),
    expected
  )
end

local makeCandidate = function(title, nodeTypeId, line)
  return {
    file = { path = title .. ".md", basename = title },
    title = title,
    nodeTypeId = nodeTypeId,
    tagLine = line and { line = line, tag = "clm-candidate" } or nil,
  }
end

T["rank: an empty query lists titles in order, nodes first"] = function()
  local ranked = QueryEngine.rankDiscourseNodesByTitle({
    candidates = {
      makeCandidate("banana", "claim"),
      makeCandidate("Apple", "claim", 3),
      makeCandidate("cherry", "question"),
      makeCandidate("Apple", "claim"),
    },
    query = "  ",
  })
  eq(listTitles(ranked), { "Apple", "Apple", "banana", "cherry" })
  eq(ranked[1].tagLine, nil)
  eq(ranked[2].tagLine.line, 3)
  eq(ranked[1].match, { score = 0, matches = {} })
end

T["rank: candidates are filtered by node type like nodes"] = function()
  local ranked = QueryEngine.rankDiscourseNodesByTitle({
    candidates = {
      makeCandidate("Swallows fly", "claim"),
      makeCandidate("Do swallows fly", "question", 1),
      makeCandidate("Swallows are birds", "evidence"),
    },
    query = "swallows",
    nodeTypeIds = { "question", "evidence" },
  })
  eq(listTitles(ranked), { "Swallows are birds", "Do swallows fly" })
  eq(#QueryEngine.rankDiscourseNodesByTitle({
    candidates = { makeCandidate("Swallows fly", "claim") },
    query = "swallows",
    nodeTypeIds = {},
  }), 1)
end

T["rank: a better matching candidate beats a weaker node"] = function()
  local ranked = QueryEngine.rankDiscourseNodesByTitle({
    candidates = {
      makeCandidate("The cargo of a coconut", "claim"),
      makeCandidate("Coconut", "claim", 7),
      makeCandidate("Unrelated", "claim"),
    },
    query = "coconut",
  })
  eq(listTitles(ranked), { "Coconut", "The cargo of a coconut" })
  eq(ranked[1].match.matches, { { 0, 7 } })
  eq(ranked[2].match.matches, { { 15, 22 } })
end

T["rank: nodes come before candidates on equal scores"] = function()
  local ranked = QueryEngine.rankDiscourseNodesByTitle({
    candidates = {
      makeCandidate("Coconut", "claim", 2),
      makeCandidate("Coconut", "claim"),
    },
    query = "coco",
  })
  eq(ranked[1].tagLine, nil)
  eq(ranked[2].tagLine.line, 2)
  eq(ranked[1].match.score, ranked[2].match.score)
end

local LAST_LARGE_WORKSPACE_PATH = string.format(
  "Folder %d/CLM - Claim number 1999.md",
  1999 % LARGE_WORKSPACE_FOLDER_COUNT
)

local makeLargeWorkspace = function()
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  plugin.settings.nodeTypes = {
    { id = "claim", name = "Claim", tag = "clm-candidate" },
  }
  local body = string.rep("A line of prose about swallows.\n", 40)
  for index = 1, LARGE_WORKSPACE_FILE_COUNT do
    local path = string.format(
      "Folder %d/CLM - Claim number %d.md",
      index % LARGE_WORKSPACE_FOLDER_COUNT,
      index
    )
    local content = string.format(
      "---\nnodeTypeId: claim\nnodeInstanceId: id-%d\n---\n%s",
      index,
      body
    )
    writeNote(plugin, path, content)
  end
  return plugin
end

local settleTimestamps = function(plugin)
  local settledAt = os.time() - SETTLED_AGE_SECONDS
  for name, kind in vim.fs.dir(plugin.workspacePath, { depth = 2 }) do
    if kind == "file" or kind == "directory" then
      local path = vim.fs.joinpath(plugin.workspacePath, name)
      assert(vim.uv.fs_utime(path, settledAt, settledAt))
    end
  end
  assert(vim.uv.fs_utime(plugin.workspacePath, settledAt, settledAt))
end

T["QueryEngine: two thousand nodes are scanned within the bound"] = function()
  local plugin = makeLargeWorkspace()
  settleTimestamps(plugin)
  local engine = QueryEngine.new(plugin)

  local coldMs, nodes = measureMs(function()
    return engine:getSearchableNodes(plugin.settings.nodeTypes)
  end)
  eq(#nodes, LARGE_WORKSPACE_FILE_COUNT)
  eq(coldMs < COLD_SCAN_LIMIT_MS, true)

  local warmMs, found = measureMs(function()
    engine:getSearchableNodes(plugin.settings.nodeTypes)
    engine:getFileByEndpoint("id-1999")
    return engine:searchDiscourseNodesByTitle("r 1999")
  end)
  eq(vim.list_contains(listPaths(found), LAST_LARGE_WORKSPACE_PATH), true)
  eq(warmMs < WARM_SCAN_LIMIT_MS, true)

  local rankMs, ranked = measureMs(function()
    return QueryEngine.rankDiscourseNodesByTitle({
      candidates = nodes,
      query = "claim 1999",
    })
  end)
  eq(ranked[1].title, "CLM - Claim number 1999")
  eq(rankMs < WARM_SCAN_LIMIT_MS, true)
end

return T
