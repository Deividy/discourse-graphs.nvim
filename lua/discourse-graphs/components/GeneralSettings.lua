local config = require("discourse-graphs.config")
local console = require("discourse-graphs.utils.console")
local constants = require("discourse-graphs.constants")
local errors = require("discourse-graphs.utils.errors")
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local scratchView = require("discourse-graphs.components.scratchView")
local specExport = require("discourse-graphs.utils.specExport")
local specValidation = require("discourse-graphs.utils.specValidation")

local M = {}

local INFO_NOTICE_MS = 3000
local NAME_WIDTH = 40
local CHECKED_MARK = "[x]"
local UNCHECKED_MARK = "[ ]"
local EMPTY_VALUE = "(empty)"
local FOLDER_PLACEHOLDER = "Example: folder 1/folder"
local MAX_FOLDER_SUGGESTIONS = 10
local LAST_BMP_CODE_POINT = 0xFFFF
local FOLDER_COMPLETION = "customlist,"
  .. "v:lua.require'discourse-graphs.components.GeneralSettings'"
  .. ".completeFolder"
local SYNC_DOCS_PATH = "/advanced-features/sync-and-import"

---@class GeneralSetting
---@field key? string
---@field type "toggle" | "folder" | "text" | "action"
---@field name string
---@field description string|fun(plugin: DiscourseGraphPlugin): string
---@field placeholder? string
---@field button? string
---@field needsSyncMode? boolean
---@field toValue? fun(text: string): string?
---@field validate? fun(value: string, settings: Settings): string?
---@field onClick? fun(plugin: DiscourseGraphPlugin)

---@type DiscourseGraphPlugin?
local folderSuggestPlugin

local toNodeTagHotkey = function(text)
  if text == "" then
    return ""
  end
  local hotkey
  for index = 0, vim.fn.strchars(text) - 1 do
    local char = vim.fn.strcharpart(text, index, 1)
    if vim.fn.char2nr(char) <= LAST_BMP_CODE_POINT then
      hotkey = char
    end
  end
  return hotkey
end

local validateNodeSearchTrigger = function(value, settings)
  local nodeSearchTrigger = lazyRequire.optional("utils.nodeSearchTrigger")
  if not nodeSearchTrigger then
    return nil
  end
  return nodeSearchTrigger.validateNodeSearchTrigger({
    value = value,
    nodeTagHotkey = settings.nodeTagHotkey,
  })
end

local openExportModal = function(plugin)
  require("discourse-graphs.components.ExportSpecsModal").openExportSpecsModal(
    plugin
  )
end

local openGroupManagement = function(plugin)
  lazyRequire
    .need("utils.publishGroupSelection", "Manage groups")
    .openGroupManagement(plugin)
end

