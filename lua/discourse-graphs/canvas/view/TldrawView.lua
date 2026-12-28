local addToCanvas = require("discourse-graphs.canvas.actions.addToCanvas")
local canvasBoard = require("discourse-graphs.canvas.view.canvasBoard")
local canvasItemActions =
  require("discourse-graphs.canvas.actions.canvasItemActions")
local canvasOutline = require("discourse-graphs.canvas.view.canvasOutline")
local constants = require("discourse-graphs.constants")
local errors = require("discourse-graphs.lib.errors")
local notice = require("discourse-graphs.lib.notice").notice
local openCanvases = require("discourse-graphs.canvas.view.openCanvases")
local tldraw = require("discourse-graphs.canvas.document.tldraw")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local INFO_NOTICE_MS = 3000
local ERROR_NOTICE_MS = 5000
local ZOOM_FACTOR = 1.5
local MIN_UNITS_PER_COLUMN = 1
local PREVIEW_FILETYPE = "discourse-graph-canvas"
local PREVIEW_NAME_PREFIX = "discourse-graph-canvas://"
local VIEW_AS_CANVAS_COMMAND = "ViewAsCanvas"
local VIEW_AS_CANVAS_HINT = "View as canvas: :ViewAsCanvas"
local RELATION_FEATURE = "Add discourse relation to canvas"
local HINT_NAMESPACE =
  vim.api.nvim_create_namespace("discourse-graphs-canvas-hint")

---@type table<string, boolean>
local isKeptAsMarkdown = {}

---@param params TldrawViewParams
function M.openVisualView(params)
  local canvasFile = addToCanvas.getCanvasFile(params)
  if not canvasFile then
    notice(tldraw.NOT_A_CANVAS_MESSAGE, INFO_NOTICE_MS)
    return
  end
  local path, writeError =
    openCanvases.writeVisualView({ plugin = params.plugin, file = canvasFile })
  if not path then
    notice(errors.message(writeError), ERROR_NOTICE_MS, vim.log.levels.ERROR)
    return
  end
  local _, openError = vim.ui.open(path)
  if openError then
    notice(openError, ERROR_NOTICE_MS, vim.log.levels.ERROR)
  end
end

local toggleMode = function(view)
  view.mode = view.mode == openCanvases.BOARD_MODE and openCanvases.OUTLINE_MODE
    or openCanvases.BOARD_MODE
  openCanvases.render(view)
end

local zoom = function(factor)
  return function(view)
    local current = view.unitsPerColumn or canvasBoard.DEFAULT_UNITS_PER_COLUMN
    view.unitsPerColumn = math.max(MIN_UNITS_PER_COLUMN, current * factor)
    view.isFit = false
    view.mode = openCanvases.BOARD_MODE
    openCanvases.render(view)
  end
end

local toggleFit = function(view)
  view.isFit = not view.isFit
  view.unitsPerColumn = nil
  view.mode = openCanvases.BOARD_MODE
  openCanvases.render(view)
end

local toViewParams = function(view)
  return {
    plugin = view.plugin,
    editor = { bufnr = view.bufnr, winid = vim.fn.bufwinid(view.bufnr) },
    file = view.file,
  }
end

local KEYMAPS = {
  {
    lhs = "<CR>",
    desc = "Open node or link",
    run = canvasItemActions.openItem,
  },
  {
    lhs = "i",
    desc = "Create discourse node",
    run = canvasItemActions.createNode,
  },
  {
    lhs = "o",
    desc = "Relations of this node",
    run = canvasItemActions.openRelations,
  },
  {
    lhs = "c",
    desc = "Convert to node or relation",
    run = canvasItemActions.convertItem,
  },
  { lhs = "m", desc = "Rename node", run = canvasItemActions.renameNode },
  { lhs = "l", desc = "Edit link", run = canvasItemActions.editLink },
  { lhs = "p", desc = "Add link to canvas", run = canvasItemActions.addLink },
  {
    lhs = "d",
    desc = "Remove shape from canvas",
    run = canvasItemActions.removeItem,
  },
  { lhs = "s", desc = "Switch between outline and board", run = toggleMode },
  { lhs = "+", desc = "Zoom in", run = zoom(1 / ZOOM_FACTOR) },
  { lhs = "-", desc = "Zoom out", run = zoom(ZOOM_FACTOR) },
  { lhs = "=", desc = "Fit board to window", run = toggleFit },
  { lhs = "R", desc = "Refresh canvas view", run = openCanvases.render },
  {
    lhs = "a",
    desc = "Add discourse node to canvas",
    run = function(view)
      addToCanvas.addDiscourseNode(toViewParams(view))
    end,
  },
  {
    lhs = "r",
    desc = RELATION_FEATURE,
    run = function(view)
      addToCanvas.addDiscourseRelation(toViewParams(view))
    end,
  },
  {
    lhs = "v",
    desc = "Open canvas visual view",
    run = function(view)
      M.openVisualView(toViewParams(view))
    end,
  },
  {
    lhs = "e",
    desc = "Switch to discourse markdown edit",
    run = function(view)
      M.setViewState({
        plugin = view.plugin,
        file = view.file,
        type = constants.VIEW_TYPE_MARKDOWN,
      })
    end,
  },
}

