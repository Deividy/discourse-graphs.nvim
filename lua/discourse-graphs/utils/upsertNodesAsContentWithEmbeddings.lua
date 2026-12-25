local config = require("discourse-graphs.config")
local console = require("discourse-graphs.utils.console")
local errors = require("discourse-graphs.utils.errors")
local http = require("discourse-graphs.utils.http")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local EMBEDDING_BATCH_SIZE = 200
local EMBEDDINGS_PATH = "/embeddings/openai/small"

local toJavaScriptText = function(value)
  if type(value) ~= "table" then
    return tostring(value)
  end
  if vim.islist(value) and #value > 0 then
    return table.concat(vim.tbl_map(tostring, value), ",")
  end
  return "[object Object]"
end

local isFalsy = function(value)
  return not value or value == vim.NIL or value == "" or value == 0
end

local toApiError = function(err, batchNumber)
  local cause = type(err.cause) == "table" and err.cause or {}
  if not cause.status then
    return errors.new("network", "Failed to fetch", err)
  end
  local ok, errorData = pcall(vim.json.decode, cause.body or "")
  local detail = ok and type(errorData) == "table" and errorData.error
  if not ok then
    detail = string.format(
      "Server responded with %d: %s",
      cause.status,
      cause.body or ""
    )
  end
  return errors.new(
    "network",
    string.format(
      "API Error (%d) processing batch %d: %s",
      cause.status,
      batchNumber,
      isFalsy(detail) and "Failed to fetch embeddings"
        or toJavaScriptText(detail)
    ),
    err
  )
end

local fetchEmbeddingBatch = function(nextApiRoot, batch, batchNumber)
  local err, response = http.try(function(callback)
    http.request({
      method = "POST",
      url = nextApiRoot .. EMBEDDINGS_PATH,
      headers = { ["Content-Type"] = "application/json" },
      body = http.encodeBody({ input = batch }),
    }, callback)
  end)
  if err then
    error(toApiError(err, batchNumber), 0)
  end
  local data = response.data
  if type(data) ~= "table" or not vim.islist(data.data or false) then
    error(
      errors.new(
        "network",
        string.format(
          "Invalid API response format for batch %d. Expected 'data' array.",
          batchNumber
        )
      ),
      0
    )
  end
  return vim.tbl_map(function(item)
    return item.embedding
  end, data.data)
end

local fetchEmbeddings = function(texts)
  local allEmbeddings = {}
  if #texts == 0 then
    return allEmbeddings
  end
  local supabaseConfig, configError = config.getSupabaseConfig()
  if not supabaseConfig then
    error(configError, 0)
  end
  for start = 1, #texts, EMBEDDING_BATCH_SIZE do
    local batch = vim.list_slice(texts, start, start + EMBEDDING_BATCH_SIZE - 1)
    local batchNumber = (start - 1) / EMBEDDING_BATCH_SIZE + 1
    vim.list_extend(
      allEmbeddings,
      fetchEmbeddingBatch(supabaseConfig.nextApiRoot, batch, batchNumber)
    )
  end
  if #texts ~= #allEmbeddings then
    error(
      errors.new(
        "network",
        string.format(
          "Mismatch between nodes (%d) and embeddings (%d)",
          #texts,
          #allEmbeddings
        )
      ),
      0
    )
  end
  return allEmbeddings
end

---@param params { nodes: DiscourseNodeData[], plugin: DiscourseGraphPlugin }
---@param callback fun(err?: DgError, contentsByNodeId?: table<string, ChangedNodeContent>)
function M.buildChangedNodeContent(params, callback)
  http.run(function()
    local contentsByNodeId = {}
    local titleChangedNodes = {}
    for _, node in ipairs(params.nodes) do
      local fullText, readError = nil, nil
      if vim.list_contains(node.changeTypes, "content") then
        fullText, readError = workspace.read(node.file)
      end
      if readError then
        console.error(
          string.format("Error reading file content for %s:", node.file.path),
          readError
        )
      end
      if fullText then
        contentsByNodeId[node.nodeInstanceId] = { fullText = fullText }
      end
      if vim.list_contains(node.changeTypes, "title") then
        table.insert(titleChangedNodes, node)
      end
    end

    local titles = vim.tbl_map(function(node)
      return node.file.basename
    end, titleChangedNodes)
    local embeddingError, titleEmbeddings = http.try(function(done)
      http.run(function()
        return fetchEmbeddings(titles)
      end, done)
    end)
    if embeddingError then
      console.error(
        "buildChangedNodeContent: Embedding service failed – "
          .. errors.message(embeddingError)
      )
      error(embeddingError, 0)
    end
    for index, node in ipairs(titleChangedNodes) do
      local content = contentsByNodeId[node.nodeInstanceId] or {}
      content.titleEmbedding = titleEmbeddings[index]
      contentsByNodeId[node.nodeInstanceId] = content
    end
    return contentsByNodeId
  end, callback)
end

return M
