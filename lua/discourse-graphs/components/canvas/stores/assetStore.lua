local fileManager = require("discourse-graphs.utils.fileManager")
local metadataCache = require("discourse-graphs.utils.metadataCache")
local tldraw = require("discourse-graphs.components.canvas.utils.tldraw")
local workspace = require("discourse-graphs.utils.workspace")
local uuidv4 = require("discourse-graphs.utils.generateUid").uuidv4

local M = {}

local ASSET_PREFIX = "obsidian.blockref."
local ASSET_SRC_PREFIX = "asset:"
local BLOCK_ID_LINE = "^%^([%w%-]+)%s*$"
local BLOCK_ID_SUFFIX = "%s%^([%w%-]+)%s*$"
local INTERNAL_LINK = "%[%[(.-)%]%]"
local CODE_FENCE = "```"

---@alias LinkResolver fun(linkPath: string): TFile?

---@class BlockRefParams
---@field plugin DiscourseGraphPlugin
---@field canvasFile TFile
---@field targetFile TFile
---@field content? string

---@param assetIdOrSrc? string
---@return string?
function M.extractBlockRefId(assetIdOrSrc)
  if type(assetIdOrSrc) ~= "string" or assetIdOrSrc == "" then
    return nil
  end
  if vim.startswith(assetIdOrSrc, ASSET_SRC_PREFIX) then
    local raw = vim.split(assetIdOrSrc, ":", { plain = true })[2] or ""
    if not vim.startswith(raw, ASSET_PREFIX) then
      return nil
    end
    return raw:sub(#ASSET_PREFIX + 1)
  end
  if vim.startswith(assetIdOrSrc, ASSET_PREFIX) then
    return assetIdOrSrc:sub(#ASSET_PREFIX + 1)
  end
  return nil
end

---@param blockRefId string
---@return string
function M.toAssetSrc(blockRefId)
  return ASSET_SRC_PREFIX .. ASSET_PREFIX .. blockRefId
end

local toLinkPath = function(paragraph)
  local rawLink = table.concat(paragraph, "\n"):match(INTERNAL_LINK)
  if not rawLink or vim.trim(rawLink) == "" then
    return nil
  end
  return vim.split(vim.trim(rawLink), "|", { plain = true })[1]
end

---@param content string
---@return table<string, string>
---@return string[]
function M.getBlockLinkPaths(content)
  local linkPathsByBlockRefId = {}
  local blockRefIds = {}
  local paragraph = {}
  local isInsideFence = false
  for _, line in ipairs(vim.split(content, "\r?\n")) do
    local isFence = vim.startswith(line, CODE_FENCE)
    if isFence then
      isInsideFence = not isInsideFence
    end
    if isFence or isInsideFence or vim.trim(line) == "" then
      paragraph = {}
    else
      table.insert(paragraph, line)
      local blockRefId = line:match(BLOCK_ID_LINE)
        or line:match(BLOCK_ID_SUFFIX)
      local linkPath = blockRefId and toLinkPath(paragraph)
      if linkPath then
        table.insert(blockRefIds, blockRefId)
        linkPathsByBlockRefId[blockRefId] = linkPath
      end
    end
  end
  return linkPathsByBlockRefId, blockRefIds
end

---@param plugin DiscourseGraphPlugin
---@param canvasFile TFile
---@return LinkResolver
function M.makeLinkResolver(plugin, canvasFile)
  local filesByLinkPath = {}
  return function(linkPath)
    if filesByLinkPath[linkPath] == nil then
      local file =
        metadataCache.getFirstLinkpathDest(plugin, linkPath, canvasFile.path)
      filesByLinkPath[linkPath] = file or false
    end
    return filesByLinkPath[linkPath] or nil
  end
end

local readContent = function(params)
  return params.content or workspace.read(params.canvasFile) or ""
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, src?: string }
---@return TFile?
function M.resolveLinkedFileFromSrc(params)
  local blockRefId = M.extractBlockRefId(params.src)
  local linkPath = blockRefId
    and M.getBlockLinkPaths(readContent(params))[blockRefId]
  if not linkPath then
    return nil
  end
  return metadataCache.getFirstLinkpathDest(
    params.plugin,
    linkPath,
    params.canvasFile.path
  )
end

---@param params BlockRefParams
---@return string?
function M.findBlockRefForFile(params)
  local resolveLink = M.makeLinkResolver(params.plugin, params.canvasFile)
  local linkPathsByBlockRefId, blockRefIds =
    M.getBlockLinkPaths(readContent(params))
  for _, blockRefId in ipairs(blockRefIds) do
    local linked = resolveLink(linkPathsByBlockRefId[blockRefId])
    if linked and linked.path == params.targetFile.path then
      return blockRefId
    end
  end
  return nil
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, linkedFile: TFile, content: string }
---@return string
---@return string
function M.addWikilinkBlockrefForFile(params)
  local blockRefId = uuidv4()
  local linkText = fileManager.fileToLinktext(
    params.plugin,
    params.linkedFile,
    params.canvasFile.path
  )
  local linkBlock = string.format("[[%s]]\n^%s\n", linkText, blockRefId)
  return M.toAssetSrc(blockRefId),
    string.format("%s\n%s", params.content, linkBlock)
end

---@param params BlockRefParams
---@return string
---@return string
function M.ensureBlockRefForFile(params)
  local existingBlockRef = M.findBlockRefForFile(params)
  if existingBlockRef then
    return existingBlockRef, params.content
  end
  local src, content = M.addWikilinkBlockrefForFile({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    linkedFile = params.targetFile,
    content = params.content,
  })
  return M.extractBlockRefId(src), content
end

return M
