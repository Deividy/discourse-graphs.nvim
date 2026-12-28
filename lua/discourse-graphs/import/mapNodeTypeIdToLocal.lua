local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local date = require("discourse-graphs.lib.date")
local errors = require("discourse-graphs.lib.errors")
local http = require("discourse-graphs.lib.http")
local importFolderMetadata =
  require("discourse-graphs.import.importFolderMetadata")
local json = require("discourse-graphs.lib.json")
local notice = require("discourse-graphs.lib.notice").notice
local pluginModule = require("discourse-graphs.plugin")
local schemaMatching = require("discourse-graphs.schema.schemaMatching")
local templates = require("discourse-graphs.templates.templates")
local validateNodeType = require("discourse-graphs.nodes.validateNodeType")
local values = require("discourse-graphs.lib.values")

local M = {}

local MAX_TEMPLATE_FILE_NAME_BYTES = 200
local TEMPLATE_CREATED_NOTICE_MS = 4000
local TEMPLATE_SKIPPED_NOTICE_MS = 6000
local UTF8_CHARACTER_PATTERN = "[%z\1-\127\194-\244][\128-\191]*"
local UNRESOLVABLE_TEMPLATE_REASONS = {
  ["Templates folder path is not configured"] = true,
}
local NODE_TYPE_KEYS = {
  "id",
  "name",
  "format",
  "color",
  "tag",
  "template",
  "keyImage",
  "created",
  "modified",
  "authorId",
  "importedFromRid",
}

local parseSchemaLiteralContent = function(literalContent, fallbackName)
  local obj = literalContent
  if type(obj) == "string" then
    obj = vim.json.decode(obj, { luanil = { object = true, array = true } })
  end
  if type(obj) ~= "table" then
    obj = {}
  end
  local src = type(obj.source_data) == "table" and obj.source_data or obj
  local name = values.toNonEmptyString(obj.name)
    or values.toNonEmptyString(obj.label)
    or fallbackName
  local formatFromSchema = validateNodeType.normalizeImportedNodeFormat(
    values.toNonEmptyString(obj.format)
      or values.toNonEmptyString(src.format)
      or ""
  )
  local defaultFormat = string.format(
    "%s - {content}",
    vim.fn.toupper(vim.fn.strcharpart(name, 0, 3))
  )
  local keyImage = src.keyImage
  if keyImage == nil then
    keyImage = obj.keyImage
  end
  return {
    name = name,
    format = values.toNonEmptyString(formatFromSchema)
      or validateNodeType.normalizeImportedNodeFormat(defaultFormat),
    color = values.toNonEmptyString(src.color)
      or values.toNonEmptyString(obj.color),
    tag = values.toNonEmptyString(src.tag) or values.toNonEmptyString(obj.tag),
    template = values.toNonEmptyString(obj.template),
    templateContent = values.toNonEmptyString(obj.template_content),
    keyImage = keyImage,
  }
end

local truncateToUtf8Bytes = function(text, maxBytes)
  local truncated = {}
  local byteLength = 0
  for character in text:gmatch(UTF8_CHARACTER_PATTERN) do
    byteLength = byteLength + #character
    if byteLength > maxBytes then
      break
    end
    table.insert(truncated, character)
  end
  return table.concat(truncated)
end

local createImportedTemplate = function(plugin, newNodeType, parsed)
  local result = templates.createTemplateFile({
    plugin = plugin,
    templateName = newNodeType.template,
    content = parsed.templateContent,
  })
  if result.created then
    notice(
      string.format(
        'Template "%s" created for imported node type "%s".',
        newNodeType.template,
        parsed.name
      ),
      TEMPLATE_CREATED_NOTICE_MS
    )
    return
  end
  if not UNRESOLVABLE_TEMPLATE_REASONS[result.reason] then
    return
  end
  newNodeType.template = nil
  notice(
    string.format(
      'Node type "%s" imported without template: %s.'
        .. " Set templatesFolder in the discourse-graphs config.",
      parsed.name,
      result.reason
    ),
    TEMPLATE_SKIPPED_NOTICE_MS
  )
