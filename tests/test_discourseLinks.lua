local helpers = dofile("tests/helpers.lua")
local discourseLinkFrontmatter =
  require("discourse-graphs.relations.discourseLinkFrontmatter")
local discourseLinkUtils =
  require("discourse-graphs.context.discourseLinkUtils")
local metadataCache = require("discourse-graphs.host.metadataCache")
local internalLinkParsing = require("discourse-graphs.lib.internalLinkParsing")
local relationsIndex = require("discourse-graphs.relations.relationsIndex")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local sourceDates = require("discourse-graphs.context.sourceDates")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM_LINK = "CLM - Swallows can carry coconuts"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local EVIDENCE_LINK = "EVD - A five ounce bird cannot carry a one pound coconut"
local SOURCE_PATH = "Notes/Plain note.md"
local MS_PER_MINUTE = 60 * 1000
local CREATED = 1785079800000
local MODIFIED = 1791709500000
local FILE_MTIME = 1796150700000

local listMatches = function(text)
  return vim.tbl_map(function(link)
    return { link.match, link.index }
  end, internalLinkParsing.findInternalLinks(text))
end

T["internal links: wikilinks and markdown links to .md are found"] = function()
  eq(listMatches("See [[A note]] and [label](Folder/B%20note.md#Heading)."), {
    { "[[A note]]", 4 },
    { "[label](Folder/B%20note.md#Heading)", 19 },
  })
end

T["internal links: other markdown links are not internal links"] = function()
  eq(listMatches("[site](https://example.org) [image](a.png) [[]]"), {})
end

T["internal links: an embed matches without its exclamation mark"] = function()
  eq(listMatches("![[Embedded]]"), { { "[[Embedded]]", 1 } })
end

T["internal links: the linktext of a wikilink stops at the alias"] = function()
  eq(internalLinkParsing.extractLinktext("[[A note|shown]]"), "A note")
  eq(
    internalLinkParsing.extractLinktext("[[A note#Heading]]"),
    "A note#Heading"
  )
end

T["internal links: the linktext of a markdown link is URL decoded"] = function()
  eq(
    internalLinkParsing.extractLinktext("[label](Folder/B%20note.md)"),
    "Folder/B note.md"
  )
  eq(internalLinkParsing.extractLinktext("[a (b)](C%C3%A9.md#x)"), "Cé.md#x")
end

T["internal links: a malformed escape keeps the raw path"] = function()
  eq(internalLinkParsing.extractLinktext("[label](100%zz.md)"), "100%zz.md")
end

T["internal links: escapes that are no UTF-8 keep the raw path"] = function()
  local decode = internalLinkParsing.decodeURIComponent
  eq(decode("%E9.md"), "%E9.md")
  eq(decode("%ED%A0%80.md"), "%ED%A0%80.md")
  eq(decode("%C0%80.md"), "%C0%80.md")
  eq(decode("%F0%9F%A6%9C.md"), "🦜.md")
end

T["link frontmatter: the node type id is a non empty string"] = function()
  local getNodeTypeId = discourseLinkFrontmatter.getNodeTypeIdFromFrontmatter
  eq(getNodeTypeId({ nodeTypeId = "node_a" }), "node_a")
  eq(getNodeTypeId({ nodeTypeId = "" }), nil)
  eq(getNodeTypeId({ nodeTypeId = 5 }), nil)
  eq(getNodeTypeId({ nodeTypeId = vim.NIL }), nil)
  eq(getNodeTypeId(nil), nil)
end

T["link frontmatter: an imported node has two endpoint ids"] = function()
  local getEndpointIds = discourseLinkFrontmatter.getEndpointIdsFromFrontmatter
  eq(getEndpointIds({ nodeInstanceId = "a", importedFromRid = "orn:b" }), {
    "a",
    "orn:b",
  })
  eq(getEndpointIds({ nodeInstanceId = "a", importedFromRid = "a" }), { "a" })
  eq(getEndpointIds({ importedFromRid = "orn:b" }), { "orn:b" })
  eq(getEndpointIds({ nodeInstanceId = 7 }), {})
  eq(getEndpointIds(nil), {})
end

T["link frontmatter: tentative and unconfigured are not counted"] = function()
  local count = discourseLinkFrontmatter.countDisplayableRelations({
    relations = {
      { id = "a", type = "known" },
      { id = "b", type = "known", tentative = true },
      { id = "c", type = "known", tentative = false },
      { id = "d", type = "deleted" },
    },
    isConfiguredType = function(relationTypeId)
      return relationTypeId == "known"
    end,
  })
  eq(count, 2)
end

local getLoadedPlugin = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  relationsIndex.ensureLoaded(plugin)
  return plugin
end

