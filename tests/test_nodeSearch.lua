local helpers = dofile("tests/helpers.lua")
local QueryEngine = require("discourse-graphs.services.QueryEngine")
local discourseNodeAuthor =
  require("discourse-graphs.utils.discourseNodeAuthor")
local discourseNodeSort = require("discourse-graphs.utils.discourseNodeSort")
local discourseNodeTypeFilter =
  require("discourse-graphs.utils.discourseNodeTypeFilter")
local editorInsertTarget = require("discourse-graphs.utils.editorInsertTarget")
local editorUtils = require("discourse-graphs.utils.editor")
local fuzzySearch = require("discourse-graphs.utils.fuzzySearch")
local getDiscourseNodes = require("discourse-graphs.utils.getDiscourseNodes")
local localeDate = require("discourse-graphs.utils.localeDate")
local nodeSearchTrigger = require("discourse-graphs.utils.nodeSearchTrigger")
local nodeTypeBadge = require("discourse-graphs.utils.nodeTypeBadge")
local nodeTypeChipCompletion =
  require("discourse-graphs.utils.nodeTypeChipCompletion")
local nodeSummonResults = require("discourse-graphs.utils.nodeSummonResults")
local sourceDates = require("discourse-graphs.components.sourceDates")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local EVIDENCE_PATH =
  "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local IMPORTED_PATH = "import/Other Vault/CLM - Imported claim.md"
local NODE_TYPES = {
  { id = "question", name = "Question" },
  { id = "claim", name = "Claim" },
  { id = "evidence", name = "Evidence" },
  { id = "claim-map", name = "Claim map" },
}
local ALL_TYPE_IDS = { "question", "claim", "evidence", "claim-map" }
local UUID_V7 = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-7%x%x%x%-%x%x%x%x%-%x+$"

local listTitles = function(nodes)
  return vim.tbl_map(function(node)
    return node.title
  end, nodes)
end

local makeNode = function(title, nodeTypeId)
  return {
    file = { path = title .. ".md", basename = title },
    title = title,
    nodeTypeId = nodeTypeId,
  }
end

local makeResult = function(title, score, stat)
  return {
    file = { path = title .. ".md", stat = stat },
    title = title,
    match = { score = score },
  }
end

T["trigger: it starts the line or follows whitespace"] = function()
  local getTypedTriggerStart = function(lineBeforeCursor, trigger)
    return nodeSearchTrigger.getTypedTriggerStart({
      lineBeforeCursor = lineBeforeCursor,
      trigger = trigger,
    })
  end
  eq(getTypedTriggerStart("@", "@"), 0)
  eq(getTypedTriggerStart("see @", "@"), 4)
  eq(getTypedTriggerStart("see\t;;", ";;"), 4)
  eq(getTypedTriggerStart("see\194\160@", "@"), 5)
  eq(getTypedTriggerStart("me@", "@"), nil)
  eq(getTypedTriggerStart("see @x", "@"), nil)
  eq(getTypedTriggerStart("see @", ""), nil)
end

T["trigger: one the node tag hotkey would swallow is rejected"] = function()
  local validate = nodeSearchTrigger.validateNodeSearchTrigger
  eq(
    validate({ value = "\\", nodeTagHotkey = "\\" }),
    "The trigger can't contain the node tag hotkey (\\)."
  )
  eq(
    validate({ value = "@\\", nodeTagHotkey = "\\" }),
    "The trigger can't contain the node tag hotkey (\\)."
  )
end

T["trigger: more than 5 characters are rejected"] = function()
  eq(nodeSearchTrigger.MAX_NODE_SEARCH_TRIGGER_LENGTH, 5)
  eq(
    nodeSearchTrigger.validateNodeSearchTrigger({
      value = "@@@@@@",
      nodeTagHotkey = "\\",
    }),
    "The trigger can be at most 5 characters."
  )
end

T["trigger: its length counts UTF-16 units"] = function()
  local validate = nodeSearchTrigger.validateNodeSearchTrigger
  eq(validate({ value = "😀😀", nodeTagHotkey = "\\" }), nil)
  eq(
    validate({ value = "😀😀😀", nodeTagHotkey = "\\" }),
    "The trigger can be at most 5 characters."
  )
end

