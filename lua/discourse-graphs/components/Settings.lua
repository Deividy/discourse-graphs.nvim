local console = require("discourse-graphs.utils.console")
local constants = require("discourse-graphs.constants")
local GeneralSettings = require("discourse-graphs.components.GeneralSettings")
local json = require("discourse-graphs.utils.json")
local NodeTypeSettings = require("discourse-graphs.components.NodeTypeSettings")
local pluginRegistry = require("discourse-graphs.plugin")
local RelationshipSettings =
  require("discourse-graphs.components.RelationshipSettings")
local RelationshipTypeSettings =
  require("discourse-graphs.components.RelationshipTypeSettings")
local scratchView = require("discourse-graphs.components.scratchView")

local M = {}

local BUFFER_NAME = "discourse-graphs://settings"
local FILETYPE = "discourse-graphs-settings"
local TITLE = "Discourse Graphs settings"
local HINT = "<CR> edit  a add  d delete  A accept  <Tab> next tab  q close"

---@class SettingsTab
---@field id string
---@field label string
---@field module { getRows: fun(context: SettingsContext): ScratchRow[], add?: fun(context: SettingsContext) }

---@type SettingsTab[]
M.TABS = {
  { id = "general", label = "General", module = GeneralSettings },
  { id = "nodeTypes", label = "Node types", module = NodeTypeSettings },
  {
    id = "relationTypes",
    label = "Relation types",
    module = RelationshipTypeSettings,
  },
  {
    id = "relations",
    label = "Discourse relations",
    module = RelationshipSettings,
  },
}

---@alias SettingsListName "relationTypes" | "discourseRelations"

---@class SettingsListState
---@field items table[]
---@field errors table<string, string>
---@field savedAs string

---@class SettingsContext
---@field plugin DiscourseGraphPlugin
---@field tab table
---@field save fun()
---@field refresh fun()
---@field useList fun(list: SettingsListName): SettingsListState
---@field persistList fun(list: SettingsListName, items: table[])

local findTab = function(id)
  for _, tab in ipairs(M.TABS) do
    if tab.id == id then
      return tab
    end
  end
  return nil
end

local getHeaderRows = function(state)
  local labels = {}
  for _, tab in ipairs(M.TABS) do
    local isActive = tab.id == state.activeTabId
    if isActive then
      table.insert(labels, string.format("[%s]", tab.label))
    else
      table.insert(labels, string.format(" %s ", tab.label))
    end
  end

  return {
    {
      text = string.format("%s  %s", TITLE, constants.PLUGIN_VERSION),
      highlight = scratchView.HIGHLIGHTS.title,
    },
    {
      text = table.concat(labels, "  "),
      highlight = scratchView.HIGHLIGHTS.accent,
    },
    { text = "" },
  }
end

local getRows = function(state)
  local rows = getHeaderRows(state)
  vim.list_extend(
    rows,
    findTab(state.activeTabId).module.getRows(state.context)
  )
  table.insert(rows, { text = "" })
  table.insert(rows, { text = HINT, highlight = scratchView.HIGHLIGHTS.muted })
  return rows
end

local save = function(state, change)
  local result = pluginRegistry.saveSettings(state.plugin, change)
  if result.error then
    console.error("Failed to save settings:", result.error)
  end
  state.view.render()
end

local makeContext = function(state)
  local context = { plugin = state.plugin, tab = {} }

  context.refresh = function()
    state.view.render()
  end

  context.save = function(change)
    save(state, change)
  end

  context.useList = function(list)
    local saved = state.plugin.settings[list]
    local savedAs = json.encode(saved)
    local listState = context.tab[list]
    if not listState or listState.savedAs ~= savedAs then
      listState = {
        items = vim.list_slice(saved),
        errors = {},
        savedAs = savedAs,
      }
      context.tab[list] = listState
    end
    return listState
  end

  context.persistList = function(list, items)
    context.tab[list].savedAs = json.encode(items)
    context.save(function(settings)
      settings[list] = items
    end)
  end
  return context
end

local showTab = function(state, tabId)
  if tabId ~= state.activeTabId then
    state.activeTabId = tabId
    state.context.tab = {}
  end
  state.view.render()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
end

local cycleTab = function(state, step)
  local tabs = M.TABS
  local activeIndex = 0
  for index, tab in ipairs(tabs) do
    if tab.id == state.activeTabId then
      activeIndex = index
    end
  end
  local nextIndex = (activeIndex - 1 + step) % #tabs + 1
  showTab(state, tabs[nextIndex].id)
end

local callRow = function(functionName, desc)
  return {
    desc = desc,
    callback = function(row)
      if row and row.data and row.data[functionName] then
        row.data[functionName]()
      end
    end,
  }
end

local makeMappings = function(state)
  local mappings = {
    ["<CR>"] = callRow("activate", "Edit setting"),
    d = callRow("delete", "Delete"),
    A = callRow("accept", "Accept"),
    a = {
      desc = "Add",
      callback = function()
        local add = findTab(state.activeTabId).module.add
        if add then
          add(state.context)
        end
      end,
    },
    q = {
      desc = "Close settings",
      callback = function()
        state.view.close()
      end,
    },
    ["<Tab>"] = {
      desc = "Next tab",
      callback = function()
        cycleTab(state, 1)
      end,
    },
    ["<S-Tab>"] = {
      desc = "Previous tab",
      callback = function()
        cycleTab(state, -1)
      end,
    },
  }
  for index, tab in ipairs(M.TABS) do
    mappings[tostring(index)] = {
      desc = tab.label,
      callback = function()
        showTab(state, tab.id)
      end,
    }
  end
  return mappings
end

---@param plugin DiscourseGraphPlugin
---@param tabId? string
function M.open(plugin, tabId)
  local state = {
    plugin = plugin,
    activeTabId = tabId or M.TABS[1].id,
  }
  state.context = makeContext(state)
  state.view = scratchView.open({
    name = BUFFER_NAME,
    filetype = FILETYPE,
    mappings = makeMappings(state),
    render = function()
      return getRows(state)
    end,
    onClose = function()
      state.context.tab = {}
    end,
  })
end

return M
