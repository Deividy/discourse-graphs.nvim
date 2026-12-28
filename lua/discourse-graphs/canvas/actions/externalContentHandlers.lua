local canvasOperations =
  require("discourse-graphs.canvas.document.canvasOperations")
local discourseNodeShapeUtils =
  require("discourse-graphs.canvas.shapes.discourseNodeShapeUtils")
local notice = require("discourse-graphs.lib.notice").notice
local textShapeLink = require("discourse-graphs.canvas.shapes.textShapeLink")
local typeUtils = require("discourse-graphs.schema.typeUtils")

local M = {}

local MARKDOWN_SUFFIX = ".md"
local NOT_A_NODE_MESSAGE = "Only discourse nodes can be dropped on the canvas."
local UNSUPPORTED_LINK_MESSAGE = "This link cannot be added to the canvas."

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return boolean
function M.isDiscourseNodeFile(plugin, file)
  if not vim.endswith(file.path, MARKDOWN_SUFFIX) then
    return false
  end
  local nodeTypeId = discourseNodeShapeUtils.getNodeTypeIdFromFrontmatter(
    discourseNodeShapeUtils.getFrontmatterForFile(plugin, file)
  )
  return nodeTypeId ~= nil
    and typeUtils.getNodeTypeById(plugin, nodeTypeId) ~= nil
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, file: TFile }
---@return WriteResult?
function M.dropFile(params)
  if not M.isDiscourseNodeFile(params.plugin, params.file) then
    notice(NOT_A_NODE_MESSAGE)
    return nil
  end
  return canvasOperations.addDiscourseNodeShape({
    plugin = params.plugin,
    canvasFile = params.canvasFile,
    nodeFile = params.file,
  })
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, url: string }
---@return WriteResult?
function M.handleExternalUrlContent(params)
  local plugin, url = params.plugin, params.url
  if url == "" or not textShapeLink.isAllowedTextLinkUrl(url) then
    notice(UNSUPPORTED_LINK_MESSAGE)
    return nil
  end
  return canvasOperations.addBookmarkShape({
    plugin = plugin,
    canvasFile = params.canvasFile,
    url = url,
  })
end

return M
