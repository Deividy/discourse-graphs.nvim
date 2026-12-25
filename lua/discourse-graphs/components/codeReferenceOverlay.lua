local codeReferences = require("discourse-graphs.utils.codeReferences")
local colorUtils = require("discourse-graphs.utils.colorUtils")
local errors = require("discourse-graphs.utils.errors")
local pluginRegistry = require("discourse-graphs.plugin")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local FEATURE = "Code reference overlay"
local AUGROUP_PREFIX = "DiscourseGraphsCodeReferences"
local NAMESPACE = vim.api.nvim_create_namespace("dg-code-references")
local REFRESH_EVENTS = { "BufEnter", "BufWritePost" }

local getAugroupName = function(plugin)
  return AUGROUP_PREFIX .. plugin.workspacePath:gsub("%W", "_")
end

local decorate = function(bufnr, reference)
  local lineCount = vim.api.nvim_buf_line_count(bufnr)
  local line = math.min(reference.firstLine or 1, lineCount)
  local label = string.format("  ● %s", reference.node.basename)
  if reference.isChanged then
    label = label .. " (changed)"
  end
  vim.api.nvim_buf_set_extmark(bufnr, NAMESPACE, line - 1, 0, {
    virt_text = {
      { label, colorUtils.getColorHighlight(reference.nodeType.color) },
    },
  })
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
function M.refresh(plugin, file)
  local bufnr = workspace.findBuffer(file)
  if not bufnr or not vim.api.nvim_buf_is_loaded(bufnr) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
  if not plugin.settings.showDiscourseContextOverlay then
    return
  end
  local references = codeReferences.getReferencesToFile(plugin, file)
  for _, reference in ipairs(references) do
    decorate(bufnr, reference)
  end
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.attach(plugin, bufnr)
  local refresh = errors.guard(FEATURE, function()
    local current = pluginRegistry.getPlugin(plugin.workspacePath) or plugin
    local file = workspace.getActiveFile(current, bufnr)
    if file and codeReferences.isCodeFile(file) then
      M.refresh(current, file)
    end
  end)
  local group =
    vim.api.nvim_create_augroup(getAugroupName(plugin), { clear = false })
  vim.api.nvim_clear_autocmds({ group = group, buffer = bufnr })
  vim.api.nvim_create_autocmd(REFRESH_EVENTS, {
    group = group,
    buffer = bufnr,
    callback = refresh,
  })
  refresh()
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  vim.api.nvim_create_augroup(getAugroupName(plugin), { clear = true })
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    vim.api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
  end
end

return M
