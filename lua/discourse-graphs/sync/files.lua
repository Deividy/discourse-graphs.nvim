local date = require("discourse-graphs.lib.date")
local http = require("discourse-graphs.lib.http")
local readBinary = require("discourse-graphs.host.file").readBinary
local sha256 = require("discourse-graphs.lib.sha256").sha256

local M = {}

local ASSETS_BUCKET_NAME = "assets"
local UNIQUE_VIOLATION_CODE = "23505"
local ALREADY_EXISTS_STATUS = "409"

local isDuplicateKey = function(err)
  return type(err.cause) == "table" and err.cause.code == UNIQUE_VIOLATION_CODE
end

local isAlreadyUploaded = function(err)
  return type(err.cause) == "table"
    and tostring(err.cause.statusCode) == ALREADY_EXISTS_STATUS
end

---@param params { client: DGSupabaseClient, spaceId: integer, sourceLocalId: string, fname: string, sourcePath?: string, mimetype: string, created: integer, lastModified: integer, filePath: string }
---@param callback fun(err?: DgError, hashvalue?: string)
function M.addFile(params, callback)
  local client = params.client
  local content, readError = readBinary(params.filePath)
  if not content then
    callback(readError, nil)
    return
  end
  local hashvalue = sha256(content)
  local created = date.toISOString(params.created)
  local lastModified = date.toISOString(params.lastModified)

  local updateReference = function()
    http.update(client, {
      table = "FileReference",
      query = {
        source_local_id = "eq." .. params.sourceLocalId,
        space_id = "eq." .. params.spaceId,
        filepath = "eq." .. params.fname,
      },
      values = {
        last_modified = lastModified,
        filehash = hashvalue,
        created = created,
        source_path = params.sourcePath,
      },
    }, function(err)
      callback(err, not err and hashvalue or nil)
    end)
  end

  local insertReference = function()
    http.insert(client, "FileReference", {
      space_id = params.spaceId,
      source_local_id = params.sourceLocalId,
      last_modified = lastModified,
      filepath = params.fname,
      filehash = hashvalue,
      source_path = params.sourcePath or vim.NIL,
      created = created,
    }, function(err)
      if not err then
        callback(nil, hashvalue)
        return
      end
      if not isDuplicateKey(err) then
        callback(err, nil)
        return
      end
      updateReference()
    end)
  end

  http.rpc(
    client,
    "file_exists",
    { hashvalue = hashvalue },
    function(err, exists)
      if err then
        callback(err, nil)
        return
      end
      if exists then
        insertReference()
        return
      end
      http.upload(client, {
        bucket = ASSETS_BUCKET_NAME,
        path = hashvalue,
        filePath = params.filePath,
        contentType = params.mimetype,
      }, function(uploadError)
        if uploadError and not isAlreadyUploaded(uploadError) then
          callback(uploadError, nil)
          return
        end
        insertReference()
      end)
    end
  )
end

return M
