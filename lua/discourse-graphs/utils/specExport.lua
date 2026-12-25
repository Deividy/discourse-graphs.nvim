local constants = require("discourse-graphs.constants")
local date = require("discourse-graphs.utils.date")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local nativeJsonFileDialogs =
  require("discourse-graphs.utils.nativeJsonFileDialogs")
local specValidation = require("discourse-graphs.utils.specValidation")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local MILLISECONDS_PER_SECOND = 1000
local SCHEMA_FILE_KEYS = {
  "version",
  "exportedAt",
  "pluginVersion",
  "vaultName",
  "vaultId",
  "nodeTypes",
  "relationTypes",
  "discourseRelations",
  "templates",
}
local TEMPLATE_KEYS = { "name", "content" }
local TEMPLATES_SKIPPED_WARNING = "Templates plugin is not enabled or folder "
  .. "is not configured; template content was skipped."

local toSet = function(values)
  local set = {}
  for _, value in ipairs(values) do
    set[value] = true
  end
  return set
end

local filterByIds = function(items, ids)
  local selectedIds = toSet(ids)
  return vim.tbl_filter(function(item)
    return selectedIds[item.id] == true
  end, items)
end

local toISOString = function(milliseconds)
  return string.format(
    "%s.%03dZ",
    os.date(
      "!%Y-%m-%dT%H:%M:%S",
      math.floor(milliseconds / MILLISECONDS_PER_SECOND)
    ),
    milliseconds % MILLISECONDS_PER_SECOND
  )
end

local getTemplateInfo = function(plugin)
  local templates = lazyRequire.optional("utils.templates")
  if not templates then
    return { isEnabled = false, folderPath = "" }
  end
  return templates.getTemplatePluginInfo(plugin)
end

local getTemplateContents = function(params)
  local info = getTemplateInfo(params.plugin)
  if not info.isEnabled or info.folderPath == "" then
    if #params.templateNames > 0 then
      params.onWarning(TEMPLATES_SKIPPED_WARNING)
    end
    return {}
  end

  local templates = {}
  for _, templateName in ipairs(params.templateNames) do
    local templatePath =
      string.format("%s/%s.md", info.folderPath, templateName)
    local templateFile = workspace.getFileByPath(params.plugin, templatePath)
    if templateFile then
      local content, readError = nativeJsonFileDialogs.readFile(
        vim.fs.joinpath(params.plugin.workspacePath, templatePath)
      )
      if not content then
        error(readError, 0)
      end
      table.insert(
        templates,
        json.object({ name = templateName, content = content }, TEMPLATE_KEYS)
      )
    else
      params.onWarning(
        string.format("Template file not found: %s.md", templateName)
      )
    end
  end
  return templates
end

---@param plugin DiscourseGraphPlugin
---@return string
function M.getWorkspaceName(plugin)
  return vim.fs.basename(plugin.workspacePath)
end

---@param params { plugin: DiscourseGraphPlugin, selection: SchemaSelection, onWarning?: fun(message: string) }
---@return DiscourseSchemaFile
function M.buildSchemaFile(params)
  local plugin = params.plugin
  local selection = params.selection
  local settings = plugin.settings
  return json.object({
    version = specValidation.DG_SCHEMA_EXPORT_VERSION,
    exportedAt = toISOString(date.now()),
    pluginVersion = constants.FORMAT_VERSION,
    vaultName = M.getWorkspaceName(plugin),
    vaultId = supabaseContext.getWorkspaceId(plugin),
    nodeTypes = filterByIds(settings.nodeTypes, selection.nodeTypeIds),
    relationTypes = filterByIds(
      settings.relationTypes,
      selection.relationTypeIds
    ),
    discourseRelations = filterByIds(
      settings.discourseRelations,
      selection.discourseRelationIds
    ),
    templates = getTemplateContents({
      plugin = plugin,
      templateNames = selection.templateNames,
      onWarning = params.onWarning or function() end,
    }),
  }, SCHEMA_FILE_KEYS)
end

---@param params { plugin: DiscourseGraphPlugin, selection: SchemaSelection, onWarning?: fun(message: string) }
---@param callback fun(err: DgError?, filePath: string?)
function M.exportSchemaSelection(params, callback)
  local isBuilt, schemaFile = pcall(M.buildSchemaFile, params)
  if not isBuilt then
    callback(schemaFile, nil)
    return
  end
  local vaultName = M.getWorkspaceName(params.plugin)
  nativeJsonFileDialogs.saveJsonToUserLocation({
    title = "Export discourse graph schema",
    fileName = specValidation.getDgSchemaFileName(vaultName),
    content = json.encode(schemaFile, 2),
  }, callback)
end

return M
