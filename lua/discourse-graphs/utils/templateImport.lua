local async = require("discourse-graphs.utils.async")
local console = require("discourse-graphs.utils.console")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local errors = require("discourse-graphs.utils.errors")
local http = require("discourse-graphs.utils.http")
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local FEATURE = "Import template from groups"
local CANDIDATE_COLUMNS = "id,source_local_id,name,literal_content,"
  .. "author_id,space_id,last_modified"

---@class TemplateImportCandidate
---@field id integer
---@field sourceNodeTypeId string
---@field nodeTypeName string
---@field templateName string
---@field templateContent string
---@field authorId? integer
---@field authorName? string
---@field spaceId integer
---@field spaceName string
---@field spaceUri? string
---@field lastModified? integer

local parseLiteralContent = function(literalContent)
  if type(literalContent) == "table" and not vim.islist(literalContent) then
    return literalContent
  end
  if type(literalContent) ~= "string" then
    return {}
  end
  local ok, parsed = pcall(vim.json.decode, literalContent, {
    luanil = { object = true, array = true },
  })
  return ok and type(parsed) == "table" and parsed or {}
end

local toNonEmptyString = function(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local toRowWithTemplate = function(row)
  local content = parseLiteralContent(row.literal_content)
  local templateName = toNonEmptyString(content.template)
  local templateContent = content.template_content
  local isUsable = toNonEmptyString(row.source_local_id)
    and toNonEmptyString(row.name)
    and row.space_id ~= nil
    and templateName
    and type(templateContent) == "string"
  if not isUsable then
    return nil
  end
  return {
    row = row,
    templateName = templateName,
    templateContent = templateContent,
  }
end

local needValue = function(err, value, message)
  if err or not value then
    error(errors.new("network", message, err), 0)
  end
  return value
end

local fetchTemplateImportCandidates = function(params)
  local plugin = params.plugin
  local trimmedNodeTypeName = jsString.trim(params.nodeTypeName)
  if trimmedNodeTypeName == "" then
    return {}
  end

  local clientError, client =
    async.call(supabaseContext.getLoggedInClient, plugin)
  needValue(clientError, client, "Cannot get Supabase client")
  local contextError, context =
    async.call(supabaseContext.getSupabaseContext, plugin)
  needValue(contextError, context, "Cannot get Supabase context")

  local groups = lazyRequire.need("utils.groups", FEATURE)
  local groupsError, groupIds = async.call(groups.getAvailableGroupIds, client)
  if groupsError then
    error(groupsError, 0)
  end
  if #groupIds == 0 then
    return {}
  end

  local importNodes = require("discourse-graphs.utils.importNodes")
  local namesError = async.call(importNodes.fetchUserNames, plugin, client)
  if namesError then
    error(namesError, 0)
  end

  local err, rows = async.call(http.select, client, "my_concepts", {
    select = CANDIDATE_COLUMNS,
    is_schema = "eq.true",
    is_relation = "eq.false",
    name = "eq." .. trimmedNodeTypeName,
    space_id = "neq." .. context.spaceId,
  })
  if err then
    console.error("Error fetching shared template candidates:", err)
    error(
      errors.new(
        "network",
        "Failed to fetch shared templates: " .. errors.message(err),
        err
      ),
      0
    )
  end

  local rowsWithTemplates = {}
  local spaceIds = {}
  local isListed = {}
  for _, row in ipairs(rows or {}) do
    local candidate = toRowWithTemplate(row)
    if candidate then
      table.insert(rowsWithTemplates, candidate)
    end
    if candidate and not isListed[row.space_id] then
      isListed[row.space_id] = true
      table.insert(spaceIds, row.space_id)
    end
  end
  local spaceError, spaceInfoById =
    async.call(importNodes.getSpaceInfoFromIds, client, spaceIds)
  if spaceError then
    error(spaceError, 0)
  end

  local candidates = vim.tbl_map(function(entry)
    local row = entry.row
    local spaceInfo = spaceInfoById[row.space_id] or {}
    return {
      id = row.id,
      sourceNodeTypeId = row.source_local_id,
      nodeTypeName = row.name,
      templateName = entry.templateName,
      templateContent = entry.templateContent,
      authorId = row.author_id,
      authorName = row.author_id
          and typeUtils.getUserNameById(plugin, row.author_id)
        or nil,
      spaceId = row.space_id,
      spaceName = spaceInfo.name or string.format("Space %s", row.space_id),
      spaceUri = spaceInfo.url,
      lastModified = row.last_modified and crossAppConverters.toEpochMs(
        row.last_modified
      ) or nil,
    }
  end, rowsWithTemplates)
  return jsString.sortStable(candidates, function(left, right)
    return (right.lastModified or 0) - (left.lastModified or 0)
  end)
end

---@param params { plugin: DiscourseGraphPlugin, nodeTypeName: string }
---@param callback fun(err?: DgError, candidates?: TemplateImportCandidate[])
function M.fetchTemplateImportCandidates(params, callback)
  async.run(function()
    return fetchTemplateImportCandidates(params)
  end, callback)
end

return M
