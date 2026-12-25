local constants = require("discourse-graphs.constants")
local FeedbackModal = require("discourse-graphs.components.FeedbackModal")
local picker = require("discourse-graphs.components.picker")
local pluginRegistry = require("discourse-graphs.plugin")

local M = {}

local MENU_TITLE = "Discourse Graph help menu"
local STATUS_BAR_TEXT = "DG"

---@class HelpMenuItem
---@field title string
---@field onClick fun(plugin: DiscourseGraphPlugin)

---@type HelpMenuItem[]
M.HELP_MENU_ITEMS = {
  {
    title = "Send feedback",
    onClick = function(plugin)
      FeedbackModal.open(plugin)
    end,
  },
  {
    title = "Docs",
    onClick = function()
      vim.ui.open(constants.DOCS_URL)
    end,
  },
  {
    title = "Community",
    onClick = function()
      vim.ui.open(constants.COMMUNITY_URL)
    end,
  },
  {
    title = "Settings",
    onClick = function(plugin)
      require("discourse-graphs.components.Settings").open(plugin)
    end,
  },
}

---@param plugin DiscourseGraphPlugin
function M.showHelpMenu(plugin)
  picker.select(M.HELP_MENU_ITEMS, {
    prompt = MENU_TITLE,
    formatItem = function(item)
      return item.title
    end,
  }, function(item)
    if item then
      item.onClick(plugin)
    end
  end)
end

---@return string
function M.statusline()
  local plugin = pluginRegistry.getLoadedPlugin()
  if not plugin or not plugin.settings.showHelpMenuStatusBarIcon then
    return ""
  end
  return STATUS_BAR_TEXT
end

return M
