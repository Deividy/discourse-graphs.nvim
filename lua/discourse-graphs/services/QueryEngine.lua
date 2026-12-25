local console = require("discourse-graphs.utils.console")
local extractContentFromTitle = require(
  "discourse-graphs.utils.extractContentFromTitle"
).extractContentFromTitle
local fuzzySearch = require("discourse-graphs.utils.fuzzySearch")
local getDiscourseNodeFormatExpression = require(
  "discourse-graphs.utils.getDiscourseNodeFormatExpression"
).getDiscourseNodeFormatExpression
local jsString = require("discourse-graphs.utils.jsString")
local metadataCache = require("discourse-graphs.utils.metadataCache")
local titleFromTaggedLine =
  require("discourse-graphs.utils.taggedLine").titleFromTaggedLine
local utf16 = require("discourse-graphs.utils.utf16")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local MIN_QUERY_LENGTH = 2
local IMPORT_FOLDER_PREFIX = "import/"
local VALID_ID_PATTERN = "^[-.+%w_]+$"
local MIN_CONSECUTIVE_MATCHES = 2
local EARLY_MATCH_RATIO = 0.7
local NO_FRONTMATTER = {}

---@class SearchableNode
---@field file TFile
---@field title string
---@field nodeTypeId string
---@field tagLine? { line: integer, tag: string }

---@class RankedDiscourseNode: SearchableNode
---@field match SearchResult

---@class QueryEngine
---@field plugin DiscourseGraphPlugin
local QueryEngine = {}
QueryEngine.__index = QueryEngine

local isTruthy = function(value)
  return value ~= nil
    and value ~= vim.NIL
    and value ~= false
    and value ~= ""
    and value ~= 0
end

local readFrontmatter = function(plugin, file)
  return metadataCache.getFrontmatter(plugin, file) or NO_FRONTMATTER
end

local reverse = function(items)
  local reversed = {}
  for index = #items, 1, -1 do
    table.insert(reversed, items[index])
  end
  return reversed
end

local toLinkedFileName = function(relation)
  local linked = relation:match("%[%[(.-)%]%]")
  if linked then
    return (linked:gsub("|.*$", ""))
  end
  return (relation:gsub("^%[%[", ""):gsub("%]%]$", ""))
end

local readExistingRelatedFiles = function(frontmatter, selectedRelationType)
  local rawExistingRelations = frontmatter[selectedRelationType]
  local relationValues = vim.islist(rawExistingRelations)
      and rawExistingRelations
    or { rawExistingRelations }
  local existingRelatedFiles = {}
  for _, relation in ipairs(relationValues) do
    if type(relation) == "string" then
      table.insert(existingRelatedFiles, toLinkedFileName(relation))
    end
  end
  return existingRelatedFiles
end

local isExistingRelatedFile = function(file, existingRelatedFiles)
  for _, existingFile in ipairs(existingRelatedFiles) do
    local isSameFile = file.basename == existingFile:gsub("%.md$", "")
      or file.name == existingFile
    if isSameFile then
      return true
    end
  end
  return false
end

local findNodeTypeById = function(nodeTypes, nodeTypeId)
  for _, nodeType in ipairs(nodeTypes) do
    if nodeType.id == nodeTypeId then
      return nodeType
    end
  end
  return nil
end

local findPatternMatch = function(patterns, validNodeTypes, fileName)
  for _, pattern in ipairs(patterns) do
    local isUsable = pattern.enabled
      and jsString.trim(pattern.alternativePattern) ~= ""
    local isMatch = isUsable
      and fileName:match(
          getDiscourseNodeFormatExpression(pattern.alternativePattern)
        )
        ~= nil
    local matchedNodeType = isMatch
      and findNodeTypeById(validNodeTypes, pattern.nodeTypeId)
    if matchedNodeType then
      return pattern, matchedNodeType
    end
  end
  return nil, nil
end

