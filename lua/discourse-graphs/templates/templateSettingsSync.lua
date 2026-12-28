local fileChangeListener = require("discourse-graphs.host.fileChangeListener")
local json = require("discourse-graphs.lib.json")
local notice = require("discourse-graphs.lib.notice").notice
local pluginRegistry = require("discourse-graphs.plugin")
local templates = require("discourse-graphs.templates.templates")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local INFO_NOTICE_MS = 3000
local MARKDOWN_SUFFIX = ".md"
local ACTION_MESSAGES = {
  updated = "Updated template for %s",
  cleared = "Cleared template for %s",
}

---@type table<string, fun()>
local unsubscribeByWorkspacePath = {}

---@param nodeTypeNames string[]
---@return string
function M.formatNodeTypeList(nodeTypeNames)
  if #nodeTypeNames == 1 then
    return nodeTypeNames[1]
  end
  if #nodeTypeNames == 2 then
    return string.format("%s and %s", nodeTypeNames[1], nodeTypeNames[2])
  end
  local lastNodeType = nodeTypeNames[#nodeTypeNames]
  local others = vim.list_slice(nodeTypeNames, 1, #nodeTypeNames - 1)
  return string.format("%s, and %s", table.concat(others, ", "), lastNodeType)
end

local syncTemplates = function(plugin, settings, params)
  return templates.syncNodeTypeTemplatesOnTemplateFileChange({
    plugin = { workspacePath = plugin.workspacePath, settings = settings },
    oldPath = params.oldPath,
    newFile = params.newFile,
  })
end

---@param params { plugin: DiscourseGraphPlugin, oldPath: string, newFile?: TFile }
---@return TemplateSettingsSyncResult?
function M.applyTemplateSettingsSync(params)
  local plugin = params.plugin
  local preview = syncTemplates(plugin, json.copy(plugin.settings), params)
  if #preview.updatedNodeTypeNames == 0 or not preview.action then
    return preview
  end

  local result
  local writeResult = pluginRegistry.saveSettings(plugin, function(settings)
    result = syncTemplates(plugin, settings, params)
  end)
  if writeResult.outcome == "unreadable" then
    error(writeResult.error, 0)
  end

  notice(
    string.format(
      ACTION_MESSAGES[result.action],
      M.formatNodeTypeList(result.updatedNodeTypeNames)
    ),
    INFO_NOTICE_MS
  )
  return result
end

local isMarkdownPath = function(path)
  return path ~= nil and vim.endswith(path:lower(), MARKDOWN_SUFFIX)
end

---@param plugin DiscourseGraphPlugin
function M.initialize(plugin)
  if unsubscribeByWorkspacePath[plugin.workspacePath] then
    return
  end

  local onChange = function(change)
    if change.oldPath and isMarkdownPath(change.filePath) then
      M.applyTemplateSettingsSync({
        plugin = plugin,
        oldPath = change.oldPath,
        newFile = workspace.makeFile(plugin, change.filePath),
      })
    end
  end
  unsubscribeByWorkspacePath[plugin.workspacePath] =
    fileChangeListener.onChange(plugin, onChange)
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  local unsubscribe = unsubscribeByWorkspacePath[plugin.workspacePath]
  if unsubscribe then
    unsubscribe()
    unsubscribeByWorkspacePath[plugin.workspacePath] = nil
  end
end

return M