end

---@param params { nodeTypeName: string, sourceSpaceName: string }
---@return string?
function M.getUntitledTemplateFileName(params)
  local templateName =
    importFolderMetadata.sanitizeFileName(params.nodeTypeName)
  local sourceName =
    importFolderMetadata.sanitizeFileName(params.sourceSpaceName)
  local fileName = templates.getImportedTemplateFileName({
    templateName = templateName,
    sourceName = sourceName,
  })
  local overflowBytes = #fileName - MAX_TEMPLATE_FILE_NAME_BYTES
  if overflowBytes <= 0 then
    return fileName
  end

  local truncatedFileName = templates.getImportedTemplateFileName({
    templateName = truncateToUtf8Bytes(
      templateName,
      #templateName - overflowBytes
    ),
    sourceName = sourceName,
  })
  if #truncatedFileName <= MAX_TEMPLATE_FILE_NAME_BYTES then
    return truncatedFileName
  end
  return nil
end

local addImportedTemplate = function(params, newNodeType, parsed)
  if not parsed.templateContent then
    return
  end
  if not newNodeType.template then
    newNodeType.template = M.getUntitledTemplateFileName({
      nodeTypeName = parsed.name,
      sourceSpaceName = params.sourceSpaceName,
    })
  end
  if newNodeType.template then
    createImportedTemplate(params.plugin, newNodeType, parsed)
    return
  end
  notice(
    string.format(
      'Node type "%s" imported without template:'
        .. " the template file name would be too long.",
      parsed.name
    ),
    TEMPLATE_SKIPPED_NOTICE_MS
  )
end

local fetchSchema = function(params)
  local err, schemaData =
    async.call(http.maybeSingle, params.client, "my_concepts", {
      select = "name, literal_content, author_id",
      space_id = "eq." .. params.sourceSpaceId,
      is_schema = "eq.true",
      source_local_id = "eq." .. params.sourceNodeTypeId,
    })
  if err then
    console.error("Could not get the node type:", err)
  end
  return schemaData
end

local toNodeType = function(params, schemaData, parsed)
  local now = date.now()
  return json.object({
    id = params.sourceNodeTypeId,
    name = parsed.name,
    format = parsed.format,
    color = parsed.color,
    tag = parsed.tag,
    template = parsed.template,
    keyImage = parsed.keyImage,
    created = now,
    modified = now,
    authorId = schemaData.author_id,
    importedFromRid = schemaMatching.buildSchemaRid({
      spaceUri = params.sourceSpaceUri,
      localId = params.sourceNodeTypeId,
    }),
  }, NODE_TYPE_KEYS)
end

---@param params { plugin: DiscourseGraphPlugin, client: DGSupabaseClient, sourceSpaceId: integer, sourceSpaceUri: string, sourceSpaceName: string, sourceNodeTypeId: string }
---@return string
function M.mapNodeTypeIdToLocal(params)
  local plugin = params.plugin
  local schemaData = fetchSchema(params)
  if not schemaData or not values.toNonEmptyString(schemaData.name) then
    return params.sourceNodeTypeId
  end
  local localMatch = schemaMatching.findLocalNodeTypeMatch({
    localNodeTypes = plugin.settings.nodeTypes,
    id = params.sourceNodeTypeId,
    name = schemaData.name,
  })
  if localMatch then
    return localMatch.id
  end

  local parsed =
    parseSchemaLiteralContent(schemaData.literal_content, schemaData.name)
  local newNodeType = toNodeType(params, schemaData, parsed)
  addImportedTemplate(params, newNodeType, parsed)
  errors.raiseIf(pluginModule.saveSettings(plugin, function(settings)
    table.insert(settings.nodeTypes, newNodeType)
  end).error)
  return newNodeType.id
end

return M
