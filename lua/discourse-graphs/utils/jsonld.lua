local canvasHtml = require("discourse-graphs.components.canvas.canvasHtml")
local codeReferences = require("discourse-graphs.utils.codeReferences")
local collectGraph = require("discourse-graphs.utils.collectGraph").collectGraph
local createNode = require("discourse-graphs.utils.createNode")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local date = require("discourse-graphs.utils.date")
local errors = require("discourse-graphs.utils.errors")
local internalLinkParsing =
  require("discourse-graphs.utils.internalLinkParsing")
local json = require("discourse-graphs.utils.json")
local metadataCache = require("discourse-graphs.utils.metadataCache")
local nativeJsonFileDialogs =
  require("discourse-graphs.utils.nativeJsonFileDialogs")
local notice = require("discourse-graphs.utils.notice").notice
local rid = require("discourse-graphs.utils.rid")
local splitFrontmatter =
  require("discourse-graphs.utils.splitFrontmatter").splitFrontmatter
local supabaseContext = require("discourse-graphs.utils.supabaseContext")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local INFO_NOTICE_MS = 3000
local EXPORT_NOTICE_MS = 5000
local DIALOG_TITLE = "Export JSON-LD"
local NO_NODES = "No discourse nodes yet"
local SUBTYPE_NOTE = "note"
local SUBTYPE_SCHEMA = "schema"
local INVERSE_SUFFIX = "-inverse"
local PREFIX_IN_FORMAT = "^(%u+)%f[%U]"
local CORE_TYPES = {
  Question = "dg:Question",
  Claim = "dg:Claim",
  Evidence = "dg:Evidence",
  Source = "dg:Source",
}
local CONTEXT_KEYS = {
  "rdf",
  "rdfs",
  "owl",
  "dct",
  "prov",
  "sioc",
  "dgb",
  "dg",
  "subClassOf",
  "domain",
  "range",
  "title",
  "label",
  "modified",
  "created",
  "content",
  "source",
  "destination",
  "predicate",
  "nodeSchema",
  "relationDef",
  "relationInstance",
  "inverseOf",
}
local DOCUMENT_KEYS = { "@context", "@id", "prov:generatedAtTime", "@graph" }
local RECORD_KEYS = {
  "@id",
  "@type",
  "title",
  "label",
  "subClassOf",
  "prefix",
  "color",
  "domain",
  "range",
  "inverseOf",
  "predicate",
  "source",
  "destination",
  "content",
  "created",
  "modified",
  "extras",
}

local makeRecord = function(fields)
  return json.object(fields, RECORD_KEYS)
end

local makeReference = function(iri)
  return { ["@id"] = iri, ["@type"] = "@id" }
end

---@return table
function M.jsonLdContext()
  return json.object({
    rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
    rdfs = "http://www.w3.org/2000/01/rdf-schema#",
    owl = "http://www.w3.org/2002/07/owl#",
    dct = "http://purl.org/dc/terms/",
    prov = "http://www.w3.org/ns/prov#",
    sioc = "http://rdfs.org/sioc/ns#",
    dgb = "https://discoursegraphs.com/schema/dg_base#",
    dg = "https://discoursegraphs.com/schema/dg_core#",
    subClassOf = makeReference("rdfs:subClassOf"),
    domain = makeReference("rdfs:domain"),
    range = makeReference("rdfs:range"),
    title = "dct:title",
    label = "rdfs:label",
    modified = "dct:modified",
    created = "dct:date",
    content = "sioc:content",
    source = makeReference("dgb:source"),
    destination = makeReference("dgb:destination"),
    predicate = makeReference("rdf:predicate"),
    nodeSchema = "dgb:NodeSchema",
    relationDef = "dgb:RelationDef",
    relationInstance = "dgb:RelationInstance",
    inverseOf = makeReference("owl:inverseOf"),
  }, CONTEXT_KEYS)
end

local makeIdMaker = function(spaceUri)
  return function(localId, subtype)
    return rid.spaceUriAndLocalIdToRid(
      spaceUri,
      vim.uri_encode(localId, "rfc3986"),
      subtype
    )
  end
end

local listTripleEnds = function(settings, relationTypeId, key, toId)
  local ids, seen = {}, {}
  for _, triple in ipairs(settings.discourseRelations) do
    local nodeTypeId = triple[key]
    if triple.relationshipTypeId == relationTypeId and not seen[nodeTypeId] then
      seen[nodeTypeId] = true
      table.insert(ids, toId(nodeTypeId, SUBTYPE_SCHEMA))
    end
  end
  return ids
end

---@param settings Settings
---@param toId fun(localId: string, subtype: string): string
---@return table[]
function M.getJsonLdSchema(settings, toId)
  local records = {}
  for _, nodeType in ipairs(settings.nodeTypes) do
    table.insert(
      records,
      makeRecord({
        ["@id"] = toId(nodeType.id, SUBTYPE_SCHEMA),
        ["@type"] = "nodeSchema",
        label = nodeType.name,
        subClassOf = CORE_TYPES[nodeType.name],
        prefix = (nodeType.format or ""):match(PREFIX_IN_FORMAT),
        color = canvasHtml.toHexColor(nodeType.color),
        content = nodeType.description,
      })
    )
  end
  for _, relationType in ipairs(settings.relationTypes) do
    local id = toId(relationType.id, SUBTYPE_SCHEMA)
    local sources = listTripleEnds(settings, relationType.id, "sourceId", toId)
    local destinations =
      listTripleEnds(settings, relationType.id, "destinationId", toId)
    table.insert(
      records,
      makeRecord({
        ["@id"] = id,
        ["@type"] = "relationDef",
        label = relationType.label,
        domain = sources,
        range = destinations,
      })
    )
    table.insert(
      records,
      makeRecord({
        ["@id"] = id .. INVERSE_SUFFIX,
        ["@type"] = "relationDef",
        label = relationType.complement,
        domain = destinations,
        range = sources,
        inverseOf = id,
      })
    )
  end
  return records