---@type GeneralSetting[]
M.SETTINGS = {
  {
    key = "showIdsInFrontmatter",
    type = "toggle",
    name = "Show IDs in frontmatter",
    description = "Choose if you want IDs to show in the frontmatter. "
      .. "Controls visibility of node type IDs and relation type IDs.",
  },
  {
    key = "nodesFolderPath",
    type = "folder",
    name = "Default discourse nodes folder path",
    description = "Default folder where new discourse nodes will be created. "
      .. "This is used as a fallback when a node type does not have a "
      .. "specific folder path set. Leave empty to create nodes in the root "
      .. "folder.",
    placeholder = FOLDER_PLACEHOLDER,
  },
  {
    key = "canvasFolderPath",
    type = "folder",
    name = "Canvas folder path",
    description = "Folder where new Discourse Graph canvases will be "
      .. "created. Leave empty to create canvases in the root folder.",
    placeholder = FOLDER_PLACEHOLDER,
  },
  {
    key = "nodeTagHotkey",
    type = "text",
    name = "Node tag hotkey",
    description = "Key to press in insert mode, at the start of a line or "
      .. "after a space, to open the node tags menu. "
      .. 'Default: "\\".',
    placeholder = "\\",
    toValue = toNodeTagHotkey,
  },
  {
    key = "nodeSearchTrigger",
    type = "text",
    name = "Node search trigger",
    description = "Characters to type at the start of a line or after a "
      .. "space to search for a node and insert a link to it. Leave empty "
      .. 'to turn it off. Default: "@".',
    placeholder = "@",
    validate = validateNodeSearchTrigger,
  },
  {
    type = "action",
    name = "Export discourse graph schema",
    description = function(plugin)
      return string.format(
        "Export selected node types, relation types, relation triples, "
          .. "and templates to a JSON file named %s.",
        specValidation.getDgSchemaFileName(specExport.getWorkspaceName(plugin))
      )
    end,
    button = "Open export modal",
    onClick = openExportModal,
  },
  {
    key = "showDiscourseContextOverlay",
    type = "toggle",
    name = "Show discourse context overlay",
    description = "Shows a badge next to links to discourse nodes with how "
      .. "many relations each one has.",
  },
  {
    key = "showHelpMenuStatusBarIcon",
    type = "toggle",
    name = "Show help menu icon in status bar",
    description = "Shows a Discourse Graph icon in your statusline, when it "
      .. "calls the statusline function of the help menu.",
  },
  {
    key = "syncModeEnabled",
    type = "toggle",
    name = "(BETA) Sync mode",
    description = "Uploads your discourse nodes' titles and content, their "
      .. "relations, and your node and relation types to the Discourse "
      .. "Graph database. Node titles are also sent to OpenAI to create "
      .. "embeddings. Attachments are uploaded only for nodes you publish. "
      .. "Required to publish and import nodes. Learn more: "
      .. constants.DOCS_URL
      .. SYNC_DOCS_PATH,
  },
  {
    key = "username",
    type = "text",
    name = "Username",
    description = "A username that will be associated with your workspace if "
      .. "you share data.",
    needsSyncMode = true,
  },
  {
    type = "action",
    name = "Group management",
    description = "This will allow you to view and manage your sharing "
      .. "groups",
    button = "Manage groups",
    needsSyncMode = true,
    onClick = openGroupManagement,
  },
}

local INFO_LINKS = {
  {
    label = "Community",
    onClick = function()
      vim.ui.open(constants.COMMUNITY_URL)
    end,
  },
  {
    label = "Docs",
    onClick = function()
      vim.ui.open(constants.DOCS_URL)
    end,
  },
  {
    label = "Send feedback",
    onClick = function(plugin)
      require("discourse-graphs.components.FeedbackModal").open(plugin)
    end,
  },
}

local initializeSyncMode = function(plugin)
  local sync = lazyRequire.need("utils.syncDgNodesToSupabase", "Sync mode")
  sync.initializeSupabaseSync(plugin, function(err)
    if err then
      notice(
        string.format("Failed to initialize sync mode: %s", errors.message(err))
      )
      return
    end
    notice("Sync mode initialized successfully")
  end)
  lazyRequire.need("utils.fileChangeSync", "Sync mode").initialize(plugin)
end

local updateUsername = function(plugin, username)
  local supabaseContext = lazyRequire.need("utils.supabaseContext", "Username")
  supabaseContext.updateUsername(plugin, username, function(err)
    if err then
      console.error("Failed to update username:", err)
    end
  end)
end

local AFTER_SAVE = {
  syncModeEnabled = function(plugin, isEnabled)
    if isEnabled then
      initializeSyncMode(plugin)
      return
    end
    lazyRequire.need("utils.syncDgNodesToSupabase", "Sync mode").unload(plugin)
  end,
  username = updateUsername,
}

local setSetting = function(context, setting, value)
  if setting.key == "syncModeEnabled" and value then
    local configError = config.getSyncConfigError()
    if configError then
      notice(errors.message(configError))
      return
    end
  end
  context.save(function(settings)
    settings[setting.key] = value
  end)
  local afterSave = AFTER_SAVE[setting.key]
  if afterSave then
    afterSave(context.plugin, value)
  end
end

local collectFolders
collectFolders = function(folderPath, relativePath, folders)
  for name, kind in vim.fs.dir(folderPath) do
    local isListed = kind == "directory"
      and name ~= "node_modules"
      and not vim.startswith(name, ".")
    if isListed then
      local path = relativePath == "" and name or relativePath .. "/" .. name
      table.insert(folders, path)
      collectFolders(vim.fs.joinpath(folderPath, name), path, folders)
    end
  end
  return folders
end

