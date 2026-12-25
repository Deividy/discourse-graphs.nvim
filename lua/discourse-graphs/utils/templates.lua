local config = require("discourse-graphs.config")
local console = require("discourse-graphs.utils.console")
local date = require("discourse-graphs.utils.date")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local jsString = require("discourse-graphs.utils.jsString")
local json = require("discourse-graphs.utils.json")
local splitFrontmatter =
  require("discourse-graphs.utils.splitFrontmatter").splitFrontmatter
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local MARKDOWN_EXTENSION = "md"
local DEFAULT_TEMPLATE_NAME = "Imported template"

---@class TemplatePluginInfo
---@field isEnabled boolean
---@field folderPath string

---@class TemplateSettingsSyncResult
---@field updatedNodeTypeNames string[]
---@field action "updated" | "cleared" | nil

---@class TemplateSettingsSyncParams
---@field plugin { workspacePath: string, settings: Settings }
---@field oldPath string
---@field newFile? TFile

---@class CreateTemplateFileParams
---@field plugin DiscourseGraphPlugin
---@field templateName string
---@field content string
---@field sourceName? string

---@class CreateTemplateFileResult
---@field created boolean
---@field templateName? string
---@field path? string
---@field reason? string

---@class ApplyTemplateParams
---@field plugin DiscourseGraphPlugin
---@field targetFile TFile
---@field templateName string
---@field isNewFile? boolean

local isArray = function(value)
  return type(value) == "table" and not json.isObject(value)
end

local mergeArrays = function(templateValue, currentValue)
  local merged = {}
  for _, list in ipairs({ templateValue, currentValue }) do
    for _, item in ipairs(list) do
      if not vim.list_contains(merged, item) then
        table.insert(merged, item)
      end
    end
  end
  return merged
end

---@param template table
---@param current table
---@return table
function M.mergeFrontmatter(template, current)
  local result = json.copy(template)

  for _, key in ipairs(json.keys(current)) do
    local currentValue = current[key]
    local templateValue = result[key]

    if templateValue == nil then
      result[key] = currentValue
    elseif isArray(templateValue) and isArray(currentValue) then
      result[key] = mergeArrays(templateValue, currentValue)
    elseif json.isObject(templateValue) and json.isObject(currentValue) then
      result[key] = M.mergeFrontmatter(templateValue, currentValue)
    else
      result[key] = currentValue
    end
  end

  return result
end

---@return TemplatePluginInfo
function M.getTemplatePluginInfo()
  return { isEnabled = true, folderPath = config.get().templatesFolder }
end

---@param path string
---@return string?
function M.getTemplateBasenameFromPath(path)
  if not vim.endswith(path:lower(), ".md") then
    return nil
  end

  local fileName = path:match("([^/]*)$")
  if not fileName or fileName == "" then
    return nil
  end

  return fileName:sub(1, -4)
end

---@param path string
---@param folderPath string
---@return boolean
function M.isDirectTemplateChild(path, folderPath)
  local basename = M.getTemplateBasenameFromPath(path)
  if not basename then
    return false
  end

  return path == string.format("%s/%s.md", folderPath, basename)
end

local setTemplate = function(nodeTypes, template)
  local now = date.now()
  for _, nodeType in ipairs(nodeTypes) do
    nodeType.template = template
    nodeType.modified = now
  end
end

---@param params TemplateSettingsSyncParams
---@return TemplateSettingsSyncResult
function M.syncNodeTypeTemplatesOnTemplateFileChange(params)
  local plugin, oldPath, newFile = params.plugin, params.oldPath, params.newFile
  local unchanged = { updatedNodeTypeNames = {}, action = nil }
  local info = M.getTemplatePluginInfo(plugin)

  if not info.isEnabled or info.folderPath == "" then
    return unchanged
  end

  if not M.isDirectTemplateChild(oldPath, info.folderPath) then
    return unchanged
  end

  local oldBasename = M.getTemplateBasenameFromPath(oldPath)
  local matchingNodeTypes = vim.tbl_filter(function(nodeType)
    return nodeType.template == oldBasename
  end, plugin.settings.nodeTypes)

  if #matchingNodeTypes == 0 then
    return unchanged
  end

  local isStillTemplate = newFile ~= nil
    and M.isDirectTemplateChild(newFile.path, info.folderPath)
  setTemplate(matchingNodeTypes, isStillTemplate and newFile.basename or nil)

  return {
    updatedNodeTypeNames = vim.tbl_map(function(nodeType)
      return nodeType.name
    end, matchingNodeTypes),
    action = isStillTemplate and "updated" or "cleared",
  }
end

