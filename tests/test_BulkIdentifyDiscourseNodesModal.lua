local helpers = dofile("tests/helpers.lua")
local BulkIdentifyDiscourseNodesModal =
  require("discourse-graphs.components.BulkIdentifyDiscourseNodesModal")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local CLAIM, EVIDENCE = 2, 3
local CLAIM_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"

local T = MiniTest.new_set({
  hooks = {
    post_case = helpers.cleanup,
  },
})

local makePlugin = function()
  local workspacePath = helpers.makeWorkspace()
  return helpers.getPlugin(workspacePath), workspacePath
end

local makeCandidate = function(plugin, path, nodeTypeIndex)
  return {
    file = workspace.getFileByPath(plugin, path),
    matchedNodeType = plugin.settings.nodeTypes[nodeTypeIndex],
    alternativePattern = "{content}",
    extractedContent = "",
    selected = true,
  }
end

local standInScan = function(scan)
  local scans = {}
  helpers.standIn("services.QueryEngine", {
    new = function()
      return {
        scanForBulkImportCandidates = function(_, patterns, validNodeTypes)
          table.insert(scans, vim.deepcopy(patterns))
          return scan(patterns, validNodeTypes)
        end,
      }
    end,
  })
  return scans
end

T["bulk identify: files in the folder root are shown under (Root)"] = function()
  eq(
    BulkIdentifyDiscourseNodesModal.getDirectoryPath({ path = "Note.md" }),
    "(Root)"
  )
  eq(
    BulkIdentifyDiscourseNodesModal.getDirectoryPath({ path = "A/B/Note.md" }),
    "/A/B"
  )
end

