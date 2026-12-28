local async = require("discourse-graphs.lib.async")
local date = require("discourse-graphs.lib.date")
local errors = require("discourse-graphs.lib.errors")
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

local uploadOnce = function(params, hashvalue)
  local exists = async.await(
    http.rpc,
    params.client,
    "file_exists",
    { hashvalue = hashvalue }
  )
  if exists then
    return
  end
  local uploadError = async.call(http.upload, params.client, {
    bucket = ASSETS_BUCKET_NAME,
    path = hashvalue,
    filePath = params.filePath,
    contentType = params.mimetype,
  })
  if uploadError and not isAlreadyUploaded(uploadError) then
    errors.raiseIf(uploadError)
  end
end

local saveReference = function(params, hashvalue)
  local created = date.toISOString(params.created)
  local lastModified = date.toISOString(params.lastModified)
  local insertError = async.call(http.insert, params.client, "FileReference", {
    space_id = params.spaceId,
    source_local_id = params.sourceLocalId,
    last_modified = lastModified,
    filepath = params.fname,
    filehash = hashvalue,
    source_path = params.sourcePath or vim.NIL,
    created = created,
  })
  if not insertError then
    return
  end
  if not isDuplicateKey(insertError) then
    errors.raiseIf(insertError)
  end
  async.await(http.update, params.client, {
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
  })
end

---@param params { client: DGSupabaseClient, spaceId: integer, sourceLocalId: string, fname: string, sourcePath?: string, mimetype: string, created: integer, lastModified: integer, filePath: string }
---@param callback fun(err?: DgError, hashvalue?: string)
function M.addFile(params, callback)
  async.run(function()
    local content, readError = readBinary(params.filePath)
    errors.raiseIf(readError)
    local hashvalue = sha256(content)
    uploadOnce(params, hashvalue)
    saveReference(params, hashvalue)
    return hashvalue
  end, callback)
end

return M
