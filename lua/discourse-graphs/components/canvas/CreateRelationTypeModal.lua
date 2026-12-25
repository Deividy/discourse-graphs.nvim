local console = require("discourse-graphs.utils.console")
local jsString = require("discourse-graphs.utils.jsString")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local tldrawColors = require("discourse-graphs.utils.tldrawColors")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local MODAL_TITLE = "Add relation type"
local LABEL_PLACEHOLDER = "Label (e.g., supports)"
local COMPLEMENT_PLACEHOLDER = "Complement (e.g., is supported by)"
local SAVE_ERROR_MESSAGE = "Couldn't save the relation type. Try again."

---@class RelationTypeFields
---@field label string
---@field complement string
---@field color TldrawColorName

---@class CreateRelationTypeParams
---@field getRelationTypes fun(): DiscourseRelationType[]
---@field onSubmit fun(fields: RelationTypeFields)
---@field onClose? fun()

local getError = function(fields, relationTypes)
  if fields.label == "" then
    return "Label is required"
  end
  if fields.complement == "" then
    return "Complement is required"
  end
  local candidate = vim.tbl_extend("force", { id = "new" }, fields)
  local candidates =
    vim.list_extend(vim.list_slice(relationTypes), { candidate })
  return typeUtils.getRelationTypeErrors(candidates)[#candidates]
end

local close = function(params)
  if params.onClose then
    params.onClose()
  end
end

local askFor = function(placeholder, default, params, onText)
  picker.input({
    prompt = string.format("%s: %s: ", MODAL_TITLE, placeholder),
    default = default,
  }, function(text)
    if not text then
      close(params)
      return
    end
    onText(text)
  end)
end

local askForColor = function(params, onColor)
  local others = vim.tbl_filter(function(color)
    return color ~= tldrawColors.DEFAULT_TLDRAW_COLOR
  end, tldrawColors.TLDRAW_COLOR_NAMES)
  local colors = vim.list_extend({ tldrawColors.DEFAULT_TLDRAW_COLOR }, others)
  picker.select(colors, {
    prompt = "Color",
    formatItem = function(color)
      return tldrawColors.TLDRAW_COLOR_LABELS[color]
    end,
  }, function(color)
    if not color then
      close(params)
      return
    end
    onColor(color)
  end)
end

local openForm
local handleSubmit = function(params, fields)
  local trimmed = {
    label = jsString.trim(fields.label),
    complement = jsString.trim(fields.complement),
    color = fields.color,
  }
  local message = getError(trimmed, params.getRelationTypes())
  if message then
    notice(message)
    openForm(params, fields)
    return
  end
  local ok, err = pcall(params.onSubmit, trimmed)
  if not ok then
    console.error(SAVE_ERROR_MESSAGE, err)
    notice(SAVE_ERROR_MESSAGE)
    openForm(params, fields)
    return
  end
  close(params)
end

openForm = function(params, fields)
  askFor(LABEL_PLACEHOLDER, fields.label, params, function(label)
    askFor(COMPLEMENT_PLACEHOLDER, fields.complement, params, function(text)
      askForColor(params, function(color)
        handleSubmit(
          params,
          { label = label, complement = text, color = color }
        )
      end)
    end)
  end)
end

---@param params CreateRelationTypeParams
function M.open(params)
  openForm(params, { label = "", complement = "" })
end

return M