---@param plugin DiscourseGraphPlugin
---@return string[]
function M.getTemplateFiles(plugin)
  local info = M.getTemplatePluginInfo(plugin)
  if not info.isEnabled or info.folderPath == "" then
    return {}
  end

  local templateFolder = vim.fs.joinpath(plugin.workspacePath, info.folderPath)
  if vim.fn.isdirectory(templateFolder) == 0 then
    return {}
  end

  local templateFiles = {}
  for name, kind in vim.fs.dir(templateFolder) do
    local file = kind == "file" and workspace.makeFile(plugin, name)
    if file and file.extension == MARKDOWN_EXTENSION then
      table.insert(templateFiles, file.basename)
    end
  end
  table.sort(templateFiles)
  return templateFiles
end

local getTemplateFolderPath = function(plugin)
  local info = M.getTemplatePluginInfo(plugin)

  if not info.isEnabled then
    return nil, "Templates plugin is not enabled"
  end

  if info.folderPath == "" then
    return nil, "Templates folder path is not configured"
  end

  local _, err = workspace.createFolder(plugin, info.folderPath)
  if err then
    error(err, 0)
  end
  return workspace.normalizePath(info.folderPath), nil
end

local sanitizeTemplateName = function(templateName)
  local withoutExtension = templateName:gsub("%.[mM][dD]$", "")
  local sanitizedName = jsString.trim((withoutExtension:gsub("[/\\]", "-")))
  if sanitizedName == "" then
    return DEFAULT_TEMPLATE_NAME
  end
  return sanitizedName
end

---@param params { templateName: string, sourceName: string }
---@return string
function M.getImportedTemplateFileName(params)
  return string.format(
    "%s (from %s)",
    sanitizeTemplateName(params.templateName),
    sanitizeTemplateName(params.sourceName)
  )
end

local createInTemplateFolder = function(params, templateName, existsReason)
  local folderPath, reason = getTemplateFolderPath(params.plugin)
  if not folderPath then
    return { created = false, reason = reason }
  end

  local path = string.format("%s/%s.md", folderPath, templateName)
  if workspace.getFileByPath(params.plugin, path) then
    return { created = false, reason = existsReason }
  end

  local _, err = workspace.create(params.plugin, path, params.content)
  if err then
    error(err, 0)
  end
  return { created = true, templateName = templateName, path = path }
end

---@param params CreateTemplateFileParams
---@return CreateTemplateFileResult
function M.createTemplateFile(params)
  return createInTemplateFolder(
    params,
    sanitizeTemplateName(params.templateName),
    "template already exists"
  )
end

---@param params { plugin: DiscourseGraphPlugin, templateName: string }
---@return string?
function M.readTemplateContent(params)
  local info = M.getTemplatePluginInfo(params.plugin)
  if not info.isEnabled or info.folderPath == "" then
    return nil
  end

  local templateFile = workspace.getFileByPath(
    params.plugin,
    string.format(
      "%s/%s.md",
      info.folderPath,
      sanitizeTemplateName(params.templateName)
    )
  )
  if not templateFile then
    return nil
  end

  return (workspace.read(templateFile))
end

---@param params CreateTemplateFileParams
---@return CreateTemplateFileResult
function M.createTemplateFileWithUniqueName(params)
  return createInTemplateFolder(
    params,
    M.getImportedTemplateFileName({
      templateName = params.templateName,
      sourceName = params.sourceName,
    }),
    "template already imported from this space"
  )
end

local assertWritten = function(result, file)
  if result.outcome == "written" or result.outcome == "unchanged" then
    return
  end
  local message = string.format("Could not write %s", file.path)
  error(result.error or errors.new("unreadable", message), 0)
end

local readFrontmatter = function(file)
  return frontmatterUtils.getFrontmatter(file) or json.object({})
end

local applyTemplate = function(params)
  local plugin, targetFile = params.plugin, params.targetFile
  local info = M.getTemplatePluginInfo(plugin)
  if not info.isEnabled or info.folderPath == "" then
    return false
  end

  local templateFile = workspace.getFileByPath(
    plugin,
    string.format("%s/%s.md", info.folderPath, params.templateName)
  )
  if not templateFile then
    return false
  end

  local templateContent, readError = workspace.read(templateFile)
  if not templateContent then
    error(readError, 0)
  end

  local mergedFrontmatter = M.mergeFrontmatter(
    readFrontmatter(templateFile),
    params.isNewFile and json.object({}) or readFrontmatter(targetFile)
  )
  assertWritten(
    frontmatterUtils.processFrontMatter(targetFile, function(fm)
      for _, key in ipairs(json.keys(mergedFrontmatter)) do
        fm[key] = mergedFrontmatter[key]
      end
    end),
    targetFile
  )

  local templateBody = splitFrontmatter(templateContent).body
  if jsString.trim(templateBody) ~= "" then
    assertWritten(workspace.append(targetFile, templateBody), targetFile)
  end
  return true
end

---@param params ApplyTemplateParams
---@return boolean
function M.applyTemplate(params)
  local ok, result = pcall(applyTemplate, params)
  if not ok then
    console.error("Error applying template:", result)
    return false
  end
  return result
end

return M