T["bulk identify: every node type starts as a disabled pattern"] = function()
  local plugin = makePlugin()
  local patterns = BulkIdentifyDiscourseNodesModal.getInitialPatterns(plugin)
  eq(#patterns, 5)
  eq(patterns[CLAIM], {
    nodeTypeId = CLAIM_ID,
    alternativePattern = "CLM - {content}",
    enabled = false,
  })
end

T["bulk identify: identifying only sets nodeTypeId"] = function()
  local plugin, workspacePath = makePlugin()
  local result
  local notices = helpers.captureNotices(function()
    result = BulkIdentifyDiscourseNodesModal.handleBulkIdentify({
      makeCandidate(plugin, "Notes/Plain note.md", CLAIM),
      makeCandidate(plugin, "Notes/No frontmatter.md", EVIDENCE),
    })
  end)
  eq(result, { successCount = 2, failureCount = 0 })
  eq(notices, { "Successfully identified 2 files as discourse nodes" })
  eq(
    helpers.readFile(workspacePath .. "/Notes/Plain note.md"),
    "---\ntitle: Plain note\ntags:\n  - misc\nnodeTypeId: "
      .. CLAIM_ID
      .. "\n---\nLinks to [[CLM - Swallows can carry coconuts]] and "
      .. "[[QUE - What is the airspeed of an unladen swallow|the question]].\n"
  )
  eq(
    helpers.readFile(workspacePath .. "/Notes/No frontmatter.md"),
    "---\nnodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri\n---\n"
      .. "Just a body.\n\n---\n\nWith a horizontal rule.\n"
  )
end

T["bulk identify: candidates that are not selected are left alone"] = function()
  local plugin, workspacePath = makePlugin()
  local before = helpers.readFile(workspacePath .. "/Notes/Plain note.md")
  local candidate = makeCandidate(plugin, "Notes/Plain note.md", CLAIM)
  candidate.selected = false
  local result
  helpers.captureNotices(function()
    result = BulkIdentifyDiscourseNodesModal.handleBulkIdentify({ candidate })
  end)
  eq(result, { successCount = 0, failureCount = 0 })
  eq(helpers.readFile(workspacePath .. "/Notes/Plain note.md"), before)
end

T["bulk identify: broken frontmatter stays below a new block"] = function()
  local plugin, workspacePath = makePlugin()
  local content = "---\nkey: [unclosed\n---\nBody\n"
  helpers.writeFile(workspacePath .. "/Notes/Broken.md", content)
  local result
  local notices = helpers.captureNotices(function()
    result = BulkIdentifyDiscourseNodesModal.handleBulkIdentify({
      makeCandidate(plugin, "Notes/Broken.md", CLAIM),
    })
  end)
  eq(result, { successCount = 1, failureCount = 0 })
  eq(notices, {
    "Problem processing Broken's frontmatter. Preserved original content.",
    "Successfully identified 1 files as discourse nodes",
  })
  eq(
    helpers.readFile(workspacePath .. "/Notes/Broken.md"),
    "---\nnodeTypeId: " .. CLAIM_ID .. "\n---\n\n" .. content
  )
end

T["bulk identify: an unwritable file is skipped and counted"] = function()
  local plugin = makePlugin()
  local gone = makeCandidate(plugin, "Notes/Plain note.md", CLAIM)
  gone.file = workspace.makeFile(plugin, "Notes/Gone.md")
  local result
  local notices = helpers.captureNotices(function()
    result = BulkIdentifyDiscourseNodesModal.handleBulkIdentify({
      gone,
      makeCandidate(plugin, "Notes/No frontmatter.md", CLAIM),
    })
  end)
  eq(result, { successCount = 1, failureCount = 1 })
  eq(notices, {
    "Failed to process Gone. Skipping...",
    "Identification completed with some issues:\n"
      .. "1 files processed successfully\n1 files skipped",
  })
end

T["bulk identify: only enabled patterns with text are scanned"] = function()
  local plugin = makePlugin()
  local scans = standInScan(function()
    return {}
  end)
  local patterns = BulkIdentifyDiscourseNodesModal.getInitialPatterns(plugin)
  patterns[CLAIM].enabled = true
  patterns[EVIDENCE].enabled = true
  patterns[EVIDENCE].alternativePattern = "   "
  eq(BulkIdentifyDiscourseNodesModal.handleScanWorkspace(plugin, patterns), {})
  eq(scans, {
    {
      {
        nodeTypeId = CLAIM_ID,
        alternativePattern = "CLM - {content}",
        enabled = true,
      },
    },
  })
end

T["bulk identify: a failing scan is reported"] = function()
  local plugin = makePlugin()
  standInScan(function()
    error("boom")
  end)
  local candidates
  local notices = helpers.captureNotices(function()
    candidates = BulkIdentifyDiscourseNodesModal.handleScanWorkspace(
      plugin,
      BulkIdentifyDiscourseNodesModal.getInitialPatterns(plugin)
    )
  end)
  eq(candidates, nil)
  eq(notices, { "Error scanning workspace for candidates" })
end

local press = function(text)
  helpers.gotoLine(text)
  helpers.press("<CR>")
end

local standInCandidates = function(plugin, paths)
  return standInScan(function()
    return vim.tbl_map(function(path)
      local candidate = makeCandidate(plugin, path, CLAIM)
      candidate.selected = false
      return candidate
    end, paths)
  end)
end

local HINT = "💡 Use {content} as placeholder for the main content in your "
  .. "alternative"

T["bulk identify: patterns, review and identify run in order"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(workspacePath .. "/C - Root claim.md", "Root\n")
  local scans = standInCandidates(plugin, {
    "Notes/Plain note.md",
    "C - Root claim.md",
    "Notes/No frontmatter.md",
  })
  local inputs = helpers.answerInputWith({ "C - {content}" })
  local notices = helpers.captureNotices(function()
    BulkIdentifyDiscourseNodesModal.open(plugin)
    eq(helpers.getLines(), {
      "Configure Identification Patterns",
      "Files with title matching these patterns will be identified as discourse",
      "nodes.",
      "",
      "[Enable All]",
      "[Disable All]",
      "",
      HINT,
      "patterns.",
      "",
      "[ ] Question",
      "[ ] Claim",
      "[ ] Evidence",
      "[ ] Source",
      "[ ] Issue",
      "",
      "[Cancel]",
      "[Scan Workspace]",
    })
    press("[ ] Claim")
    press("    CLM - {content}")
    press("[Scan Workspace]")
    eq(helpers.getLines(), {
      "Review candidates",
      "3 potential matches found. Review and select which files to identify as",
      "discourse nodes.",
      "",
      "[Select All]",
      "[Deselect All]",
      "",
      "[ ] 📂 /Notes",
      "    [ ] Plain note",
      "    [ ] No frontmatter",
      "[ ] 📂 (Root)",
      "    [ ] C - Root claim",
      "",
      "[Back]",
      "[Identify selected as discourse nodes (0)]",
    })
    press("Plain note")
    eq(helpers.hasLine("[-] 📂 /Notes"), true)
    press("C - Root claim")
    press("[Identify selected as discourse nodes (2)]")
  end)
  eq(inputs, {
    {
      prompt = 'e.g., for "CLM - {content}" you might use "C - {content}": ',
      default = "CLM - {content}",
    },
  })
  eq(scans[1], {
    {
      nodeTypeId = CLAIM_ID,
      alternativePattern = "C - {content}",
      enabled = true,
    },
  })
  eq(notices, { "Successfully identified 2 files as discourse nodes" })
  eq(
    helpers.readFile(workspacePath .. "/C - Root claim.md"),
    "---\nnodeTypeId: " .. CLAIM_ID .. "\n---\nRoot\n"
  )
  eq(
    helpers.readFile(workspacePath .. "/Notes/No frontmatter.md"):sub(1, 3),
    "Jus"
  )
  eq(helpers.hasLine("Identifying files"), false)
end

T["bulk identify: a folder toggles all of its candidates"] = function()
  local plugin = makePlugin()
  standInCandidates(plugin, {
    "Notes/Plain note.md",
    "Notes/No frontmatter.md",
  })
  BulkIdentifyDiscourseNodesModal.open(plugin)
  press("[Enable All]")
  press("[Scan Workspace]")
  press("📂 /Notes")
  eq(helpers.hasLine("nodes (2)"), true)
  press("📂 /Notes")
  eq(helpers.hasLine("nodes (0)"), true)
  press("[Select All]")
  eq(helpers.hasLine("[x] 📂 /Notes"), true)
  press("[Deselect All]")
  eq(helpers.hasLine("[ ] 📂 /Notes"), true)
end

T["bulk identify: no candidate still shows the review and back"] = function()
  local plugin = makePlugin()
  local scans = standInCandidates(plugin, {})
  BulkIdentifyDiscourseNodesModal.open(plugin)
  press("[Scan Workspace]")
  eq(#scans, 0)
  press("[ ] Claim")
  press("[Scan Workspace]")
  eq(helpers.hasLine("0 potential matches found."), true)
  press("[Identify selected as discourse nodes (0)]")
  press("[Back]")
  eq(helpers.hasLine("[x] Claim"), true)
  press("[Cancel]")
  eq(helpers.hasLine("Configure Identification Patterns"), false)
end

return T
