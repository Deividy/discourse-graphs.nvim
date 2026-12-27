local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local errors = require("discourse-graphs.utils.errors")
local http = require("discourse-graphs.utils.http")

local M = {}

local ASSETS_BUCKET_NAME = "assets"
local UNIQUE_VIOLATION_CODE = "23505"
local ALREADY_EXISTS_STATUS = "409"
local BLOCK_BYTES = 64
local LENGTH_BYTES = 8
local BITS_PER_BYTE = 8
local INITIAL_HASH = {
  0x6a09e667,
  0xbb67ae85,
  0x3c6ef372,
  0xa54ff53a,
  0x510e527f,
  0x9b05688c,
  0x1f83d9ab,
  0x5be0cd19,
}
local ROUND_CONSTANTS = {
  0x428a2f98,
  0x71374491,
  0xb5c0fbcf,
  0xe9b5dba5,
  0x3956c25b,
  0x59f111f1,
  0x923f82a4,
  0xab1c5ed5,
  0xd807aa98,
  0x12835b01,
  0x243185be,
  0x550c7dc3,
  0x72be5d74,
  0x80deb1fe,
  0x9bdc06a7,
  0xc19bf174,
  0xe49b69c1,
  0xefbe4786,
  0x0fc19dc6,
  0x240ca1cc,
  0x2de92c6f,
  0x4a7484aa,
  0x5cb0a9dc,
  0x76f988da,
  0x983e5152,
  0xa831c66d,
  0xb00327c8,
  0xbf597fc7,
  0xc6e00bf3,
  0xd5a79147,
  0x06ca6351,
  0x14292967,
  0x27b70a85,
  0x2e1b2138,
  0x4d2c6dfc,
  0x53380d13,
  0x650a7354,
  0x766a0abb,
  0x81c2c92e,
  0x92722c85,
  0xa2bfe8a1,
  0xa81a664b,
  0xc24b8b70,
  0xc76c51a3,
  0xd192e819,
  0xd6990624,
  0xf40e3585,
  0x106aa070,
  0x19a4c116,
  0x1e376c08,
  0x2748774c,
  0x34b0bcb5,
  0x391c0cb3,
  0x4ed8aa4a,
  0x5b9cca4f,
  0x682e6ff3,
  0x748f82ee,
  0x78a5636f,
  0x84c87814,
  0x8cc70208,
  0x90befffa,
  0xa4506ceb,
  0xbef9a3f7,
  0xc67178f2,
}

local band, bor, bxor, bnot = bit.band, bit.bor, bit.bxor, bit.bnot
local rshift, ror, tobit = bit.rshift, bit.ror, bit.tobit

local toPadded = function(content)
  local zeroCount = (BLOCK_BYTES - (#content + 1 + LENGTH_BYTES) % BLOCK_BYTES)
    % BLOCK_BYTES
  local bitLength = #content * BITS_PER_BYTE
  local lengthBytes = {}
  for index = LENGTH_BYTES, 1, -1 do
    lengthBytes[index] = string.char(bitLength % 256)
    bitLength = math.floor(bitLength / 256)
  end
  return content
    .. "\128"
    .. string.rep("\0", zeroCount)
    .. table.concat(lengthBytes)
end

local hashBlock = function(padded, offset, hash)
  local words = {}
  for index = 1, 16 do
    local first, second, third, fourth =
      padded:byte(offset + index * 4 - 3, offset + index * 4)
    words[index] = bor(
      bit.lshift(first, 24),
      bit.lshift(second, 16),
      bit.lshift(third, 8),
      fourth
    )
  end
  for index = 17, 64 do
    local previous, older = words[index - 15], words[index - 2]
    local small = bxor(ror(previous, 7), ror(previous, 18), rshift(previous, 3))
    local large = bxor(ror(older, 17), ror(older, 19), rshift(older, 10))
    words[index] = tobit(words[index - 16] + small + words[index - 7] + large)
  end

  local a, b, c, d, e, f, g, h = unpack(hash)
  for index = 1, 64 do
    local sigma1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
    local choice = bxor(band(e, f), band(bnot(e), g))
    local first =
      tobit(h + sigma1 + choice + ROUND_CONSTANTS[index] + words[index])
    local sigma0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
    local majority = bxor(band(a, b), band(a, c), band(b, c))
    local second = tobit(sigma0 + majority)
    h, g, f, e = g, f, e, tobit(d + first)
    d, c, b, a = c, b, a, tobit(first + second)
  end

  local sums = { a, b, c, d, e, f, g, h }
  for index = 1, 8 do
    hash[index] = tobit(hash[index] + sums[index])
  end
end

---@param filePath string
---@return string?
---@return DgError?
function M.readBinary(filePath)
  local file, openError = io.open(filePath, "rb")
  if not file then
    return nil, errors.new("unreadable", tostring(openError))
  end
  local content = file:read("*a")
  file:close()
  return content, nil
end

local isDuplicateKey = function(err)
  return type(err.cause) == "table" and err.cause.code == UNIQUE_VIOLATION_CODE
end

local isAlreadyUploaded = function(err)
  return type(err.cause) == "table"
    and tostring(err.cause.statusCode) == ALREADY_EXISTS_STATUS
end

---@param content string
---@return string
function M.sha256(content)
  local padded = toPadded(content)
  local hash = { unpack(INITIAL_HASH) }
  for offset = 0, #padded - 1, BLOCK_BYTES do
    hashBlock(padded, offset, hash)
  end
  return table.concat(vim.tbl_map(bit.tohex, hash))
end

---@param params { client: DGSupabaseClient, spaceId: integer, sourceLocalId: string, fname: string, sourcePath?: string, mimetype: string, created: integer, lastModified: integer, filePath: string }
---@param callback fun(err?: DgError, hashvalue?: string)
function M.addFile(params, callback)
  local client = params.client
  local content, readError = M.readBinary(params.filePath)
  if not content then
    callback(readError, nil)
    return
  end
  local hashvalue = M.sha256(content)
  local created = crossAppConverters.toISOString(params.created)
  local lastModified = crossAppConverters.toISOString(params.lastModified)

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
