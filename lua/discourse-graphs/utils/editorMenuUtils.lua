local ModifyNodeModal = require("discourse-graphs.components.ModifyNodeModal")
local createDiscourseNode =
  require("discourse-graphs.utils.createNode").createDiscourseNode
local editorUtils = require("discourse-graphs.utils.editor")
local errors = require("discourse-graphs.utils.errors")
local fileManager = require("discourse-graphs.utils.fileManager")
local internalLinkParsing =
  require("discourse-graphs.utils.internalLinkParsing")
local maskNonProse = require("discourse-graphs.utils.maskNonProse").maskNonProse
local metadataCache = require("discourse-graphs.utils.metadataCache")
local workspace = require("discourse-graphs.utils.workspace")

local notice = require("discourse-graphs.utils.notice").notice

local M = {}

local IMAGE_EXTENSIONS = {
  png = true,
  jpg = true,
  jpeg = true,
  gif = true,
  svg = true,
  bmp = true,
  webp = true,
  avif = true,
  tif = true,
  tiff = true,
}
local MARKDOWN_EXTENSION = "md"
local EMBEDS = { "()!%[%[([^%[%]]+)%]%]()", "()!%b[]%(([^()]+)%)()" }

---@class ConvertImageToNodeParams
---@field plugin DiscourseGraphPlugin
---@field imageFile TFile
---@field initialNodeType? DiscourseNode
---@field disableExistingNodeSearch? boolean

---@class ImageEmbed
---@field link string
---@field line integer
---@field from integer
---@field to integer

local decodeEmbedLink = function(link)
  local unwrapped = link:match("^<(.*)>$") or link:match("^[^|]*")
  return internalLinkParsing.decodeURIComponent(unwrapped)
end

local findEmbeds = function(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local embeds = {}
  for number, lineText in ipairs(maskNonProse(lines)) do
    local onLine = {}
    for _, embed in ipairs(EMBEDS) do
      for from, link, to in lineText:gmatch(embed) do
        table.insert(onLine, {
          link = decodeEmbedLink(link),
          line = number - 1,
          from = from - 1,
          to = to - 1,
        })
      end
    end
    table.sort(onLine, function(left, right)
      return left.from < right.from
    end)
    vim.list_extend(embeds, onLine)
  end
  return embeds
end

local replaceImageEmbedInEditor = function(plugin, imageFile, targetFile)
  local bufnr = vim.api.nvim_get_current_buf()
  local activeFile = workspace.getActiveFile(plugin, bufnr)
  if not activeFile or activeFile.extension ~= MARKDOWN_EXTENSION then
    return
  end

  for _, embed in ipairs(findEmbeds(bufnr)) do
    local resolved =
      metadataCache.getFirstLinkpathDest(plugin, embed.link, activeFile.path)
    if resolved and resolved.path == imageFile.path then
      local linkText =
        fileManager.fileToLinktext(plugin, targetFile, activeFile.path)
      editorUtils.replaceRange(
        editorUtils.getActiveEditor(),
        string.format("[[%s]]", linkText),
        { line = embed.line, ch = embed.from },
        { line = embed.line, ch = embed.to }
      )
      return
    end
  end
end

---@param file TFile
---@return boolean
function M.isImageFile(file)
  return IMAGE_EXTENSIONS[file.extension:lower()] == true
end

---@param params ConvertImageToNodeParams
function M.openConvertImageToNodeModal(params)
  local plugin, imageFile = params.plugin, params.imageFile
  ModifyNodeModal.open({
    nodeTypes = plugin.settings.nodeTypes,
    plugin = plugin,
    initialTitle = "",
    initialNodeType = params.initialNodeType,
    disableExistingNodeSearch = params.disableExistingNodeSearch == true,
    onSubmit = function(submitted)
      local targetFile = submitted.selectedExistingNode
        or createDiscourseNode({
          plugin = plugin,
          nodeType = submitted.nodeType,
          text = submitted.title,
        })

      if not targetFile then
        return
      end

      local imageLink =
        fileManager.fileToLinktext(plugin, imageFile, targetFile.path)
      local result =
        workspace.append(targetFile, string.format("\n![[%s]]\n", imageLink))
      if result.outcome ~= "written" then
        local message = string.format("Could not write %s", targetFile.path)
        error(result.error or errors.new("unreadable", message), 0)
      end
      replaceImageEmbedInEditor(plugin, imageFile, targetFile)
    end,
  })
end

---@param params { plugin: DiscourseGraphPlugin, editor: Editor, file?: TFile }
function M.convertImageEmbedAtCursor(params)
  local plugin, editor, file = params.plugin, params.editor, params.file
  if not file then
    return
  end
  local cursor = editorUtils.getCursor(editor)
  for _, embed in ipairs(findEmbeds(editor.bufnr)) do
    local isUnderCursor = embed.line == cursor.line
      and embed.from <= cursor.ch
      and cursor.ch < embed.to
    local imageFile = isUnderCursor
      and metadataCache.getFirstLinkpathDest(plugin, embed.link, file.path)
    if imageFile and M.isImageFile(imageFile) then
      M.openConvertImageToNodeModal({ plugin = plugin, imageFile = imageFile })
      return
    end
  end
  notice("There is no image under the cursor")
end

return M
