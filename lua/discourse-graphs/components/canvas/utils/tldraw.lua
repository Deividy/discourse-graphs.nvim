local canvasFileSync =
  require("discourse-graphs.components.canvas.utils.canvasFileSync")
local constants = require("discourse-graphs.constants")
local errors = require("discourse-graphs.utils.errors")
local fileUtils = require("discourse-graphs.utils.file")
local json = require("discourse-graphs.utils.json")
local notice = require("discourse-graphs.utils.notice").notice
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local TLDRAW_FILE_FORMAT_VERSION = 1
local SCHEMA_VERSION = 2
local JSON_GAP = "\t"
local UUID_BYTES = 16
local UUID_VERSION_BYTE = 7
local UUID_VARIANT_BYTE = 9
local MAX_UNREADABLE_SAVE_RETRIES = 3
local MAX_DIVERGED_SAVE_RETRIES = 3
local CANVAS_FILENAME_DATE_FORMAT = "%Y-%m-%d-%H%M"

local DEFAULT_SEQUENCES = {
  { "com.tldraw.store", 4 },
  { "com.tldraw.asset", 1 },
  { "com.tldraw.camera", 1 },
  { "com.tldraw.document", 2 },
  { "com.tldraw.instance", 25 },
  { "com.tldraw.instance_page_state", 5 },
  { "com.tldraw.page", 1 },
  { "com.tldraw.instance_presence", 6 },
  { "com.tldraw.pointer", 1 },
  { "com.tldraw.shape", 4 },
  { "com.tldraw.asset.bookmark", 2 },
  { "com.tldraw.asset.image", 5 },
  { "com.tldraw.asset.video", 5 },
  { "com.tldraw.shape.arrow", 6 },
  { "com.tldraw.shape.bookmark", 2 },
  { "com.tldraw.shape.draw", 2 },
  { "com.tldraw.shape.embed", 4 },
  { "com.tldraw.shape.frame", 1 },
  { "com.tldraw.shape.geo", 10 },
  { "com.tldraw.shape.group", 0 },
  { "com.tldraw.shape.highlight", 1 },
  { "com.tldraw.shape.image", 5 },
  { "com.tldraw.shape.line", 5 },
  { "com.tldraw.shape.note", 9 },
  { "com.tldraw.shape.text", 3 },
  { "com.tldraw.shape.video", 4 },
  { "com.tldraw.binding.arrow", 1 },
}

M.NOT_A_CANVAS_MESSAGE = "This file is not a Discourse Graph canvas"
M.INVALID_CANVAS_DATA_MESSAGE =
  "Canvas file contains invalid data; your latest changes were not saved."

---@class TldrawFile
---@field tldrawFileFormatVersion integer
---@field schema table
---@field records table[]

---@class CanvasUpdateParams
---@field file TFile
---@field update fun(data: TLData, content: string): string|boolean|nil, DgError?

M.hasCanvasBlock = canvasFileSync.hasCanvasBlock
M.parseCanvasFileState = canvasFileSync.parseCanvasFileState

---@return string
function M.randomUUID()
  local bytes = { vim.uv.random(UUID_BYTES):byte(1, UUID_BYTES) }
  bytes[UUID_VERSION_BYTE] =
    bit.bor(bit.band(bytes[UUID_VERSION_BYTE], 0x0f), 0x40)
  bytes[UUID_VARIANT_BYTE] =
    bit.bor(bit.band(bytes[UUID_VARIANT_BYTE], 0x3f), 0x80)
  local hex = table.concat(vim.tbl_map(function(byte)
    return string.format("%02x", byte)
  end, bytes))
  return string.format(
    "%s-%s-%s-%s-%s",
    hex:sub(1, 8),
    hex:sub(9, 12),
    hex:sub(13, 16),
    hex:sub(17, 20),
    hex:sub(21, 32)
  )
end

local makeDefaultSchema = function()
  local sequences = json.object({})
  for _, sequence in ipairs(DEFAULT_SEQUENCES) do
    sequences[sequence[1]] = sequence[2]
  end
  return json.object(
    { schemaVersion = SCHEMA_VERSION, sequences = sequences },
    { "schemaVersion", "sequences" }
  )
end

---@return TldrawFile
function M.createRawTldrawFile()
  return json.object({
    tldrawFileFormatVersion = TLDRAW_FILE_FORMAT_VERSION,
    schema = makeDefaultSchema(),
    records = {},
  }, { "tldrawFileFormatVersion", "schema", "records" })
end

---@param pluginVersion string
---@param uuid? string
---@return TldrawPluginMetaData
function M.getTLMetaTemplate(pluginVersion, uuid)
  return json.object({
    uuid = uuid or M.randomUUID(),
    ["plugin-version"] = pluginVersion,
    ["tldraw-version"] = constants.TLDRAW_VERSION,
  }, { "uuid", "plugin-version", "tldraw-version" })
end

---@param params { pluginVersion: string, tldrawFile: TldrawFile, uuid: string }
---@return TLData
function M.getTLDataTemplate(params)
  return json.object({
    meta = M.getTLMetaTemplate(params.pluginVersion, params.uuid),
    raw = params.tldrawFile,
  }, { "meta", "raw" })
