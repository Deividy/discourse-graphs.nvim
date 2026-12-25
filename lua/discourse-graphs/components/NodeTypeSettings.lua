local console = require("discourse-graphs.utils.console")
local date = require("discourse-graphs.utils.date")
local errors = require("discourse-graphs.utils.errors")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local GeneralSettings = require("discourse-graphs.components.GeneralSettings")
local ImportedSchemaMeta =
  require("discourse-graphs.components.ImportedSchemaMeta")
local jsString = require("discourse-graphs.utils.jsString")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local scratchView = require("discourse-graphs.components.scratchView")
local TemplateImportPanel =
  require("discourse-graphs.components.TemplateImportPanel")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local validateNodeType = require("discourse-graphs.utils.validateNodeType")

local M = {}

local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local NEW_NODE_TYPE_COLOR = "#808080"
local NEW_NODE_TYPE_KEYS =
  { "id", "name", "format", "template", "tag", "color", "created", "modified" }
local CHAR_PATTERN = "^.[\128-\191]*"
local COLOR_PATTERN = "^#%x%x%x%x%x%x$"
local CONTENT_PLACEHOLDER = "{content}"
local TAG_PLACEHOLDER = "Enter tag (e.g., %s-candidate)"
local DEFAULT_TAG_PLACEHOLDER = "Enter tag (e.g., clm-candidate)"
local MIN_PREFIX_LENGTH = 3
local EMPTY_COLOR = "#000000"
local NAME_WIDTH = 28
local EXPANDED_MARK = "▾"
local COLLAPSED_MARK = "▸"
local CHECKED_MARK = "[x]"
local UNCHECKED_MARK = "[ ]"
local NO_TEMPLATE_LABEL = "No template"
local IMPORT_TEMPLATE_LABEL = "Import template from groups..."
local TEMPLATE_NOT_CONFIGURED_LABEL = "Template folder not configured"
local MILLISECONDS_PER_DAY = 1000 * 60 * 60 * 24
local DAYS_PER_WEEK = 7
local DAYS_PER_MONTH = 30
local WEEKS_SHOWN_AS_WEEKS = 5

---@class NodeTypeFieldConfig
---@field key string
---@field label string
---@field description string
---@field type "text" | "select" | "color" | "boolean" | "folder"
---@field required? boolean
---@field placeholder? string
---@field validate? fun(value: string, nodeType: DiscourseNode, existingNodes: DiscourseNode[]): ValidationResult

---@class NodeTypeEditing
---@field nodeType DiscourseNode
---@field errors table<string, string>
---@field savedAs? string

local validateTag = function(value)
  if jsString.trim(value) == "" then
    return { isValid = true }
  end
  if jsString.collapseWhitespace(value):find(" ", 1, true) then
    return { isValid = false, error = "Tag cannot contain spaces" }
  end
  local invalidAt = value:find("[^a-zA-Z0-9%-]")
  local invalidChar = invalidAt and value:match(CHAR_PATTERN, invalidAt)
  if invalidChar then
    return {
      isValid = false,
      error = string.format(
        "Tag contains invalid character: %s. "
          .. "Tags can only contain letters, numbers, and dashes.",
        invalidChar
      ),
    }
  end
  return { isValid = true }
end

