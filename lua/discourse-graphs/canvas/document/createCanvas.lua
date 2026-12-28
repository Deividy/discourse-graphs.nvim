local constants = require("discourse-graphs.constants")
local errors = require("discourse-graphs.lib.errors")
local fileUtils = require("discourse-graphs.host.file")
local notice = require("discourse-graphs.lib.notice").notice
local tldraw = require("discourse-graphs.canvas.document.tldraw")
local TldrawView = require("discourse-graphs.canvas.view.TldrawView")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local CANVAS_FILENAME_DATE_FORMAT = "%Y-%m-%d-%H%M"

---@param plugin DiscourseGraphPlugin
---@return TFile?
function M.createCanvas(plugin)
  local filename =
    string.format("Canvas-%s", os.date(CANVAS_FILENAME_DATE_FORMAT))
  local folderpath = plugin.settings.canvasFolderPath

  local _, folderError = fileUtils.checkAndCreateFolder(plugin, folderpath)
  if folderError then
    notice(errors.message(folderError))
    return nil
  end
  local fname = fileUtils.getNewUniqueFilepath({
    plugin = plugin,
    filename = filename .. ".md",
    folderpath = folderpath,
  })

  local content = tldraw.createEmptyTldrawContent(constants.FORMAT_VERSION)
  local file, createError = workspace.create(plugin, fname, content)
  if not file then
    notice(errors.message(createError))
    return nil
  end

  vim.cmd.edit(vim.fn.fnameescape(file.absolutePath))
  TldrawView.setViewState({
    plugin = plugin,
    file = file,
    type = constants.VIEW_TYPE_TLDRAW_DG_PREVIEW,
  })
  return file
end

return M
