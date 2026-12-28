local RelationshipSection =
  require("discourse-graphs.relations.RelationshipSection")
local discourseLinkFrontmatter =
  require("discourse-graphs.relations.discourseLinkFrontmatter")
local editorUtils = require("discourse-graphs.host.editor")
local errors = require("discourse-graphs.lib.errors")
local internalLinkParsing = require("discourse-graphs.lib.internalLinkParsing")
local notice = require("discourse-graphs.host.notice").notice
local relationsIndex = require("discourse-graphs.relations.relationsIndex")
local discourseLinkUtils =
  require("discourse-graphs.context.discourseLinkUtils")
local typeUtils = require("discourse-graphs.schema.typeUtils")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local POPOVER_CLASS = "dg-discourse-context-popover"
local EMPTY_MESSAGE = "No discourse relation found"
local FEATURE = "Open discourse context"
local NOTICE_MS = 3000
local POPOVER_WIDTH_COLUMNS = 50
local POPOVER_MAX_HEIGHT_RATIO = 0.6
local CLOSE_KEYS = { "q", "<Esc>" }

---@class PopoverOptions
---@field plugin DiscourseGraphPlugin
---@field file TFile

---@class DiscourseContextPopoverState
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field bufnr integer
---@field winid integer
---@field showEmptyMessage boolean
---@field isAddingRelation boolean
---@field showTentative boolean
---@field rows table<integer, RelationshipSectionRow>
---@field unsubscribe fun()

---@type DiscourseContextPopoverState?
local activePopover = nil

local countRelationsForFile = function(plugin, file)
  local frontmatter = discourseLinkFrontmatter.getFileFrontmatter(plugin, file)
  local endpointIds =
    discourseLinkFrontmatter.getEndpointIdsFromFrontmatter(frontmatter)
  return discourseLinkFrontmatter.countDisplayableRelations({
    relations = relationsIndex.getRelationsForEndpointIds(plugin, endpointIds),
    isConfiguredType = function(id)
      return typeUtils.getRelationTypeById(plugin, id) ~= nil
    end,
  })
end

local isOpen = function(popover)
  return popover ~= nil
    and activePopover == popover
    and vim.api.nvim_win_is_valid(popover.winid)
end