T["trigger: whitespace is rejected"] = function()
  local validate = nodeSearchTrigger.validateNodeSearchTrigger
  local message = "The trigger can't contain spaces."
  eq(validate({ value = " ", nodeTagHotkey = "\\" }), message)
  eq(validate({ value = "@ @", nodeTagHotkey = "\\" }), message)
  eq(validate({ value = "\t", nodeTagHotkey = "\\" }), message)
  eq(validate({ value = "\194\160", nodeTagHotkey = "\\" }), message)
end

T["trigger: the default, an empty one and no hotkey are accepted"] = function()
  local validate = nodeSearchTrigger.validateNodeSearchTrigger
  eq(validate({ value = "@", nodeTagHotkey = "\\" }), nil)
  eq(validate({ value = "", nodeTagHotkey = "\\" }), nil)
  eq(validate({ value = "\\", nodeTagHotkey = "" }), nil)
  eq(validate({ value = "ñ@ñ@ñ", nodeTagHotkey = "\\" }), nil)
end

local SCORE_TOLERANCE = 1e-9

local OBSIDIAN_MATCHES = {
  { "coco", "Swallows carry coconuts", -0.0273, { { 15, 19 } } },
  { "coco", "Cold comets collide often", -1.0425, { { 0, 2 }, { 5, 7 } } },
  { "nut", "Nuts are heavy", -0.0114, { { 0, 3 } } },
  { "nut", "Coconuts weigh", -0.1154, { { 4, 7 } } },
  { "nut", "A nut in a coconut", -0.0138, { { 2, 5 } } },
  { "foo bar", "foo bar", -0.0107, { { 0, 3 }, { 4, 7 } } },
  { "foo bar", "foo x bar", -1.0309, { { 0, 3 }, { 6, 9 } } },
  { "foo bar", "foo → bar", -0.0309, { { 0, 3 }, { 8, 11 } } },
  { "foo-bar", "foo - bar", -0.0309, { { 0, 3 }, { 4, 5 }, { 6, 9 } } },
  { "cafe", "Un Café noir", -0.0142, { { 3, 8 } } },
  { "café", "Un Café noir", -0.0142, { { 3, 8 } } },
  { "cafe\204\129", "Un Café noir", -0.0042, { { 3, 8 } } },
  { "cafe", "Un cafe\204\129 noir", -0.0142, { { 3, 9 } } },
  { "café", "Un Cafe noir", -0.0642, { { 3, 7 } } },
  { "strasse", "Die Straße", -0.0151, { { 4, 11 } } },
  { "本", "日本語", -0.0113, { { 3, 6 } } },
  { "na", "😀 naïve", -0.0138, { { 5, 7 } } },
  {
    "scc",
    "Swallows can carry",
    -2.1218,
    { { 0, 1 }, { 9, 10 }, { 13, 14 } },
  },
  { "US", "The USA", -0.0147, { { 4, 6 } } },
  { "🔬", "a 🔬", -0.0124, { { 2, 6 } } },
}

T["fuzzy: scores and ranges are the ones Obsidian gives"] = function()
  for _, expected in ipairs(OBSIDIAN_MATCHES) do
    local query, title, score, matches = unpack(expected)
    local found = fuzzySearch.prepareFuzzySearch(query)(title)
    eq({ title, found and found.matches }, { title, matches })
    eq({ title, math.abs(found.score - score) < SCORE_TOLERANCE }, {
      title,
      true,
    })
  end
end

T["fuzzy: a query that is no subsequence does not match"] = function()
  local score = fuzzySearch.prepareFuzzySearch("xyz")
  eq(score("Swallows can carry coconuts"), nil)
end

T["fuzzy: the words of the query keep their order"] = function()
  local score = fuzzySearch.prepareFuzzySearch("bar foo")
  eq(score("foo bar"), nil)
  eq(score("bar foo") ~= nil, true)
end

T["fuzzy: an empty query matches every title alike"] = function()
  eq(fuzzySearch.prepareFuzzySearch("")("Any"), { score = 0, matches = {} })
end

