local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local errors = require("discourse-graphs.lib.errors")
local http = require("discourse-graphs.lib.http")
local json = require("discourse-graphs.lib.json")
local lists = require("discourse-graphs.lib.lists")
local pluginModule = require("discourse-graphs.plugin")

local M = {}

---@class SpaceInfo
---@field name string
---@field url string
---@field platform string

---@class NodeInstanceImportInfo
---@field conceptId? integer
---@field schema? { nodeTypeId: string, name: string }
---@field coreTitle? string
---@field sourceDocumentId? integer

---@param client DGSupabaseClient
---@param spaceIds integer[]
---@param callback fun(err?: DgError, spaceInfoById?: table<integer, SpaceInfo>)
function M.getSpaceInfoFromIds(client, spaceIds, callback)
  if #spaceIds == 0 then
    callback(nil, {})
    return
  end
  http.select(
    client,
    "my_spaces",
    { select = "id, name, url, platform", id = http.inList(spaceIds) },
    function(err, data)
      if err then
        console.error("Error fetching spaces:", err)
      end
      local spaceMap = {}
      for _, row in ipairs(not err and data or {}) do
        local isComplete = row.id ~= nil
          and row.name ~= nil
          and row.url ~= nil
          and row.platform ~= nil
        if isComplete then
          spaceMap[row.id] =
            { name = row.name, url = row.url, platform = row.platform }
        end
      end
      callback(nil, spaceMap)
    end
  )
end

---@param plugin DiscourseGraphPlugin
---@param client DGSupabaseClient
---@param callback fun(err?: DgError, namesByLocalId?: table<string, string>)
function M.fetchUserNames(plugin, client, callback)
  async.run(function()
    local err, accounts = async.call(http.select, client, "my_accounts", {
      select = "id, name, account_local_id",
      agent_type = "eq.person",
    })
    if err or not accounts then
      console.error("Could not get the user names:", err)
      return {}
    end
    local nameById = json.object({})
    local nameByLocalId = {}
    for _, account in ipairs(accounts) do
      if account.name ~= nil then
        nameById[tostring(account.id)] = account.name
        if account.account_local_id ~= nil then
          nameByLocalId[account.account_local_id] = account.name
        end
      end
    end
    errors.raiseIf(pluginModule.saveSettings(plugin, function(settings)
      settings.userNames = nameById
    end).error)
    return nameByLocalId
  end, callback)
end

---@param params { client: DGSupabaseClient, spaceId: integer, nodeInstanceIds: string[] }
---@param callback fun(err?: DgError, infoByInstance?: table<string, NodeInstanceImportInfo>)
function M.fetchNodeImportInfoForInstances(params, callback)
  async.run(function()
    local client, spaceId = params.client, params.spaceId
    local instanceError, instanceRows =
      async.call(http.select, client, "my_concepts", {
        select = "id, source_local_id, schema_id,"
          .. " core_title:literal_content->>core_title,"
          .. " sourceDocument:reference_content->sourceDocument",
        space_id = "eq." .. spaceId,
        is_schema = "eq.false",
        is_relation = "eq.false",
        source_local_id = http.inList(params.nodeInstanceIds),
      })
    if instanceError or not instanceRows then
      console.error("Error fetching node instance concepts:", instanceError)
      return json.object({})
    end

    local schemaIds = {}
    for _, row in ipairs(instanceRows) do
      table.insert(schemaIds, row.schema_id)
    end
    schemaIds = lists.toUniqueList(schemaIds)

    local schemasById = {}
    if #schemaIds > 0 then
      local schemaError, schemaRows =
        async.call(http.select, client, "my_concepts", {
          select = "id, source_local_id, name",
          space_id = "eq." .. spaceId,
          is_schema = "eq.true",
          is_relation = "eq.false",
          id = http.inList(schemaIds),
        })
      if schemaError then
        console.error("Error fetching node type schemas:", schemaError)
      end
      for _, row in ipairs(schemaRows or {}) do
        local isComplete = row.id ~= nil
          and row.source_local_id ~= nil
          and row.name ~= nil
        if isComplete then
          schemasById[row.id] =
            { nodeTypeId = row.source_local_id, name = row.name }
        end
      end
    end

    local result = json.object({})
    for _, row in ipairs(instanceRows) do
      if row.source_local_id ~= nil then
        result[row.source_local_id] = {
          conceptId = row.id,
          schema = row.schema_id and schemasById[row.schema_id] or nil,
          coreTitle = row.core_title,
          sourceDocumentId = type(row.sourceDocument) == "number"
              and row.sourceDocument
            or nil,
        }
      end
    end
    return result
  end, callback)
end

return M