local renderPopover = function(popover)
  popover.showEmptyMessage = popover.showEmptyMessage
    and countRelationsForFile(popover.plugin, popover.file) == 0
  local section = RelationshipSection.render({
    plugin = popover.plugin,
    activeFile = popover.file,
    showTentative = popover.showTentative,
  })

  local lines = {}
  popover.rows = {}
  if popover.showEmptyMessage then
    table.insert(lines, EMPTY_MESSAGE)
  end
  for index, line in ipairs(section.lines) do
    table.insert(lines, line)
    popover.rows[#lines] = section.rows[index]
  end

  vim.bo[popover.bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(popover.bufnr, 0, -1, false, lines)
  vim.bo[popover.bufnr].modifiable = false
  return #lines
end

local getWindowConfig = function(lineCount)
  local maxHeight =
    math.max(1, math.floor(vim.o.lines * POPOVER_MAX_HEIGHT_RATIO))
  return {
    relative = "cursor",
    row = 1,
    col = 0,
    width = POPOVER_WIDTH_COLUMNS,
    height = math.min(lineCount, maxHeight),
    style = "minimal",
    border = "rounded",
  }
end

function M.closeDiscourseContextPopover()
  local popover = activePopover
  activePopover = nil
  if not popover then
    return
  end
  popover.unsubscribe()
  if vim.api.nvim_win_is_valid(popover.winid) then
    vim.api.nvim_win_close(popover.winid, true)
  end
end

local updatePopover = function(popover)
  if not isOpen(popover) then
    return
  end
  local lineCount = renderPopover(popover)
  local windowConfig = vim.api.nvim_win_get_config(popover.winid)
  windowConfig.height = getWindowConfig(lineCount).height
  vim.api.nvim_win_set_config(popover.winid, windowConfig)
end

local finishAddingRelation = function(popover)
  popover.isAddingRelation = false
  if isOpen(popover) then
    vim.api.nvim_set_current_win(popover.winid)
  end
end

local setKeymaps = function(popover)
  RelationshipSection.setKeymaps(popover.bufnr, function()
    if not isOpen(popover) then
      return nil
    end
    local line = vim.api.nvim_win_get_cursor(popover.winid)[1]
    return {
      plugin = popover.plugin,
      activeFile = popover.file,
      row = popover.rows[line],
      toggleTentative = function()
        popover.showTentative = not popover.showTentative
        updatePopover(popover)
      end,
      onAddStart = function()
        popover.isAddingRelation = true
      end,
      onAddEnd = function()
        finishAddingRelation(popover)
      end,
    }
  end)
  for _, key in ipairs(CLOSE_KEYS) do
    vim.keymap.set(
      "n",
      key,
      errors.guard(FEATURE, M.closeDiscourseContextPopover),
      { buffer = popover.bufnr, nowait = true, desc = "close" }
    )
  end
end

---@param options PopoverOptions
function M.openDiscourseContextPopover(options)
  M.closeDiscourseContextPopover()

  local source = workspace.getViewSource(vim.api.nvim_get_current_buf())
  local bufnr = vim.api.nvim_create_buf(false, true)
  workspace.setViewSource(bufnr, source)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].filetype = POPOVER_CLASS
  local popover = {
    plugin = options.plugin,
    file = options.file,
    bufnr = bufnr,
    showTentative = true,
    showEmptyMessage = true,
    isAddingRelation = false,
    rows = {},
  }

  local lineCount = renderPopover(popover)
  popover.winid = vim.api.nvim_open_win(bufnr, true, getWindowConfig(lineCount))
  vim.wo[popover.winid][0].wrap = true
  vim.wo[popover.winid][0].cursorline = true
  popover.unsubscribe = relationsIndex.onChange(options.plugin, function()
    updatePopover(popover)
  end)
  activePopover = popover
  setKeymaps(popover)

  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = bufnr,
    callback = vim.schedule_wrap(errors.guard(FEATURE, function()
      local isLeft = isOpen(popover)
        and vim.api.nvim_get_current_win() ~= popover.winid
      if isLeft and not popover.isAddingRelation then
        M.closeDiscourseContextPopover()
      end
    end)),
  })
end

local findLinkUnderCursor = function(editor)
  local cursor = editorUtils.getCursor(editor)
  local firstLine = vim.fn.line("w0", editor.winid) - 1
  local lines = vim.api.nvim_buf_get_lines(
    editor.bufnr,
    firstLine,
    vim.fn.line("w$", editor.winid),
    false
  )
  local offset = cursor.ch
  for index = 1, cursor.line - firstLine do
    offset = offset + #lines[index] + 1
  end
  local text = table.concat(lines, "\n")
  for _, link in ipairs(internalLinkParsing.findInternalLinks(text)) do
    local isUnderCursor = offset >= link.index
      and offset < link.index + #link.match
    if isUnderCursor then
      return internalLinkParsing.extractLinktext(link.match)
    end
  end
  return nil
end

---@param params { plugin: DiscourseGraphPlugin, editor: Editor, file?: TFile }
function M.open(params)
  local plugin = params.plugin
  if not params.file then
    notice("No file is open", NOTICE_MS)
    return
  end
  local linktext = findLinkUnderCursor(params.editor)
  if not linktext then
    notice("No link under the cursor", NOTICE_MS)
    return
  end

  local target = discourseLinkUtils.resolveDiscourseLinkTarget({
    plugin = plugin,
    linktext = linktext,
    sourcePath = params.file.path,
  })
  if not target then
    notice("Not a discourse node (no nodeTypeId)", NOTICE_MS)
    return
  end
  M.openDiscourseContextPopover({
    plugin = plugin,
    file = target.file,
  })
end

return M