end

local getNodeId = function(plugin, node, toId)
  local frontmatter = metadataCache.getFrontmatter(plugin, node.file) or {}
  local importedFromRid = frontmatter.importedFromRid
  if type(importedFromRid) == "string" and rid.isRid(importedFromRid) then
    return importedFromRid
  end
  local nodeInstanceId = frontmatter.nodeInstanceId
  local hasId = type(nodeInstanceId) == "string" and nodeInstanceId ~= ""
  return toId(hasId and nodeInstanceId or node.file.path, SUBTYPE_NOTE)
end

local getLinkLabel = function(link)
  return link:match("^%[%[[^|]*|(.+)%]%]$")
    or link:match("^%[%[(.+)%]%]$")
    or link:match("^%[([^%]]+)%]")
end

local linkToNodes = function(line, findNodeId)
  local pieces, position = {}, 1
  for _, link in ipairs(internalLinkParsing.findInternalLinks(line)) do
    local isEmbed = line:sub(link.index, link.index) == "!"
    local nodeId = not isEmbed
      and findNodeId(internalLinkParsing.extractLinktext(link.match))
    if nodeId then
      table.insert(pieces, line:sub(position, link.index))
      table.insert(
        pieces,
        string.format("[%s](%s)", getLinkLabel(link.match), nodeId)
      )
      position = link.index + #link.match + 1
    end
  end
  table.insert(pieces, line:sub(position))
  return table.concat(pieces)
end

local getContent = function(plugin, node, idsByPath, linkIndex)
  local body = splitFrontmatter(workspace.read(node.file) or "").body
  local lines = vim.split(vim.trim(body), "\r?\n")
  local isNonProse = metadataCache.findNonProseLines(lines)
  local findNodeId = function(linktext)
    local linkpath = linktext:gsub("#.*$", "")
    local target =
      metadataCache.getLinkpathDest(linkIndex, linkpath, node.file.path)[1]
    return target and idsByPath[target.path]
  end
  for index, line in ipairs(lines) do
    if not isNonProse[index] then
      lines[index] = linkToNodes(line, findNodeId)
    end
  end
  return table.concat(lines, "\n")
end

---@param plugin DiscourseGraphPlugin
---@param graph DiscourseGraph
---@return table
function M.getJsonLdData(plugin, graph)
  local spaceUri = supabaseContext.getLocalSpaceUri(plugin)
  local toId = makeIdMaker(spaceUri)
  local records = M.getJsonLdSchema(plugin.settings, toId)
  local linkIndex = metadataCache.makeLinkIndex(plugin)

  local idsByPath = {}
  for _, node in ipairs(graph.nodes) do
    idsByPath[node.file.path] = getNodeId(plugin, node, toId)
  end
  for _, node in ipairs(graph.nodes) do
    local stat = assert(workspace.stat(node.file))
    local locations =
      vim.tbl_map(codeReferences.formatLocation, node.references)
    table.insert(
      records,
      makeRecord({
        ["@id"] = idsByPath[node.file.path],
        ["@type"] = toId(node.nodeType.id, SUBTYPE_SCHEMA),
        title = node.file.basename,
        label = createNode.extractNodeContent(
          node.nodeType.format,
          node.file.basename
        ),
        content = getContent(plugin, node, idsByPath, linkIndex),
        created = crossAppConverters.toISOString(stat.ctime),
        modified = crossAppConverters.toISOString(stat.mtime),
        extras = #locations > 0 and { codeReferences = locations } or nil,
      })
    )
  end
  for _, relation in ipairs(graph.relations) do
    table.insert(
      records,
      makeRecord({
        ["@type"] = "relationInstance",
        predicate = toId(relation.relationType.id, SUBTYPE_SCHEMA),
        source = idsByPath[relation.source.file.path],
        destination = idsByPath[relation.destination.file.path],
      })
    )
  end
  return json.object({
    ["@context"] = M.jsonLdContext(),
    ["@id"] = spaceUri,
    ["prov:generatedAtTime"] = crossAppConverters.toISOString(date.now()),
    ["@graph"] = records,
  }, DOCUMENT_KEYS)
end

---@param plugin DiscourseGraphPlugin
function M.exportJsonLd(plugin)
  local graph = collectGraph(plugin)
  if #graph.nodes == 0 then
    notice(NO_NODES, INFO_NOTICE_MS)
    return
  end
  nativeJsonFileDialogs.saveJsonToUserLocation({
    title = DIALOG_TITLE,
    fileName = vim.fs.basename(plugin.workspacePath) .. ".json",
    content = json.encode(M.getJsonLdData(plugin, graph), 2),
  }, function(err, filePath)
    if err then
      notice(
        string.format("JSON-LD export failed: %s", errors.message(err)),
        EXPORT_NOTICE_MS,
        vim.log.levels.ERROR
      )
    elseif filePath then
      notice(
        string.format("Exported %d nodes to %s.", #graph.nodes, filePath),
        EXPORT_NOTICE_MS
      )
    end
  end)
end

return M
