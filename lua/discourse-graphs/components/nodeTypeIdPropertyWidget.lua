local errors = require("discourse-graphs.utils.errors")
local getNodeTypeById =
  require("discourse-graphs.utils.typeUtils").getNodeTypeById
local pluginRegistry = require("discourse-graphs.plugin")

local M = {}

M.NODE_TYPE_ID_PROPERTY_KEY = "nodeTypeId"

local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs.properties")
local AUGROUP_PREFIX = "discourse-graphs.properties."
local REFRESH_EVENTS =
  { "BufEnter", "BufWinEnter", "TextChanged", "InsertLeave" }
local VALUE_GROUP = "DgNodeTypeIdValue"
local FRONTMATTER_DELIMITER = "^%-%-%-[ \t]*$"
local TOP_LEVEL_KEY = "^([^%s#%-][^:]*):%s*(.-)%s*$"
local PROPERTY_VALUE = "^[^:]*:%s*()%S.-()%s*$"
local ATTACHED_VARIABLE = "discourse_graphs_properties"
local HIDDEN_KEYS = {
  authorid = true,
  importedassets = true,
  importedfromrid = true,
  lastmodified = true,
  nodeinstanceid = true,
  nodetypeid = true,
  publishedtogroups = true,
}
local HIDDEN_KEY_PREFIXES = { "relation_", "rel_" }

---@class FrontmatterProperty
---@field key string
---@field value string
---@field firstLine integer
---@field lastLine integer

---@param key string
---@return boolean
function M.isHiddenKey(key)
  local lowered = key:lower()
  if HIDDEN_KEYS[lowered] then
    return true
  end
  for _, prefix in ipairs(HIDDEN_KEY_PREFIXES) do
    if vim.startswith(lowered, prefix) then
      return true
    end
  end
  return false
end

local unquote = function(value)
  return value:match('^"(.*)"$') or value:match("^'(.*)'$") or value
end

---@param lines string[]
---@return FrontmatterProperty[]
function M.findProperties(lines)
  if not (lines[1] or ""):match(FRONTMATTER_DELIMITER) then
    return {}
  end

  local properties = {}
  for number = 2, #lines do
    local line = lines[number]
    if line:match(FRONTMATTER_DELIMITER) then
      return properties
    end
    local key, value = line:match(TOP_LEVEL_KEY)
    local current = properties[#properties]
    if key then
      table.insert(properties, {
        key = unquote(vim.trim(key)),
        value = unquote(value),
        firstLine = number - 1,
        lastLine = number - 1,
      })
    elseif current and not line:match("^#") then
      current.lastLine = number - 1
    end
  end
  return {}
end

local showNodeTypeName = function(plugin, bufnr, property)
  local nodeType = getNodeTypeById(plugin, property.value)
  if not nodeType then
    return
  end
  local line = vim.api.nvim_buf_get_lines(
    bufnr,
    property.firstLine,
    property.firstLine + 1,
    false
  )[1]
  local first, last = line:match(PROPERTY_VALUE)
  vim.api.nvim_buf_set_extmark(
    bufnr,
    NAMESPACE,
    property.firstLine,
    first - 1,
    {
      end_col = last - 1,
      conceal = "",
      virt_text = { { nodeType.name, VALUE_GROUP } },
      virt_text_pos = "inline",
    }
  )
end

local hideProperty = function(bufnr, property)
  vim.api.nvim_buf_set_extmark(bufnr, NAMESPACE, property.firstLine, 0, {
    end_row = property.lastLine,
    conceal_lines = "",
  })
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.refresh(plugin, bufnr)
  vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
  vim.api.nvim_set_hl(0, VALUE_GROUP, { link = "Comment", default = true })

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local hidesIds = plugin.settings.showIdsInFrontmatter == false
  for _, property in ipairs(M.findProperties(lines)) do
    if property.key == M.NODE_TYPE_ID_PROPERTY_KEY and not hidesIds then
      showNodeTypeName(plugin, bufnr, property)
    end
    if hidesIds and M.isHiddenKey(property.key) then
      hideProperty(bufnr, property)
    end
  end
end

---@param plugin DiscourseGraphPlugin
function M.updateFrontmatterStyles(plugin)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local isAttached = vim.api.nvim_buf_is_loaded(bufnr)
      and vim.b[bufnr][ATTACHED_VARIABLE] == plugin.workspacePath
    if isAttached then
      M.refresh(pluginRegistry.getPlugin(bufnr) or plugin, bufnr)
    end
  end
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.attach(plugin, bufnr)
  vim.b[bufnr][ATTACHED_VARIABLE] = plugin.workspacePath
  M.refresh(plugin, bufnr)

  vim.api.nvim_create_autocmd(REFRESH_EVENTS, {
    group = vim.api.nvim_create_augroup(AUGROUP_PREFIX .. bufnr, {}),
    buffer = bufnr,
    callback = errors.guard("Refresh node type property", function()
      local current = pluginRegistry.getPlugin(bufnr)
      if current then
        M.refresh(current, bufnr)
      end
    end),
  })
end

return M