end

---@param data string
---@param tags? string[]
---@return string
function M.frontmatterTemplate(data, tags)
  tags = tags or {}
  local str = "---\n"
  str = str .. string.format("%s\n", data)
  if #tags > 0 then
    local quoted = vim.tbl_map(json.encode, tags)
    str = str .. string.format("tags: [%s]\n", table.concat(quoted, ", "))
  end
  str = str .. "---\n"
  return str
end

---@param data TLData
---@return string
function M.codeBlockTemplate(data)
  local str = string.format("```json %s", constants.TLDATA_DELIMITER_START)
  str = str .. "\n"
  str = str .. string.format("%s\n", json.encode(data, JSON_GAP))
  str = str .. string.format("%s\n", constants.TLDATA_DELIMITER_END)
  str = str .. "```"
  return str
end

---@param frontmatter string
---@param codeblock string
---@return string
function M.tlFileTemplate(frontmatter, codeblock)
  return string.format("%s\n\n%s", frontmatter, codeblock)
end

---@param pluginVersion string
---@param tags? string[]
---@return string
function M.createEmptyTldrawContent(pluginVersion, tags)
  local tlData = M.getTLDataTemplate({
    pluginVersion = pluginVersion,
    tldrawFile = M.createRawTldrawFile(),
    uuid = M.randomUUID(),
  })
  local frontmatter = M.frontmatterTemplate(
    string.format("%s: true", constants.FRONTMATTER_KEY),
    tags
  )
  return M.tlFileTemplate(frontmatter, M.codeBlockTemplate(tlData))
end

---@param plugin DiscourseGraphPlugin
---@return TFile?
function M.createCanvas(plugin)
  local filename =
    string.format("Canvas-%s", os.date(CANVAS_FILENAME_DATE_FORMAT))
  local folderpath = plugin.settings.canvasFolderPath

  local _, folderError = fileUtils.checkAndCreateFolder(plugin, folderpath)
  if folderError then
    notice(errors.message(folderError))
    return nil
  end
  local fname = fileUtils.getNewUniqueFilepath({
    plugin = plugin,
    filename = filename .. ".md",
    folderpath = folderpath,
  })

  local content = M.createEmptyTldrawContent(constants.FORMAT_VERSION)
  local file, createError = workspace.create(plugin, fname, content)
  if not file then
    notice(errors.message(createError))
    return nil
  end

  vim.cmd.edit(vim.fn.fnameescape(file.absolutePath))
  require("discourse-graphs.components.canvas.TldrawView").setViewState({
    plugin = plugin,
    file = file,
    type = constants.VIEW_TYPE_TLDRAW_DG_PREVIEW,
  })
  return file
end

---@param currentContent string
---@param stringifiedData string
---@return string
function M.getUpdatedMdContent(currentContent, stringifiedData)
  local block = canvasFileSync.findCanvasBlock(currentContent)
  if not block then
    return currentContent
  end
  return table.concat({
    currentContent:sub(1, block.textFirst - 1),
    "\n",
    stringifiedData,
    "\n",
    currentContent:sub(block.textLast + 1),
  })
end

---@param data TLData
---@return string
function M.stringifyData(data)
  return json.encode(data, JSON_GAP)
end

local getStoredUuid = function(data)
  local uuid = json.isObject(data.meta) and data.meta.uuid or nil
  return type(uuid) == "string" and uuid ~= "" and uuid or nil
end

local applyUpdate = function(data, content, update)
  local markdown, updateError = update(data, content)
  if updateError then
    return nil, updateError
  end
  if markdown == false then
    return nil, nil
  end
  data.meta = M.getTLMetaTemplate(constants.FORMAT_VERSION, getStoredUuid(data))
  local nextContent = type(markdown) == "string" and markdown or content
  return M.getUpdatedMdContent(nextContent, M.stringifyData(data)), nil
end

local processCanvasFile = function(params)
  local isUnreadable = false
  local result = workspace.process(params.file, function(content)
    if not canvasFileSync.hasCanvasBlock(content) then
      return nil, nil
    end
    local onDisk = canvasFileSync.parseCanvasFileState(content)
    if not onDisk then
      isUnreadable = true
      return nil, nil
    end
    return applyUpdate(onDisk.data, content, params.update)
  end)
  return result, isUnreadable
end

---@param params CanvasUpdateParams
---@return WriteResult
function M.updateCanvasFile(params)
  local unreadableRetries, divergedRetries = 0, 0
  while true do
    local result, isUnreadable = processCanvasFile(params)
    local isDiverged = result.outcome == "diverged"
    if not isUnreadable and not isDiverged then
      return result
    end

    unreadableRetries = unreadableRetries + (isUnreadable and 1 or 0)
    divergedRetries = divergedRetries + (isDiverged and 1 or 0)
    if unreadableRetries > MAX_UNREADABLE_SAVE_RETRIES then
      return {
        outcome = "unreadable",
        error = errors.new("unreadable", M.INVALID_CANVAS_DATA_MESSAGE),
      }
    end
    if divergedRetries > MAX_DIVERGED_SAVE_RETRIES then
      return result
    end
    vim.wait(constants.DEFAULT_SAVE_DELAY)
  end
end

return M
