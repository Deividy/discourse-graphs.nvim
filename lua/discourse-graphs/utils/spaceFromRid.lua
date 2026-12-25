local console = require("discourse-graphs.utils.console")
local http = require("discourse-graphs.utils.http")
local rid = require("discourse-graphs.utils.rid")

local M = {}

local MISSING_SPACE = { spaceName = "", spaceId = -1 }

---@param client DGSupabaseClient
---@param nodeRid string
---@param callback fun(err?: DgError, space?: { spaceName: string, spaceId: integer })
function M.getSpaceNameIdFromRid(client, nodeRid, callback)
  local spaceUri = rid.ridToSpaceUriAndLocalId(nodeRid).spaceUri
  http.maybeSingle(
    client,
    "Space",
    { select = "name, id", url = "eq." .. spaceUri },
    function(err, data)
      if err or not data then
        console.error("Error fetching space name:", err)
        callback(nil, MISSING_SPACE)
        return
      end
      callback(nil, { spaceName = data.name, spaceId = data.id })
    end
  )
end

---@param client DGSupabaseClient
---@param spaceUris string[]
---@param callback fun(err?: DgError, spaceIdsByUri?: table<string, integer>)
function M.getSpaceIdsBySpaceUris(client, spaceUris, callback)
  local unique = {}
  local isListed = {}
  for _, spaceUri in ipairs(spaceUris) do
    if spaceUri ~= "" and not isListed[spaceUri] then
      isListed[spaceUri] = true
      table.insert(unique, spaceUri)
    end
  end
  if #unique == 0 then
    callback(nil, {})
    return
  end

  http.select(
    client,
    "Space",
    { select = "id, url", url = http.inList(unique) },
    function(err, data)
      local spaceIdsByUri = {}
      if err then
        console.error("Error fetching space IDs by URLs:", err)
        callback(nil, spaceIdsByUri)
        return
      end
      for _, row in ipairs(data or {}) do
        if row.url ~= nil and type(row.id) == "number" then
          spaceIdsByUri[row.url] = row.id
        end
      end
      callback(nil, spaceIdsByUri)
    end
  )
end

return M
