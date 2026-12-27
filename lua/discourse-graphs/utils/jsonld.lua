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
local maskNonProse = require("discourse-graphs.utils.maskNonProse").maskNonProse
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

local makeReference = function(iri)
  return { ["@id"] = iri, ["@type"] = "@id" }
end

M.jsonLdContext = {
  rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
  rdfs = "http://www.w3.org/2000/01/rdf-schema#",
  owl = "http://www.w3.org/2002/07/owl#",
  dct = "http://purl.org/dc/terms/",
  prov = "http://www.w3.org/ns/prov#",
  sioc = "http://rdfs.org/sioc/ns#",
  dgb = "https://discoursegraphs.com/schema/dg_base#",
  dg = "https://discoursegraphs.com/schema/dg_core#",
  dgv = "https://github.com/oasisresearchlab/dg-tldraw-web-view/schema#",
  nodeSchema = "dgb:NodeSchema",
  relationDef = "dgb:RelationDef",
  relationInstance = "dgb:RelationInstance",
  title = "dct:title",
  label = "rdfs:label",
  content = "sioc:content",
  created = "dct:date",
  modified = "dct:modified",
  subClassOf = makeReference("rdfs:subClassOf"),
  inverseOf = makeReference("owl:inverseOf"),
  domain = makeReference("rdfs:domain"),
  range = makeReference("rdfs:range"),
  predicate = makeReference("rdf:predicate"),
  source = makeReference("dgb:source"),
  destination = makeReference("dgb:destination"),
  prefix = "dgv:prefix",
  color = "dgv:color",
  extras = { ["@id"] = "dgv:extras", ["@type"] = "@json" },
}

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
    table.insert(records, {
      ["@id"] = toId(nodeType.id, SUBTYPE_SCHEMA),
      ["@type"] = "nodeSchema",
      label = nodeType.name,
      subClassOf = CORE_TYPES[nodeType.name],
      prefix = (nodeType.format or ""):match(PREFIX_IN_FORMAT),
      color = canvasHtml.toHexColor(nodeType.color),
      content = nodeType.description,
    })
  end
  for _, relationType in ipairs(settings.relationTypes) do
    local id = toId(relationType.id, SUBTYPE_SCHEMA)
    local sources = listTripleEnds(settings, relationType.id, "sourceId", toId)
    local destinations =
      listTripleEnds(settings, relationType.id, "destinationId", toId)
    table.insert(records, {
      ["@id"] = id,
      ["@type"] = "relationDef",
      label = relationType.label,
      domain = sources,
      range = destinations,
    })
    table.insert(records, {
      ["@id"] = id .. INVERSE_SUFFIX,
      ["@type"] = "relationDef",
      label = relationType.complement,
      domain = destinations,
      range = sources,
      inverseOf = id,
    })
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
  local localId = hasId and nodeInstanceId
    or vim.uri_encode(node.file.path, "rfc3986"):gsub("/", "%%2F")
  return toId(localId, SUBTYPE_NOTE)
end

local getLinkLabel = function(link)
  return link:match("^%[%[[^|]*|(.+)%]%]$")
    or link:match("^%[%[(.+)%]%]$")
    or link:match("^%[([^%]]+)%]")
end

local linkToNodes = function(line, prose, findNodeId)
  local pieces, position = {}, 1
  for _, link in ipairs(internalLinkParsing.findInternalLinks(prose)) do
    local isEmbed = prose:sub(link.index, link.index) == "!"
    local nodeId = not isEmbed and findNodeId(link.match)
    if nodeId then
      local label = getLinkLabel(link.match)
      table.insert(pieces, line:sub(position, link.index))
      table.insert(pieces, string.format("[%s](%s)", label, nodeId))
      position = link.index + #link.match + 1
    end
  end
  table.insert(pieces, line:sub(position))
  return table.concat(pieces)
end

local getContent = function(node, idsByPath, linkIndex)
  local body = splitFrontmatter(workspace.read(node.file) or "").body
  local content = vim.trim(body)
  if not content:find("[", 1, true) then
    return content
  end
  local findNodeId = function(link)
    local linkpath = internalLinkParsing.extractLinktext(link):gsub("#.*$", "")
    local target =
      metadataCache.getLinkpathDest(linkIndex, linkpath, node.file.path)[1]
    return target and idsByPath[target.path]
  end
  local lines = vim.split(content, "\n", { plain = true })
  for index, prose in ipairs(maskNonProse(lines)) do
    lines[index] = linkToNodes(lines[index], prose, findNodeId)
  end
  return table.concat(lines, "\n")
end

---@param plugin DiscourseGraphPlugin
---@param graph DiscourseGraph
---@return table
function M.getJsonLdData(plugin, graph)
  local spaceUri = supabaseContext.getLocalSpaceUri(plugin)
  local toId = function(localId, subtype)
    return rid.spaceUriAndLocalIdToRid(spaceUri, localId, subtype)
  end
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
    table.insert(records, {
      ["@id"] = idsByPath[node.file.path],
      ["@type"] = toId(node.nodeType.id, SUBTYPE_SCHEMA),
      title = node.file.basename,
      label = createNode.extractNodeContent(
        node.nodeType.format,
        node.file.basename
      ),
      content = getContent(node, idsByPath, linkIndex),
      created = crossAppConverters.toISOString(stat.ctime),
      modified = crossAppConverters.toISOString(stat.mtime),
      extras = #locations > 0 and { codeReferences = locations } or nil,
    })
  end
  for _, relation in ipairs(graph.relations) do
    if not relation.isTentative then
      table.insert(records, {
        ["@type"] = "relationInstance",
        predicate = toId(relation.relationType.id, SUBTYPE_SCHEMA),
        source = idsByPath[relation.source.file.path],
        destination = idsByPath[relation.destination.file.path],
      })
    end
  end
  return {
    ["@context"] = M.jsonLdContext,
    ["@id"] = spaceUri,
    ["prov:generatedAtTime"] = crossAppConverters.toISOString(date.now()),
    ["@graph"] = records,
  }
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