---@type NodeTypeFieldConfig[]
M.FIELD_CONFIG_ARRAY = {
  {
    key = "name",
    label = "Name",
    description = "The name of this node type",
    required = true,
    type = "text",
    validate = function(value, nodeType, existingNodes)
      return validateNodeType.validateNodeName({
        name = value,
        currentNode = nodeType,
        allNodes = existingNodes,
      })
    end,
    placeholder = "Name",
  },
  {
    key = "format",
    label = "Format",
    description = "The format pattern for this node type "
      .. "(e.g., CLM - {content})",
    required = true,
    type = "text",
    validate = function(value, nodeType, existingNodes)
      return validateNodeType.validateNodeFormat({
        format = value,
        currentNode = nodeType,
        allNodes = existingNodes,
      })
    end,
    placeholder = "Format (e.g., CLM - {content})",
  },
  {
    key = "description",
    label = "Description",
    description = "A brief description of what this node type represents",
    type = "text",
    placeholder = "Enter a description",
  },
  {
    key = "template",
    label = "Template",
    description = "The template to use for this node type",
    type = "select",
  },
  {
    key = "color",
    label = "Color",
    description = "The color to use for this node type",
    type = "color",
  },
  {
    key = "tag",
    label = "Node tag",
    description = "Tags that signal a line is a node candidate",
    type = "text",
    validate = validateTag,
  },
  {
    key = "keyImage",
    label = "Key image (first image from file)",
    description = "When enabled, canvas nodes of this type will show the "
      .. "first image from the linked file",
    type = "boolean",
  },
  {
    key = "folderPath",
    label = "Folder path",
    description = "Folder where new nodes of this type will be created. "
      .. "Leave empty to use the default discourse nodes folder path from "
      .. "general settings.",
    type = "folder",
    placeholder = "Example: folder 1/folder",
  },
}

---@param format string?
---@param nodeName? string
---@return string
function M.generateTagPlaceholder(format, nodeName)
  if not format or format == "" then
    return DEFAULT_TAG_PLACEHOLDER
  end
  local prefix, rest = format:match("^(%a+)%s*%-%s*(.*)$")
  local hasPrefix = prefix and vim.startswith(rest:lower(), CONTENT_PLACEHOLDER)
  if hasPrefix then
    return string.format(TAG_PLACEHOLDER, prefix:lower())
  end
  if nodeName and vim.fn.strchars(nodeName) >= MIN_PREFIX_LENGTH then
    return string.format(
      TAG_PLACEHOLDER,
      jsString.toLowerCase(vim.fn.strcharpart(nodeName, 0, MIN_PREFIX_LENGTH))
    )
  end
  return DEFAULT_TAG_PLACEHOLDER
end

---@param timestamp? integer
---@return string
function M.formatRelativeTime(timestamp)
  if not timestamp or timestamp == 0 then
    return "unknown"
  end
  local diffDays =
    math.max(0, math.floor((date.now() - timestamp) / MILLISECONDS_PER_DAY))
  if diffDays == 0 then
    return "today"
  end
  if diffDays == 1 then
    return "1 day ago"
  end
  if diffDays < DAYS_PER_WEEK then
    return string.format("%d days ago", diffDays)
  end
  local diffWeeks = math.floor(diffDays / DAYS_PER_WEEK)
  if diffWeeks == 1 then
    return "1 week ago"
  end
  if diffWeeks < WEEKS_SHOWN_AS_WEEKS then
    return string.format("%d weeks ago", diffWeeks)
  end
  local diffMonths = math.floor(diffDays / DAYS_PER_MONTH)
  if diffMonths <= 1 then
    return "1 month ago"
  end
  return string.format("%d months ago", diffMonths)
end

---@param nodeType DiscourseNode
---@param nodeTypes DiscourseNode[]
---@return table<string, string>
function M.validateNodeType(nodeType, nodeTypes)
  local errorsByField = {}
  for _, fieldConfig in ipairs(M.FIELD_CONFIG_ARRAY) do
    local value = nodeType[fieldConfig.key] or ""
    local isBlank = fieldConfig.required and jsString.trim(value) == ""
    if isBlank then
      errorsByField[fieldConfig.key] =
        string.format("%s is required", fieldConfig.label)
    elseif fieldConfig.validate and value ~= "" then
      local result = fieldConfig.validate(value, nodeType, nodeTypes)
      if not result.isValid then
        errorsByField[fieldConfig.key] = result.error
          or string.format("Invalid %s", fieldConfig.label:lower())
      end
    end
  end
  return errorsByField
end

local findById = function(nodeTypes, id)
  for index, nodeType in ipairs(nodeTypes) do
    if nodeType.id == id then
      return nodeType, index
    end
  end
  return nil, nil