local indexNodeTypesByTag = function(nodeTypes)
  local nodeTypeByTag = {}
  local hasTags = false
  for _, nodeType in ipairs(nodeTypes) do
    if isTruthy(nodeType.tag) then
      hasTags = true
      nodeTypeByTag[jsString.toLowerCase(nodeType.tag)] = {
        nodeType = nodeType,
        tag = nodeType.tag,
      }
    end
  end
  return nodeTypeByTag, hasTags
end

local findTagHits = function(tags, nodeTypeByTag)
  local hits = {}
  local seen = {}
  for _, tagCache in ipairs(tags) do
    local match = nodeTypeByTag[jsString.toLowerCase(tagCache.tag:sub(2))]
    local key = match
      and string.format("%d:%s", tagCache.line, match.nodeType.id)
    if match and not seen[key] then
      seen[key] = true
      table.insert(hits, {
        line = tagCache.line,
        nodeType = match.nodeType,
        tag = match.tag,
      })
    end
  end
  return hits
end

---@param plugin DiscourseGraphPlugin
---@return QueryEngine
function M.new(plugin)
  return setmetatable({ plugin = plugin }, QueryEngine)
end

---@return boolean
function QueryEngine:functional()
  return false
end

---@param nodeTypes DiscourseNode[]
---@return SearchableNode[]
function QueryEngine:getSearchableNodes(nodeTypes)
  local isConfiguredTypeId = {}
  for _, nodeType in ipairs(nodeTypes) do
    isConfiguredTypeId[nodeType.id] = true
  end

  local nodes = {}
  for _, file in ipairs(self:getFilesWithNodeTypeId()) do
    local nodeTypeId = readFrontmatter(self.plugin, file).nodeTypeId
    if type(nodeTypeId) == "string" and isConfiguredTypeId[nodeTypeId] then
      table.insert(nodes, {
        file = file,
        title = file.basename,
        nodeTypeId = nodeTypeId,
      })
    end
  end
  return nodes
end

---@param nodeTypes DiscourseNode[]
---@return SearchableNode[]
function QueryEngine:getCandidateNodes(nodeTypes)
  local nodeTypeByTag, hasTags = indexNodeTypesByTag(nodeTypes)
  if not hasTags then
    return {}
  end

  local candidates = {}
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    local fileCache = metadataCache.getFileCache(self.plugin, file)
    local hits = findTagHits(fileCache and fileCache.tags or {}, nodeTypeByTag)
    local content = #hits > 0 and workspace.read(file) or ""
    local lines = vim.split(content, "\n", { plain = true })
    for _, hit in ipairs(hits) do
      local title = titleFromTaggedLine(lines[hit.line + 1] or "")
      if title ~= "" then
        table.insert(candidates, {
          file = file,
          title = title,
          nodeTypeId = hit.nodeType.id,
          tagLine = { line = hit.line, tag = hit.tag },
        })
      end
    end
  end
  return candidates
end

---@param query string
---@param nodeTypeId? string
---@return TFile[]
function QueryEngine:searchDiscourseNodesByTitle(query, nodeTypeId)
  if not query or utf16.length(query) < MIN_QUERY_LENGTH then
    return {}
  end
  local files = {}
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    local frontmatter = readFrontmatter(self.plugin, file)
    local isWantedType = isTruthy(frontmatter.nodeTypeId)
      and (not isTruthy(nodeTypeId) or frontmatter.nodeTypeId == nodeTypeId)
    if isWantedType and self:fuzzySearch(file.basename, query) then
      table.insert(files, file)
    end
  end
  return reverse(files)
end

---@param nodeInstanceId string
---@return TFile?
function QueryEngine:getDiscourseNodeById(nodeInstanceId)
  if not nodeInstanceId:match(VALID_ID_PATTERN) then
    console.error("Malformed id:", nodeInstanceId)
    return nil
  end
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    if readFrontmatter(self.plugin, file).nodeInstanceId == nodeInstanceId then
      return file
    end
  end
  return nil
end

