local console = require("discourse-graphs.utils.console")
local jsString = require("discourse-graphs.utils.jsString")
local metadataCache = require("discourse-graphs.utils.metadataCache")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local MARKDOWN_IMAGE = "^!%[[^%]]*%]%(([^)]+)%)"
local WIKILINK_EMBED = "^!%[%[([^%]]+)%]%]"
local IMAGE_EXTENSIONS = {
  png = true,
  jpg = true,
  jpeg = true,
  gif = true,
  webp = true,
  svg = true,
  bmp = true,
  tif = true,
  tiff = true,
}

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return table?
function M.getFrontmatterForFile(plugin, file)
  local cache = metadataCache.getFileCache(plugin, file)
  return cache and cache.frontmatter or nil
end

---@param frontmatter? table
---@return string?
function M.getNodeTypeIdFromFrontmatter(frontmatter)
  local nodeTypeId = frontmatter and frontmatter.nodeTypeId
  return type(nodeTypeId) == "string" and nodeTypeId or nil
end

local normalizeLinkTarget = function(target)
  local unwrapped = target:gsub('%s+"[^"]*"%s*$', ""):gsub("^<(.+)>$", "%1")
  return jsString.trim((unwrapped:gsub("[|#].*$", "")))
end

local isExternalUrl = function(target)
  return target:lower():match("^https?://") ~= nil
end

local isImageFile = function(file)
  return file ~= nil and IMAGE_EXTENSIONS[file.extension:lower()] == true
end

---@class NodeImage
---@field url? string
---@field file? TFile

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return NodeImage?
function M.getFirstImageForFile(plugin, file)
  local content, readError = workspace.read(file)
  if not content then
    console.warn("getFirstImageSrcForFile: failed to extract image", readError)
    return nil
  end

  local position = content:find("![", 1, true)
  while position do
    local rest = content:sub(position)
    local markdownTarget = rest:match(MARKDOWN_IMAGE)
    local target = markdownTarget or rest:match(WIKILINK_EMBED)
    target = target and jsString.trim(target)
    if markdownTarget and isExternalUrl(target) then
      return { url = target }
    end
    local imageFile = target
      and metadataCache.getFirstLinkpathDest(
        plugin,
        normalizeLinkTarget(target),
        file.path
      )
    if isImageFile(imageFile) then
      return { file = imageFile }
    end
    position = content:find("![", position + 1, true)
  end
  return nil
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return string?
function M.getFirstImageSrcForFile(plugin, file)
  local image = M.getFirstImageForFile(plugin, file)
  return image and image.url
end

return M