end

local startEditing = function(context, nodeType)
  context.tab.editing = {
    nodeType = json.copy(nodeType),
    errors = {},
    savedAs = json.encode(nodeType),
  }
end

---@return NodeTypeEditing?
local getEditing = function(context)
  local editing = context.tab.editing
  if not editing then
    return nil
  end
  local saved = findById(context.plugin.settings.nodeTypes, editing.nodeType.id)
  local savedAs = saved and json.encode(saved) or nil
  if savedAs == editing.savedAs then
    return editing
  end
  context.tab.editing = nil
  if saved then
    startEditing(context, saved)
  end
  return context.tab.editing
end

local isEditing = function(context, nodeType)
  local editing = getEditing(context)
  return editing ~= nil and editing.nodeType.id == nodeType.id
end

local saveSettings = function(context)
  local editing = getEditing(context)
  if not editing then
    return
  end
  local settings = context.plugin.settings
  editing.errors = M.validateNodeType(editing.nodeType, settings.nodeTypes)
  if next(editing.errors) then
    context.refresh()
    return
  end

  local updatedNodeTypes = vim.list_slice(settings.nodeTypes)
  local _, index = findById(updatedNodeTypes, editing.nodeType.id)
  updatedNodeTypes[index or #updatedNodeTypes + 1] = json.copy(editing.nodeType)
  settings.nodeTypes = updatedNodeTypes
  editing.savedAs = json.encode(editing.nodeType)
  context.save()
end

local handleNodeTypeChange = function(context, nodeType, field, value)
  if not isEditing(context, nodeType) then
    return
  end
  local edited = getEditing(context).nodeType
  edited[field] = value
  edited.modified = date.now()
end

local getTemplateConfig = function(plugin)
  local templates = lazyRequire.optional("utils.templates")
  if not templates then
    return { isEnabled = false, folderPath = "" }, {}
  end
  return templates.getTemplatePluginInfo(plugin),
    templates.getTemplateFiles(plugin)
end

local isTemplateConfigured = function(templateConfig)
  return templateConfig.isEnabled and templateConfig.folderPath ~= ""
end

local isReadOnly = function(nodeType)
  return typeUtils.getImportInfo(nodeType.importedFromRid).isImported
end

local getReadOnlyTitle = function(context, nodeType)
  return string.format(
    "[Read only] Imported from %s",
    typeUtils.getAndFormatImportSource(
      nodeType.importedFromRid or "",
      context.plugin.settings.spaceNames
    )
  )
end

local createTemplateFrom = function(context, candidate)
  local templates = lazyRequire.need("utils.templates", IMPORT_TEMPLATE_LABEL)
  local isDone, result = pcall(templates.createTemplateFileWithUniqueName, {
    plugin = context.plugin,
    templateName = candidate.templateName,
    sourceName = candidate.spaceName,
    content = candidate.templateContent,
  })
  if not isDone then
    console.error("Error importing shared template:", result)
    return nil, errors.message(result)
  end
  if not result.created then
    return nil, result.reason
  end
  return result.templateName, nil
end

local importSelectedTemplate = function(context, nodeType, candidate, panel)
  if not isEditing(context, nodeType) then
    return
  end
  local templateName, reason = createTemplateFrom(context, candidate)
  if not templateName then
    notice(string.format("Template import failed: %s", reason), ERROR_NOTICE_MS)
    return
  end
  handleNodeTypeChange(context, nodeType, "template", templateName)
  saveSettings(context)
  panel.close()
  notice(
    string.format('Imported and selected "%s.md"', templateName),
    INFO_NOTICE_MS
  )
end

local filterNewCandidates = function(plugin, candidates)
  local templates = lazyRequire.need("utils.templates", IMPORT_TEMPLATE_LABEL)
  local existingTemplateNames = {}
  for _, templateFileName in ipairs(templates.getTemplateFiles(plugin)) do
    existingTemplateNames[jsString.toLowerCase(templateFileName)] = true
  end
  return vim.tbl_filter(function(candidate)
    local importedTemplateName = templates.getImportedTemplateFileName({
      templateName = candidate.templateName,
      sourceName = candidate.spaceName,
    })
    return not existingTemplateNames[jsString.toLowerCase(importedTemplateName)]
  end, candidates)
end

local openTemplateImportPanel = function(context, nodeType, templateConfig)
  if not isTemplateConfigured(templateConfig) then
    notice("Set templatesFolder in the discourse-graphs config first.")
    return
  end
  if jsString.trim(nodeType.name) == "" then
    notice("Name this node type before importing shared templates.")
    return
  end
  if context.plugin.settings.syncModeEnabled ~= true then
    notice("Enable sync mode before importing shared templates.")
    return
  end

  local templateImport =
    lazyRequire.need("utils.templateImport", IMPORT_TEMPLATE_LABEL)
  local panel
  panel = TemplateImportPanel.open({
    nodeTypeName = nodeType.name,
    templateFolderPath = templateConfig.folderPath,
    formatRelativeTime = M.formatRelativeTime,
    onImport = function(candidate)
      importSelectedTemplate(context, nodeType, candidate, panel)
    end,
  })
  templateImport.fetchTemplateImportCandidates({
    plugin = context.plugin,
    nodeTypeName = nodeType.name,
  }, function(err, candidates)
    if err then
      local message = errors.message(err)
      panel.setError(message)
      notice(
        string.format("Failed to load shared templates: %s", message),
        ERROR_NOTICE_MS
      )
      return
    end
    panel.setCandidates(filterNewCandidates(context.plugin, candidates or {}))
  end)
end

local editTemplate = function(context, nodeType)
  local templateConfig, templateFiles = getTemplateConfig(context.plugin)
  if not isTemplateConfigured(templateConfig) then
    return
  end

  local options = { { label = NO_TEMPLATE_LABEL, value = "" } }
  for _, templateFile in ipairs(templateFiles) do
    table.insert(options, { label = templateFile, value = templateFile })
  end
  table.insert(options, { label = IMPORT_TEMPLATE_LABEL, isImport = true })

  picker.select(options, {
    prompt = "Template",
    formatItem = function(option)
      return option.label
    end,
  }, function(option)
    if not option then
      return
    end
    if option.isImport then
      openTemplateImportPanel(context, nodeType, templateConfig)
      return
    end
    handleNodeTypeChange(context, nodeType, "template", option.value)
    saveSettings(context)
  end)
end

local getPlaceholder = function(fieldConfig, nodeType)
  if fieldConfig.key == "tag" and nodeType.format ~= "" then
    return M.generateTagPlaceholder(nodeType.format, nodeType.name)
  end
  return fieldConfig.placeholder or fieldConfig.label
end

local editText = function(context, nodeType, fieldConfig, onDone)
  local value = nodeType[fieldConfig.key] or ""
  picker.input({
    prompt = string.format("%s: ", getPlaceholder(fieldConfig, nodeType)),
    default = value,
  }, function(text)
    if text == nil then
      return
    end
    if text ~= value then
      handleNodeTypeChange(context, nodeType, fieldConfig.key, text)
    end
    saveSettings(context)
    if onDone then
      onDone()
    end
  end)
end

local editFolder = function(context, nodeType, fieldConfig)
  local value = nodeType[fieldConfig.key] or ""
  GeneralSettings.askFolder({
    plugin = context.plugin,
    prompt = string.format("%s: ", fieldConfig.label),
    value = value,
  }, function(text)
    if text ~= nil and text ~= value then
      handleNodeTypeChange(context, nodeType, fieldConfig.key, text)
      saveSettings(context)
    end
  end)
end

local editColor
editColor = function(context, nodeType, fieldConfig, draft)
  local value = nodeType[fieldConfig.key] or ""
  picker.input({
    prompt = string.format("%s: ", fieldConfig.label),
    default = draft or (value ~= "" and value or EMPTY_COLOR),
  }, function(text)
    if text == nil then
      return
    end
    local color = vim.trim(text):lower()
    if not color:match(COLOR_PATTERN) then
      editColor(context, nodeType, fieldConfig, text)
      return
    end
    if color ~= value:lower() then
      handleNodeTypeChange(context, nodeType, fieldConfig.key, color)
      saveSettings(context)
    end
  end)
end

local EDITORS = {
  text = editText,
  color = editColor,
  folder = editFolder,
  select = editTemplate,
  boolean = function(context, nodeType, fieldConfig)
    local isEnabled = nodeType[fieldConfig.key] == true
    handleNodeTypeChange(context, nodeType, fieldConfig.key, not isEnabled)
    saveSettings(context)
  end,
}

local formatTemplate = function(context, value)
  local templateConfig = getTemplateConfig(context.plugin)
  if not isTemplateConfigured(templateConfig) then
    return TEMPLATE_NOT_CONFIGURED_LABEL
  end
  return value ~= nil and value ~= "" and value or NO_TEMPLATE_LABEL
end

local FORMATTERS = {
  text = function(_, value)
    return value or ""
  end,
  folder = function(_, value)
    return value or ""
  end,
  color = function(_, value)
    local color = value ~= nil and value ~= "" and value or EMPTY_COLOR
    return string.format("%s %s", scratchView.SWATCH, color)
  end,
  select = formatTemplate,
  boolean = function(_, value)
    return value == true and CHECKED_MARK or UNCHECKED_MARK
  end,
}

local confirmDeleteNodeType = function(context, nodeType)
  if isReadOnly(nodeType) then
    return
  end
  picker.confirm({
    title = "Delete node type",
    message = string.format(
      'Are you sure you want to delete the node type "%s"?',
      nodeType.name
    ),
  }, function()
    local isUsed = vim
      .iter(context.plugin.settings.discourseRelations)
      :any(function(relation)
        return relation.sourceId == nodeType.id
          or relation.destinationId == nodeType.id
      end)
    if isUsed then
      notice(
        "Cannot delete this node type as it is used in one or more relations."
      )
      return
    end
    local settings = context.plugin.settings
    settings.nodeTypes = vim.tbl_filter(function(candidate)
      return candidate.id ~= nodeType.id
    end, settings.nodeTypes)
    context.tab.editing = nil
    context.save()
    notice("Node type deleted successfully")
  end)
end

local addField = function(rows, context, editing, fieldConfig)
  local nodeType = editing.nodeType
  local data = {
    delete = function()
      confirmDeleteNodeType(context, nodeType)
    end,
    activate = function()
      if not isReadOnly(nodeType) then
        EDITORS[fieldConfig.type](context, nodeType, fieldConfig)
      end
    end,
  }
  local value = nodeType[fieldConfig.key]
  local text = scratchView.formatField({
    label = fieldConfig.label,
    value = FORMATTERS[fieldConfig.type](context, value),
    indent = 6,
  })
  local isColor = fieldConfig.type == "color"
  table.insert(rows, {
    text = text,
    marks = isColor and scratchView.markSwatch(text, value or EMPTY_COLOR)
      or nil,
    data = data,
  })
  scratchView.addText(rows, fieldConfig.description, {
    indent = 10,
    highlight = scratchView.HIGHLIGHTS.muted,
    data = data,
  })
  if editing.errors[fieldConfig.key] then
    scratchView.addText(rows, editing.errors[fieldConfig.key], {
      indent = 10,
      highlight = scratchView.HIGHLIGHTS.error,
      data = data,
    })
  end
end

local addBaseView = function(rows, context, nodeType)
  if not findById(context.plugin.settings.nodeTypes, nodeType.id) then
    return
  end
  local data = {
    activate = function()
      lazyRequire
        .need("utils.baseForNodeType")
        .createBaseForNodeType(context.plugin, nodeType)
    end,
  }
  table.insert(rows, {
    text = scratchView.formatField({
      label = "Base view",
      value = "<Create new Base view>",
      indent = 6,
    }),
    data = data,
  })
  scratchView.addText(
    rows,
    "Create a new Base view filtered to this node type",
    { indent = 10, highlight = scratchView.HIGHLIGHTS.muted, data = data }
  )
end

local addEditForm = function(rows, context, editing)
  local nodeType = editing.nodeType
  table.insert(rows, {
    text = "      " .. (isReadOnly(nodeType) and getReadOnlyTitle(
      context,
      nodeType
    ) or "Edit node type"),
    highlight = scratchView.HIGHLIGHTS.heading,
  })
  for _, fieldConfig in ipairs(M.FIELD_CONFIG_ARRAY) do
    addField(rows, context, editing, fieldConfig)
  end
  addBaseView(rows, context, nodeType)
  table.insert(rows, { text = "" })
end

local addNodeType = function(rows, context, nodeType)
  local isExpanded = isEditing(context, nodeType)
  local hasColor = nodeType.color ~= nil and nodeType.color ~= ""
  local attribution =
    ImportedSchemaMeta.formatAttribution(context.plugin, nodeType)
  local text = string.format(
    "  %s %s %s",
    hasColor and scratchView.SWATCH or " ",
    isExpanded and EXPANDED_MARK or COLLAPSED_MARK,
    attribution and scratchView.pad(nodeType.name, NAME_WIDTH) .. attribution
      or nodeType.name
  )
  table.insert(rows, {
    text = text,
    highlight = scratchView.HIGHLIGHTS.accent,
    marks = hasColor and scratchView.markSwatch(text, nodeType.color) or nil,
    data = {
      activate = function()
        if isExpanded then
          context.tab.editing = nil
        else
          startEditing(context, nodeType)
        end
        context.refresh()
      end,
      delete = function()
        confirmDeleteNodeType(context, nodeType)
      end,
    },
  })
  if nodeType.description and nodeType.description ~= "" then
    scratchView.addText(
      rows,
      nodeType.description,
      { indent = 6, highlight = scratchView.HIGHLIGHTS.muted }
    )
  end
  if isExpanded then
    addEditForm(rows, context, getEditing(context))
  end
end

local addUnsavedNodeType = function(rows, context)
  local editing = getEditing(context)
  if editing and not editing.savedAs then
    addEditForm(rows, context, editing)
  end
end

local addGroup = function(rows, context, heading, nodeTypes)
  if heading and #nodeTypes > 0 then
    table.insert(rows, {
      text = "  " .. heading,
      highlight = scratchView.HIGHLIGHTS.heading,
    })
  end
  for _, nodeType in ipairs(nodeTypes) do
    addNodeType(rows, context, nodeType)
  end
end

---@param context SettingsContext
---@return ScratchRow[]
function M.getRows(context)
  local groups =
    typeUtils.groupByImportSource(context.plugin.settings.nodeTypes)
  local rows = {
    {
      text = "  <Add node type>",
      highlight = scratchView.HIGHLIGHTS.accent,
      data = {
        activate = function()
          M.add(context)
        end,
      },
    },
    { text = "" },
  }
  addGroup(
    rows,
    context,
    groups.showLocalHeading and "Local" or nil,
    groups["local"]
  )
  addUnsavedNodeType(rows, context)
  addGroup(rows, context, "Imported", groups.imported)
  return rows
end

---@param context SettingsContext
function M.add(context)
  local now = date.now()
  local newNodeType = json.object({
    id = generateUid("node"),
    name = "",
    format = "",
    template = "",
    tag = "",
    color = NEW_NODE_TYPE_COLOR,
    created = now,
    modified = now,
  }, NEW_NODE_TYPE_KEYS)
  local nameConfig, formatConfig =
    M.FIELD_CONFIG_ARRAY[1], M.FIELD_CONFIG_ARRAY[2]

  context.tab.editing = { nodeType = newNodeType, errors = {} }
  context.refresh()
  editText(context, newNodeType, nameConfig, function()
    editText(context, newNodeType, formatConfig)
  end)
end

return M