T["sort: the options and their direction labels are upstream's"] = function()
  eq(discourseNodeSort.SORT_OPTIONS, {
    { key = "relevance", label = "Relevance" },
    { key = "title", label = "Alphabetical" },
    { key = "dateCreated", label = "Date created" },
    { key = "dateModified", label = "Date modified" },
    { key = "author", label = "Author" },
  })
  eq(discourseNodeSort.DEFAULT_SORT_KEY, "relevance")
  eq(discourseNodeSort.DEFAULT_SORT_DIRECTION, "desc")
  eq(discourseNodeSort.getDefaultDirectionForKey("title"), "asc")
  eq(discourseNodeSort.getDefaultDirectionForKey("author"), "asc")
  eq(discourseNodeSort.getDefaultDirectionForKey("dateCreated"), "desc")
  eq(discourseNodeSort.getSortOptionLabel("dateModified"), "Date modified")
  eq(
    discourseNodeSort.getSortDirectionLabel({
      sortKey = "relevance",
      direction = "asc",
    }),
    "Worst match first"
  )
  eq(
    discourseNodeSort.getSortDirectionLabel({
      sortKey = "dateCreated",
      direction = "desc",
    }),
    "Newest first"
  )
end

T["sort: each key orders the whole list in both directions"] = function()
  local results = {
    makeResult("banana", 3, { ctime = 30, mtime = 100 }),
    makeResult("Apple", 9, { ctime = 10, mtime = 300 }),
    makeResult("cherry", 5, { ctime = 20, mtime = 200 }),
  }
  local sortBy = function(sortKey, direction)
    return listTitles(discourseNodeSort.sortSearchResults({
      results = results,
      sortKey = sortKey,
      direction = direction,
    }))
  end
  eq(sortBy("relevance", "desc"), { "Apple", "cherry", "banana" })
  eq(sortBy("relevance", "asc"), { "banana", "cherry", "Apple" })
  eq(sortBy("title", "asc"), { "Apple", "banana", "cherry" })
  eq(sortBy("title", "desc"), { "cherry", "banana", "Apple" })
  eq(sortBy("dateCreated", "desc"), { "banana", "cherry", "Apple" })
  eq(sortBy("dateModified", "asc"), { "banana", "cherry", "Apple" })
  eq(listTitles(results), { "banana", "Apple", "cherry" })
end

T["sort: titles collate as in Obsidian"] = function()
  local sorted = discourseNodeSort.sortSearchResults({
    results = {
      makeResult("zebra", 0),
      makeResult("1 x", 0),
      makeResult("élan", 0),
      makeResult("[[CLM]] - x", 0),
      makeResult("Eel", 0),
      makeResult("eel", 0),
    },
    sortKey = "title",
    direction = "asc",
  })
  eq(
    listTitles(sorted),
    { "[[CLM]] - x", "1 x", "eel", "Eel", "élan", "zebra" }
  )
end

T["sort: unattributed notes come last in both directions"] = function()
  local results = {
    makeResult("delta", 0),
    makeResult("alpha", 0),
    makeResult("charlie", 0),
    makeResult("bravo", 0),
  }
  local authorNameByPath = {
    ["delta.md"] = "Unknown",
    ["alpha.md"] = "You",
    ["charlie.md"] = "Ada",
    ["bravo.md"] = "Ada",
  }
  local sortBy = function(direction)
    return listTitles(discourseNodeSort.sortSearchResults({
      results = results,
      sortKey = "author",
      direction = direction,
      authorNameByPath = authorNameByPath,
    }))
  end
  eq(sortBy("asc"), { "bravo", "charlie", "alpha", "delta" })
  eq(sortBy("desc"), { "alpha", "charlie", "bravo", "delta" })
end