local resolve = function(plugin, linktext)
  return discourseLinkUtils.resolveDiscourseLinkTarget({
    plugin = plugin,
    linktext = linktext,
    sourcePath = SOURCE_PATH,
  })
end

T["link target: a link to a node resolves with its count"] = function()
  local plugin = getLoadedPlugin()
  local target = resolve(plugin, CLAIM_LINK)
  eq(target.file.path, CLAIM_PATH)
  eq(target.nodeType.name, "Claim")
  eq(target.relationCount, 4)
  relationsIndex.unload(plugin)
end

T["link target: a subpath is ignored"] = function()
  local plugin = getLoadedPlugin()
  eq(resolve(plugin, CLAIM_LINK .. "#Heading").file.path, CLAIM_PATH)
  eq(resolve(plugin, "#Heading"), nil)
  relationsIndex.unload(plugin)
end

T["link target: a node without an instance id counts zero"] = function()
  local plugin = getLoadedPlugin()
  local target = resolve(plugin, EVIDENCE_LINK)
  eq(target.nodeType.name, "Evidence")
  eq(target.relationCount, 0)
  relationsIndex.unload(plugin)
end

T["link target: a plain note or a missing file is not a target"] = function()
  local plugin = getLoadedPlugin()
  eq(resolve(plugin, "No frontmatter"), nil)
  eq(resolve(plugin, "Does not exist"), nil)
  relationsIndex.unload(plugin)
end

T["link target: a node of an unconfigured type is not a target"] = function()
  local plugin = getLoadedPlugin()
  plugin.settings.nodeTypes = vim.tbl_filter(function(nodeType)
    return nodeType.name ~= "Claim"
  end, plugin.settings.nodeTypes)
  eq(resolve(plugin, CLAIM_LINK), nil)
  relationsIndex.unload(plugin)
end

T["link target: before the index loads the count is zero"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(resolve(plugin, CLAIM_LINK).relationCount, 0)
end

T["link target: the first linkpath dest accepts a full path"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file =
    metadataCache.getFirstLinkpathDest(plugin, CLAIM_PATH, SOURCE_PATH)
  eq(file.path, CLAIM_PATH)
end

T["link target: the query engine lists the files the store needs"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local queryEngine = relationsStore.getQueryEngine(plugin)
  eq(#queryEngine:getFilesWithNodeTypeId(), 5)
  eq(#queryEngine:getImportedNodePages(), 1)
  eq(workspace.exists(queryEngine:getFilesWithNodeTypeId()[1]), true)
end

local importedDates = function(overrides)
  return sourceDates.getSourceDates(vim.tbl_extend("force", {
    isImported = true,
    lastModified = MODIFIED,
    stat = { ctime = CREATED, mtime = FILE_MTIME },
    timeZone = "UTC",
    locale = "en-US",
  }, overrides or {}))
end

T["source dates: the label has a short month name and no time"] = function()
  local dates = importedDates()
  eq(dates.createdAt.label, "Jul 26, 2026")
  eq(dates.modifiedAt.label, "Oct 11, 2026")
end

T["source dates: the title keeps the full timestamp"] = function()
  eq(importedDates().createdAt.title, "Jul 26, 2026, 3:30 PM")
  eq(importedDates().modifiedAt.title, "Oct 11, 2026, 9:05 AM")
end

T["source dates: midnight and noon read as twelve"] = function()
  local midnight = CREATED - (15 * 60 + 30) * MS_PER_MINUTE
  local stat = { ctime = midnight, mtime = midnight + 12 * 60 * MS_PER_MINUTE }
  local dates = importedDates({ stat = stat, lastModified = vim.NIL })
  eq(dates.createdAt.title, "Jul 26, 2026, 12:00 AM")
  eq(dates.modifiedAt.title, "Jul 26, 2026, 12:00 PM")
end

T["source dates: an invalid lastModified falls back to mtime"] = function()
  for _, lastModified in ipairs({ vim.NIL, "2026-10-11", 0 / 0, 1e20 }) do
    eq(
      importedDates({ lastModified = lastModified }).modifiedAt.label,
      "Dec 1, 2026"
    )
  end
  local dates = sourceDates.getSourceDates({
    isImported = true,
    stat = { ctime = CREATED, mtime = FILE_MTIME },
    timeZone = "UTC",
    locale = "en-US",
  })
  eq(dates.modifiedAt.label, "Dec 1, 2026")
end

T["source dates: a local node has no source dates"] = function()
  eq(importedDates({ isImported = false }), nil)
end

T["source dates: a file without stats has no source dates"] = function()
  eq(
    sourceDates.getSourceDates({
      isImported = true,
      lastModified = MODIFIED,
      timeZone = "UTC",
      locale = "en-US",
    }),
    nil
  )
end

return T