---@param params { query: string, compatibleNodeTypeIds: string[], activeFile: TFile, selectedRelationType: string }
---@return TFile[]
function QueryEngine:searchCompatibleNodeByTitle(params)
  local query = params.query
  if not query or utf16.length(query) < MIN_QUERY_LENGTH then
    return {}
  end
  local activeFile = params.activeFile
  local existingRelatedFiles = readExistingRelatedFiles(
    readFrontmatter(self.plugin, activeFile),
    params.selectedRelationType
  )

  local files = {}
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    local nodeTypeId = readFrontmatter(self.plugin, file).nodeTypeId
    local isCompatible = file.path ~= activeFile.path
      and type(nodeTypeId) == "string"
      and vim.list_contains(params.compatibleNodeTypeIds, nodeTypeId)
      and self:fuzzySearch(file.basename, query)
      and not isExistingRelatedFile(file, existingRelatedFiles)
    if isCompatible then
      table.insert(files, file)
    end
  end
  return reverse(files)
end

---@param target string
---@param search string
---@return boolean
function QueryEngine:fuzzySearch(target, search)
  if not isTruthy(search) or not isTruthy(target) then
    return false
  end
  local targetLower = jsString.toLowerCase(target)
  local searchLower = jsString.toLowerCase(search)
  if targetLower:find(searchLower, 1, true) then
    return true
  end

  local targetUnits = utf16.listUnits(targetLower)
  local searchUnits = utf16.listUnits(searchLower)
  if #searchUnits > #targetUnits then
    return false
  end

  local searchIndex = 0
  local consecutiveMatches = 0
  local minConsecutive = math.min(MIN_CONSECUTIVE_MATCHES, #searchUnits)
  for _, unit in ipairs(targetUnits) do
    if searchIndex >= #searchUnits then
      break
    end
    if unit == searchUnits[searchIndex + 1] then
      searchIndex = searchIndex + 1
      consecutiveMatches = consecutiveMatches + 1
      local isEarlyMatch = consecutiveMatches >= minConsecutive
        and searchIndex >= #searchUnits * EARLY_MATCH_RATIO
      if isEarlyMatch then
        return true
      end
    else
      consecutiveMatches = 0
    end
  end
  return searchIndex == #searchUnits
end

---@param patterns BulkImportPattern[]
---@param validNodeTypes DiscourseNode[]
---@return BulkImportCandidate[]
function QueryEngine:scanForBulkImportCandidates(patterns, validNodeTypes)
  local candidates = {}
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    local currentNodeTypeId = readFrontmatter(self.plugin, file).nodeTypeId
    local isAlreadyNode = isTruthy(currentNodeTypeId)
      and findNodeTypeById(validNodeTypes, currentNodeTypeId) ~= nil
    local pattern, matchedNodeType
    if not isAlreadyNode then
      pattern, matchedNodeType =
        findPatternMatch(patterns, validNodeTypes, file.basename)
    end
    if pattern then
      table.insert(candidates, {
        file = file,
        matchedNodeType = matchedNodeType,
        alternativePattern = pattern.alternativePattern,
        extractedContent = extractContentFromTitle(
          pattern.alternativePattern,
          file.basename
        ),
        selected = false,
      })
    end
  end
  return candidates
end

---@return TFile[]
function QueryEngine:getImportedNodePages()
  local files = {}
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    if vim.startswith(file.path, IMPORT_FOLDER_PREFIX) then
      local frontmatter = readFrontmatter(self.plugin, file)
      local isImportedNode = isTruthy(frontmatter.importedFromRid)
        and isTruthy(frontmatter.nodeInstanceId)
      if isImportedNode then
        table.insert(files, file)
      end
    end
  end
  return files
end

---@return TFile[]
function QueryEngine:getFilesWithNodeInstanceId()
  local files = {}
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    if isTruthy(readFrontmatter(self.plugin, file).nodeInstanceId) then
      table.insert(files, file)
    end
  end
  return files
end

---@param opts? { excludeImported?: boolean }
---@return TFile[]
function QueryEngine:getFilesWithNodeTypeId(opts)
  local excludeImported = opts ~= nil and opts.excludeImported == true
  local files = {}
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    local frontmatter = readFrontmatter(self.plugin, file)
    local isImported = isTruthy(frontmatter.importedFromRid)
      or isTruthy(frontmatter.importedFromSpaceUri)
    local isWanted = isTruthy(frontmatter.nodeTypeId)
      and not (excludeImported and isImported)
    if isWanted then
      table.insert(files, file)
    end
  end
  return files
end

---@param importedFromRid string
---@return TFile?
function QueryEngine:getFileByImportedFromRid(importedFromRid)
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    local frontmatter = readFrontmatter(self.plugin, file)
    if frontmatter.importedFromRid == importedFromRid then
      return file
    end
  end
  return nil
end

---@param endpointId string
---@return TFile?
function QueryEngine:getFileByEndpoint(endpointId)
  for _, file in ipairs(self:getFilesWithNodeInstanceId()) do
    local frontmatter = readFrontmatter(self.plugin, file)
    local isEndpoint = frontmatter.nodeInstanceId == endpointId
      or frontmatter.importedFromRid == endpointId
    if isEndpoint then
      return file
    end
  end
  return nil
end

---@param nodeInstanceId string
---@param importedFromRid string
---@return TFile?
function QueryEngine:findExistingImportedFile(nodeInstanceId, importedFromRid)
  for _, file in ipairs(workspace.getMarkdownFiles(self.plugin)) do
    local frontmatter = readFrontmatter(self.plugin, file)
    local isSameNode = frontmatter.nodeInstanceId == nodeInstanceId
      and frontmatter.importedFromRid == importedFromRid
    if isSameNode then
      return file
    end
  end
  return nil
end

local filterCandidatesByNodeTypeIds = function(candidates, nodeTypeIds)
  if not nodeTypeIds or #nodeTypeIds == 0 then
    return candidates
  end
  return vim.tbl_filter(function(candidate)
    return vim.list_contains(nodeTypeIds, candidate.nodeTypeId)
  end, candidates)
end

local nodesFirst = function(left, right)
  return (left.tagLine and 1 or 0) - (right.tagLine and 1 or 0)
end

local withMatch = function(candidate, match)
  return vim.tbl_extend("force", candidate, { match = match })
end

---@param params { candidates: SearchableNode[], query: string, nodeTypeIds?: string[] }
---@return RankedDiscourseNode[]
function M.rankDiscourseNodesByTitle(params)
  local filtered =
    filterCandidatesByNodeTypeIds(params.candidates, params.nodeTypeIds)
  local trimmedQuery = jsString.trim(params.query)

  if trimmedQuery == "" then
    local copied = vim.list_slice(filtered)
    local sorted = jsString.sortStable(copied, function(left, right)
      local delta = jsString.localeCompare(left.title, right.title)
      return delta ~= 0 and delta or nodesFirst(left, right)
    end)
    return vim.tbl_map(function(candidate)
      return withMatch(candidate, { score = 0, matches = {} })
    end, sorted)
  end

  local score = fuzzySearch.prepareFuzzySearch(trimmedQuery)
  local ranked = {}
  for _, candidate in ipairs(filtered) do
    local match = score(candidate.title)
    if match then
      table.insert(ranked, withMatch(candidate, match))
    end
  end
  return jsString.sortStable(ranked, function(left, right)
    local delta = right.match.score - left.match.score
    return delta ~= 0 and delta or nodesFirst(left, right)
  end)
end

---@param params { queryEngine?: QueryEngine, plugin: DiscourseGraphPlugin }
---@return { importedFromRid: string, nodeInstanceId: string }[]
function M.getImportedNodesRaw(params)
  local engine = params.queryEngine or M.new(params.plugin)
  local entries = {}
  for _, file in ipairs(engine:getImportedNodePages()) do
    local frontmatter = readFrontmatter(params.plugin, file)
    local hasBothIds = isTruthy(frontmatter.importedFromRid)
      and isTruthy(frontmatter.nodeInstanceId)
    if hasBothIds then
      table.insert(entries, {
        importedFromRid = frontmatter.importedFromRid,
        nodeInstanceId = frontmatter.nodeInstanceId,
      })
    end
  end
  return entries
end

return M