T["sort: dates are read from the disk for real files"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local older = workspace.getFileByPath(plugin, CLAIM_PATH)
  local newer = workspace.getFileByPath(plugin, EVIDENCE_PATH)
  assert(vim.uv.fs_utime(older.absolutePath, 1000, 1000))
  assert(vim.uv.fs_utime(newer.absolutePath, 2000, 2000))
  local sorted = discourseNodeSort.sortSearchResults({
    results = {
      { file = older, title = "older", match = { score = 0 } },
      { file = newer, title = "newer", match = { score = 0 } },
    },
    sortKey = "dateModified",
    direction = "desc",
  })
  eq(listTitles(sorted), { "newer", "older" })
end

T["filter: nothing selected and everything selected are one state"] = function()
  local hasActiveTypeFilter = discourseNodeTypeFilter.hasActiveTypeFilter
  eq(
    hasActiveTypeFilter({ selectedTypeIds = {}, allTypeIds = ALL_TYPE_IDS }),
    false
  )
  eq(
    hasActiveTypeFilter({
      selectedTypeIds = ALL_TYPE_IDS,
      allTypeIds = ALL_TYPE_IDS,
    }),
    false
  )
  eq(
    hasActiveTypeFilter({
      selectedTypeIds = { "claim" },
      allTypeIds = ALL_TYPE_IDS,
    }),
    true
  )
  eq(
    discourseNodeTypeFilter.toPanelSelectedIds({
      selectedTypeIds = {},
      allTypeIds = ALL_TYPE_IDS,
    }),
    ALL_TYPE_IDS
  )
  eq(
    discourseNodeTypeFilter.fromPanelSelectedIds({
      panelSelectedIds = ALL_TYPE_IDS,
      allTypeIds = ALL_TYPE_IDS,
    }),
    {}
  )
  eq(
    discourseNodeTypeFilter.fromPanelSelectedIds({
      panelSelectedIds = { "claim", "evidence" },
      allTypeIds = ALL_TYPE_IDS,
    }),
    { "claim", "evidence" }
  )
  eq(discourseNodeTypeFilter.NODE_TYPE_FILTER_SEARCH_THRESHOLD, 7)
end

T["filter: node types are narrowed by a part of their name"] = function()
  local filter = discourseNodeTypeFilter.filterNodeTypesByQuery
  eq(#filter(NODE_TYPES, "  "), 4)
  eq(
    listTitles(vim.tbl_map(function(nodeType)
      return { title = nodeType.name }
    end, filter(NODE_TYPES, " CLAIM "))),
    { "Claim", "Claim map" }
  )
end

T["filter: an exact name beats the first prefix match"] = function()
  local getBestPrefixMatch = function(query, selectedTypeIds)
    local nodeType = nodeTypeChipCompletion.getBestPrefixMatch({
      nodeTypes = NODE_TYPES,
      query = query,
      selectedTypeIds = selectedTypeIds or {},
    })
    return nodeType and nodeType.name
  end
  eq(getBestPrefixMatch("cl"), "Claim")
  eq(getBestPrefixMatch("claim m"), "Claim map")
  eq(getBestPrefixMatch(" CLAIM "), "Claim")
  eq(getBestPrefixMatch("cl", { "claim" }), "Claim map")
  eq(getBestPrefixMatch("laim"), nil)
  eq(getBestPrefixMatch(""), nil)
end

T["chips: the completion suffix is the rest of the type name"] = function()
  local getCompletionSuffix = function(query, name)
    return nodeTypeChipCompletion.getCompletionSuffix({
      bestPrefixMatch = name and { name = name },
      query = query,
    })
  end
  eq(getCompletionSuffix("cl", "Claim"), "aim")
  eq(getCompletionSuffix(" CL ", "Claim"), "aim")
  eq(getCompletionSuffix("claim", "Claim"), "")
  eq(getCompletionSuffix("é", "Évidence"), "vidence")
  eq(getCompletionSuffix("zz", nil), "")
end

T["badge: three letters of the tag or of the name"] = function()
  local formatNodeTypeBadgeText = nodeTypeBadge.formatNodeTypeBadgeText
  eq(formatNodeTypeBadgeText("#clm-candidate"), "CLM")
  eq(formatNodeTypeBadgeText(" Issue "), "ISS")
  eq(formatNodeTypeBadgeText("Ño"), "ÑO")
  local badge = nodeTypeBadge.getNodeTypeBadge({
    nodeType = { name = "Claim", tag = "  ", color = "#7DA13E" },
    nodeIndex = 1,
  })
  eq({ badge.text, badge.baseColor }, { "CLA", "#7DA13E" })
end

local JANUARY_FIFTH_MS = 1767625440000

T["dates: the label and the timestamp follow the locale"] = function()
  local format = function(locale)
    local params =
      { epochMs = JANUARY_FIFTH_MS, locale = locale, timeZone = "UTC" }
    return { localeDate.formatDate(params), localeDate.formatTimestamp(params) }
  end
  eq(format("en-US"), { "Jan 5, 2026", "Jan 5, 2026, 3:04 PM" })
  eq(format("en-GB"), { "5 Jan 2026", "5 Jan 2026, 15:04" })
  eq(format("pt-BR"), { "5 de jan. de 2026", "5 de jan. de 2026, 15:04" })
  eq(format("es-ES"), { "5 ene 2026", "5 ene 2026, 15:04" })
  eq(format("fr-FR"), { "5 janv. 2026", "5 janv. 2026, 15:04" })
  eq(format("de-DE"), { "5. Jan. 2026", "05.01.2026, 15:04" })
  eq(format("pt_BR.UTF-8"), format("pt-BR"))
  eq(format("C"), format("en-US"))
end

T["dates: source dates take a locale"] = function()
  local dates = sourceDates.getSourceDates({
    isImported = true,
    lastModified = JANUARY_FIFTH_MS,
    stat = { ctime = JANUARY_FIFTH_MS, mtime = 0 },
    locale = "pt-BR",
    timeZone = "UTC",
  })
  eq(dates.modifiedAt.label, "5 de jan. de 2026")
  eq(dates.createdAt.title, "5 de jan. de 2026, 15:04")
end

T["author: a known authorId reads its name"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(
    discourseNodeAuthor.resolveAuthorName({
      plugin = plugin,
      file = workspace.getFileByPath(plugin, IMPORTED_PATH),
      userNames = plugin.settings.userNames,
    }),
    "Ada"
  )
end

T["author: a missing authorId is the local user"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(discourseNodeAuthor.LOCAL_AUTHOR_NAME, "You")
  eq(
    discourseNodeAuthor.resolveAuthorName({
      plugin = plugin,
      file = workspace.getFileByPath(plugin, CLAIM_PATH),
      userNames = plugin.settings.userNames,
    }),
    "You"
  )
end

T["author: an unresolvable authorId is not the local user"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = workspace.getFileByPath(plugin, IMPORTED_PATH)
  eq(discourseNodeAuthor.UNRESOLVED_AUTHOR_NAME, "Unknown")
  eq(
    discourseNodeAuthor.resolveAuthorName({
      plugin = plugin,
      file = file,
      userNames = {},
    }),
    "Unknown"
  )
  helpers.writeFile(
    plugin.workspacePath .. "/Notes/Text author.md",
    "---\nauthorId: someone\n---\n"
  )
  local byPath = discourseNodeAuthor.buildAuthorNameByPath({
    plugin = plugin,
    files = { file, workspace.getFileByPath(plugin, "Notes/Text author.md") },
    userNames = plugin.settings.userNames,
  })
  eq(byPath, { [IMPORTED_PATH] = "Ada", ["Notes/Text author.md"] = "Unknown" })
  eq(discourseNodeAuthor.isUnattributedAuthorName("Unknown"), true)
  eq(discourseNodeAuthor.isUnattributedAuthorName("You"), false)
end

T["author: names come from the settings while sync is off"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local wasRefreshed = false
  local userNames = discourseNodeAuthor.useAuthorNames({
    plugin = plugin,
    candidates = {},
  }, function()
    wasRefreshed = true
  end)
  eq(userNames["12"], "Ada")
  eq(wasRefreshed, false)
end

local SUMMON_TYPES = {
  { id = "claim", name = "Claim" },
  { id = "evidence", name = "Evidence" },
  { id = "question", name = "Question" },
}

local describeGroups = function(groups)
  return vim.tbl_map(function(group)
    return { group.nodeType.name, listTitles(group.nodes) }
  end, groups)
end

T["summon: nodes are grouped by type in settings order"] = function()
  local groups = nodeSummonResults.groupNodesForSummonMenu({
    nodes = {
      makeNode("Why do birds fly", "question"),
      makeNode("Birds fly south", "claim"),
      makeNode("Arctic terns migrate", "claim"),
    },
    nodeTypes = SUMMON_TYPES,
    query = "",
  })
  eq(describeGroups(groups), {
    { "Claim", { "Arctic terns migrate", "Birds fly south" } },
    { "Question", { "Why do birds fly" } },
  })
end

T["summon: only the top 10 results of each type are kept"] = function()
  local nodes = {}
  for letter in ("LKJIHGFEDCBA"):gmatch(".") do
    table.insert(nodes, makeNode(letter, "claim"))
  end
  table.insert(nodes, makeNode("Z", "evidence"))
  local groups = nodeSummonResults.groupNodesForSummonMenu({
    nodes = nodes,
    nodeTypes = SUMMON_TYPES,
    query = "",
  })
  eq(describeGroups(groups), {
    { "Claim", { "A", "B", "C", "D", "E", "F", "G", "H", "I", "J" } },
    { "Evidence", { "Z" } },
  })
end

T["summon: each type narrows to matching titles, best first"] = function()
  local groups = nodeSummonResults.groupNodesForSummonMenu({
    nodes = {
      makeNode("A study of terns", "claim"),
      makeNode("Terns migrate", "claim"),
      makeNode("Swallows fly", "claim"),
      makeNode("Do terns sleep", "question"),
    },
    nodeTypes = SUMMON_TYPES,
    query = "tern",
  })
  eq(describeGroups(groups), {
    { "Claim", { "Terns migrate", "A study of terns" } },
    { "Question", { "Do terns sleep" } },
  })
end

T["summon: unchecked types lose their groups"] = function()
  local nodes = {
    makeNode("Terns migrate", "claim"),
    makeNode("Do terns sleep", "question"),
  }
  local group = function(nodeTypeIds, query)
    return describeGroups(nodeSummonResults.groupNodesForSummonMenu({
      nodes = nodes,
      nodeTypes = SUMMON_TYPES,
      query = query or "",
      nodeTypeIds = nodeTypeIds,
    }))
  end
  eq(group({ "question" }), { { "Question", { "Do terns sleep" } } })
  eq(#group({}), 2)
  eq(group({}, "zzz"), {})
end

T["nodes: collecting them gives every node an instance id"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local nodes =
    assert(getDiscourseNodes.collectDiscourseNodesFromWorkspace(plugin))
  eq(#nodes, 4)
  eq(nodes[4].file.path, CLAIM_PATH)
  eq(nodes[4].nodeInstanceId, "019d7372-cace-7db2-ae9a-112f98f64454")
  eq(nodes[4].frontmatter.supports, "also a user key")
  eq(nodes[3].file.path, EVIDENCE_PATH)
  eq(nodes[3].nodeInstanceId:match(UUID_V7) ~= nil, true)
  local written = helpers.readFile(plugin.workspacePath .. "/" .. EVIDENCE_PATH)
  local writtenLine = "nodeInstanceId: " .. nodes[3].nodeInstanceId
  eq(written:find(writtenLine, 1, true) ~= nil, true)

  local again =
    assert(getDiscourseNodes.collectDiscourseNodesFromWorkspace(plugin))
  eq(again[3].nodeInstanceId, nodes[3].nodeInstanceId)
  local all =
    assert(getDiscourseNodes.collectDiscourseNodesFromWorkspace(plugin, true))
  eq(#all, 5)
  eq(all[1].file.path, IMPORTED_PATH)
end

T["insert target: the link replaces the range taken at open"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local bufnr = helpers.editFile(plugin.workspacePath .. "/Notes/Plain note.md")
  vim.api.nvim_buf_set_lines(bufnr, 4, -1, false, { "See SELECTED here" })
  local editor = editorUtils.getActiveEditor()
  editor.selection = {
    from = { line = 4, ch = 4 },
    to = { line = 4, ch = 12 },
  }
  local target = editorInsertTarget.snapshotInsertTarget(plugin, editor)
  eq(target.file.path, "Notes/Plain note.md")
  eq({ target.from, target.to }, { editor.selection.from, editor.selection.to })

  editorInsertTarget.insertLinkAtInsertTarget({
    plugin = plugin,
    file = workspace.getFileByPath(plugin, CLAIM_PATH),
    target = target,
  })
  eq(
    vim.api.nvim_buf_get_lines(bufnr, 4, 5, false)[1],
    "See [[CLM - Swallows can carry coconuts]] here"
  )
  eq(vim.api.nvim_win_get_cursor(0), { 5, 41 })
end

T["insert target: a buffer outside the workspace has none"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(editorInsertTarget.snapshotInsertTarget(plugin, nil), nil)
  vim.cmd.enew()
  local editor = editorUtils.getActiveEditor()
  eq(editorInsertTarget.snapshotInsertTarget(plugin, editor), nil)
  eq(QueryEngine.new(plugin):functional(), false)
end

return T
