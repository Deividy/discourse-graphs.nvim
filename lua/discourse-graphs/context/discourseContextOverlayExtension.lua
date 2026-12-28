local errors = require("discourse-graphs.lib.errors")
local overlayPostProcessor =
  require("discourse-graphs.context.discourseContextOverlayPostProcessor")
local overlayRefresh =
  require("discourse-graphs.context.discourseContextOverlayRefresh")
local pluginRegistry = require("discourse-graphs.plugin")

local M = {}

local AUGROUP_PREFIX = "DiscourseGraphsContextOverlay"
local FEATURE = "Discourse context overlay"
local DOCUMENT_EVENTS = { "TextChanged", "TextChangedI", "BufWinEnter" }
local VIEWPORT_EVENTS = { "WinScrolled", "WinResized" }

---@type table<string, integer>
local augroupsByWorkspacePath = {}

local getAugroup = function(plugin)
  local augroup = augroupsByWorkspacePath[plugin.workspacePath]
  if not augroup then
    augroup = vim.api.nvim_create_augroup(
      AUGROUP_PREFIX .. plugin.workspacePath:gsub("%W", "_"),
      { clear = true }
    )
    augroupsByWorkspacePath[plugin.workspacePath] = augroup
  end
  return augroup
end

local listAttachedBuffers = function(workspacePath)
  return vim.tbl_filter(function(bufnr)
    return vim.api.nvim_buf_is_loaded(bufnr)
      and vim.b[bufnr][overlayRefresh.ATTACHED_BUFFER_VARIABLE]
        == workspacePath
  end, vim.api.nvim_list_bufs())
end

local buildBadgeDecorations = function(workspacePath, bufnr)
  local plugin = pluginRegistry.getPlugin(workspacePath)
  if plugin and vim.api.nvim_buf_is_loaded(bufnr) then
    overlayRefresh.refreshBuffer(plugin, bufnr)
  end
end

---@param plugin DiscourseGraphPlugin
function M.initialize(plugin)
  local workspacePath = plugin.workspacePath
  overlayRefresh.registerDiscourseContextOverlayRefresh(plugin)
  vim.api.nvim_create_autocmd(VIEWPORT_EVENTS, {
    group = getAugroup(plugin),
    callback = errors.guard(FEATURE, function()
      for _, bufnr in ipairs(listAttachedBuffers(workspacePath)) do
        buildBadgeDecorations(workspacePath, bufnr)
      end
    end),
  })
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.attach(plugin, bufnr)
  local workspacePath = plugin.workspacePath
  if vim.b[bufnr][overlayRefresh.ATTACHED_BUFFER_VARIABLE] == workspacePath then
    return
  end
  vim.b[bufnr][overlayRefresh.ATTACHED_BUFFER_VARIABLE] = workspacePath
  vim.api.nvim_create_autocmd(DOCUMENT_EVENTS, {
    group = getAugroup(plugin),
    buffer = bufnr,
    callback = errors.guard(FEATURE, function()
      buildBadgeDecorations(workspacePath, bufnr)
    end),
  })
  buildBadgeDecorations(workspacePath, bufnr)
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  overlayRefresh.unregisterDiscourseContextOverlayRefresh(plugin)
  for _, bufnr in ipairs(listAttachedBuffers(plugin.workspacePath)) do
    vim.b[bufnr][overlayRefresh.ATTACHED_BUFFER_VARIABLE] = nil
    overlayPostProcessor.removeDiscourseContextBadges(bufnr)
  end
  local augroup = augroupsByWorkspacePath[plugin.workspacePath]
  if augroup then
    vim.api.nvim_del_augroup_by_id(augroup)
    augroupsByWorkspacePath[plugin.workspacePath] = nil
  end
end

return M
