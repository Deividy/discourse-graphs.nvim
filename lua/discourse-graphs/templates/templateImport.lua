local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local date = require("discourse-graphs.lib.date")
local errors = require("discourse-graphs.lib.errors")
local groups = require("discourse-graphs.sync.groups")
local http = require("discourse-graphs.lib.http")
local jsString = require("discourse-graphs.lib.jsString")
local lists = require("discourse-graphs.lib.lists")
local remoteInfo = require("discourse-graphs.import.remoteInfo")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local typeUtils = require("discourse-graphs.schema.typeUtils")
local values = require("discourse-graphs.lib.values")

local M = {}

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

local toRowWithTemplate = function(row)
  local content = parseLiteralContent(row.literal_content)
  local templateName = values.toNonEmptyString(content.template)
  local templateContent = content.template_content
  local isUsable = values.toNonEmptyString(row.source_local_id)
    and values.toNonEmptyString(row.name)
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
    errors.raise("network", message, err)
  end
  return value
end

local fetchSharedNodeTypes = function(client, name, localSpaceId)
  local err, rows = async.call(http.select, client, "my_concepts", {
    select = CANDIDATE_COLUMNS,
    is_schema = "eq.true",
    is_relation = "eq.false",
    name = "eq." .. name,
    space_id = "neq." .. localSpaceId,
  })
  if err then
    console.error("Error fetching shared template candidates:", err)
    errors.raise(
      "network",
      "Failed to fetch shared templates: " .. errors.message(err),
      err
    )
  end
  return rows or {}
end

local toCandidate = function(plugin, entry, spaceInfo)
  local row = entry.row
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
    lastModified = row.last_modified and date.toEpochMs(row.last_modified),
  }
end

local fetchTemplateImportCandidates = function(params)
  local plugin = params.plugin
  local nodeTypeName = jsString.trim(params.nodeTypeName)
  if nodeTypeName == "" then
    return {}
  end

  local clientError, client =
    async.call(supabaseContext.getLoggedInClient, plugin)
  needValue(clientError, client, "Cannot get Supabase client")
  local contextError, context =
    async.call(supabaseContext.getSupabaseContext, plugin)
  needValue(contextError, context, "Cannot get Supabase context")
  if #async.await(groups.getAvailableGroupIds, client) == 0 then
    return {}
  end
  async.await(remoteInfo.fetchUserNames, plugin, client)

  local entries, spaceIds = {}, {}
  local rows = fetchSharedNodeTypes(client, nodeTypeName, context.spaceId)
  for _, row in ipairs(rows) do
    local entry = toRowWithTemplate(row)
    if entry then
      table.insert(entries, entry)
      table.insert(spaceIds, row.space_id)
    end
  end
  local spaceInfoById = async.await(
    remoteInfo.getSpaceInfoFromIds,
    client,
    lists.toUniqueList(spaceIds)
  )
  local candidates = vim.tbl_map(function(entry)
    return toCandidate(plugin, entry, spaceInfoById[entry.row.space_id] or {})
  end, entries)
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