local setKeymaps = function(view)
  for _, keymap in ipairs(KEYMAPS) do
    vim.keymap.set(
      "n",
      keymap.lhs,
      errors.guard(keymap.desc, function()
        keymap.run(view)
      end),
      { buffer = view.bufnr, desc = keymap.desc, nowait = true }
    )
  end
end

local makePreviewBuffer = function(plugin, file)
  local bufnr = vim.api.nvim_create_buf(false, true)
  workspace.setViewSource(
    bufnr,
    { workspacePath = plugin.workspacePath, filePath = file.absolutePath }
  )
  vim.api.nvim_buf_set_name(bufnr, PREVIEW_NAME_PREFIX .. file.absolutePath)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].filetype = PREVIEW_FILETYPE
  return bufnr
end

local openPreview = function(plugin, file)
  local view = openCanvases.findView(file)
  if not view then
    view = {
      plugin = plugin,
      file = file,
      bufnr = makePreviewBuffer(plugin, file),
      mode = openCanvases.OUTLINE_MODE,
      isFit = false,
    }
    openCanvases.track(view)
    setKeymaps(view)
    vim.api.nvim_create_autocmd("BufWipeout", {
      buffer = view.bufnr,
      once = true,
      callback = errors.guard("Close canvas view", function()
        openCanvases.closeView(view)
      end),
    })
  end

  vim.api.nvim_win_set_buf(0, view.bufnr)
  vim.wo[0][0].wrap = false
  openCanvases.render(view)
  return view
end

local VIEW_SETTERS = {
  [constants.VIEW_TYPE_TLDRAW_DG_PREVIEW] = function(params)
    openPreview(params.plugin, params.file)
  end,
  [constants.VIEW_TYPE_MARKDOWN] = function(params)
    if not openCanvases.getView(vim.api.nvim_get_current_buf()) then
      return
    end
    isKeptAsMarkdown[params.file.absolutePath] = true
    vim.cmd.edit(vim.fn.fnameescape(params.file.absolutePath))
  end,
}

---@param params { plugin: DiscourseGraphPlugin, file: TFile, type: string }
function M.setViewState(params)
  local setView = VIEW_SETTERS[params.type]
  if not setView then
    errors.raise("invalidArgument", "Unknown view type")
  end
  setView(params)
end

local switchToCanvas = function(plugin, bufnr, file)
  local isActive = vim.api.nvim_get_current_buf() == bufnr and not vim.wo.diff
  if not isActive or isKeptAsMarkdown[file.absolutePath] then
    return
  end
  if openCanvases.isCanvasFile(file) then
    openPreview(plugin, file)
  end
end

local registerCanvasSwitch = function(plugin, bufnr, file)
  local group = vim.api.nvim_create_augroup(
    string.format("DiscourseGraphsCanvas%d", bufnr),
    { clear = true }
  )
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    buffer = bufnr,
    callback = vim.schedule_wrap(errors.guard("View as canvas", function()
      switchToCanvas(plugin, bufnr, file)
    end)),
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = group,
    buffer = bufnr,
    callback = function()
      isKeptAsMarkdown[file.absolutePath] = nil
    end,
  })
end

---@param plugin DiscourseGraphPlugin
---@param bufnr integer
function M.attach(plugin, bufnr)
  local file = workspace.getActiveFile(plugin, bufnr)
  if not file or not openCanvases.isCanvasFile(file) then
    return
  end
  registerCanvasSwitch(plugin, bufnr, file)
  vim.api.nvim_buf_create_user_command(
    bufnr,
    VIEW_AS_CANVAS_COMMAND,
    errors.guard("View as canvas", function()
      M.setViewState({
        plugin = plugin,
        file = file,
        type = constants.VIEW_TYPE_TLDRAW_DG_PREVIEW,
      })
    end),
    { desc = "View as canvas" }
  )
  vim.api.nvim_set_hl(
    0,
    canvasOutline.HINT_GROUP,
    { link = "Comment", default = true }
  )
  vim.api.nvim_buf_set_extmark(bufnr, HINT_NAMESPACE, 0, 0, {
    id = 1,
    virt_text = { { VIEW_AS_CANVAS_HINT, canvasOutline.HINT_GROUP } },
    virt_text_pos = "right_align",
  })
end

M.unload = openCanvases.closeAll

return M