---@param plugin DiscourseGraphPlugin
---@param query string
---@return string[]
function M.getFilteredFolders(plugin, query)
  local folders = collectFolders(plugin.workspacePath, "", {})
  table.sort(folders)
  if jsString.trim(query) ~= "" then
    local loweredQuery = jsString.toLowerCase(query)
    folders = vim.tbl_filter(function(path)
      return jsString.toLowerCase(path):find(loweredQuery, 1, true) ~= nil
    end, folders)
  end
  return vim.list_slice(folders, 1, MAX_FOLDER_SUGGESTIONS)
end

---@param query string
---@return string[]
function M.completeFolder(query)
  if not folderSuggestPlugin then
    return {}
  end
  return M.getFilteredFolders(folderSuggestPlugin, query)
end

---@param params { plugin: DiscourseGraphPlugin, prompt: string, value: string }
---@param onSubmit fun(text: string?)
function M.askFolder(params, onSubmit)
  folderSuggestPlugin = params.plugin
  picker.input({
    prompt = params.prompt,
    default = params.value,
    completion = FOLDER_COMPLETION,
  }, onSubmit)
end

local editText = function(context, setting)
  local settings = context.plugin.settings
  picker.input({
    prompt = string.format("%s: ", setting.name),
    default = settings[setting.key] or "",
  }, function(text)
    local value = text and setting.toValue and setting.toValue(text) or text
    if value == nil then
      return
    end
    local validationError = setting.validate
      and setting.validate(value, settings)
    if validationError then
      notice(validationError, INFO_NOTICE_MS, vim.log.levels.WARN)
      return
    end
    setSetting(context, setting, value)
  end)
end

local editFolder = function(context, setting)
  M.askFolder({
    plugin = context.plugin,
    prompt = string.format("%s: ", setting.name),
    value = context.plugin.settings[setting.key] or "",
  }, function(text)
    if text ~= nil then
      setSetting(context, setting, jsString.trim(text))
    end
  end)
end

local EDITORS = {
  toggle = function(context, setting)
    local isEnabled = context.plugin.settings[setting.key] == true
    setSetting(context, setting, not isEnabled)
  end,
  folder = editFolder,
  text = editText,
  action = function(context, setting)
    setting.onClick(context.plugin)
  end,
}

local FORMATTERS = {
  toggle = function(value)
    return value == true and CHECKED_MARK or UNCHECKED_MARK
  end,
  folder = function(value)
    return value ~= nil and value ~= "" and value or EMPTY_VALUE
  end,
  text = function(value)
    return value ~= nil and value ~= "" and value or EMPTY_VALUE
  end,
  action = function(_, setting)
    return string.format("<%s>", setting.button)
  end,
}

local addSetting = function(rows, context, setting)
  local value = setting.key and context.plugin.settings[setting.key]
  local data = {
    activate = function()
      EDITORS[setting.type](context, setting)
    end,
  }
  local description = type(setting.description) == "function"
      and setting.description(context.plugin)
    or setting.description

  table.insert(rows, {
    text = "  "
      .. scratchView.pad(setting.name, NAME_WIDTH)
      .. FORMATTERS[setting.type](value, setting),
    data = data,
  })
  scratchView.addText(rows, description, {
    indent = 4,
    highlight = scratchView.HIGHLIGHTS.muted,
    data = data,
  })
  table.insert(rows, { text = "" })
end

---@param context SettingsContext
---@return ScratchRow[]
function M.getRows(context)
  local rows = {}
  local isSyncModeEnabled = context.plugin.settings.syncModeEnabled == true
  for _, setting in ipairs(M.SETTINGS) do
    if isSyncModeEnabled or not setting.needsSyncMode then
      addSetting(rows, context, setting)
    end
  end

  table.insert(rows, {
    text = "  Discourse Graphs",
    highlight = scratchView.HIGHLIGHTS.heading,
  })
  for _, link in ipairs(INFO_LINKS) do
    table.insert(rows, {
      text = "    " .. link.label,
      highlight = scratchView.HIGHLIGHTS.accent,
      data = {
        activate = function()
          link.onClick(context.plugin)
        end,
      },
    })
  end
  table.insert(rows, {
    text = "    " .. constants.PLUGIN_VERSION,
    highlight = scratchView.HIGHLIGHTS.muted,
  })
  return rows
end

return M
