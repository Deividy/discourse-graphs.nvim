local canvasOperations =
  require("discourse-graphs.components.canvas.utils.canvasOperations")
local errors = require("discourse-graphs.utils.errors")
local jsString = require("discourse-graphs.utils.jsString")
local json = require("discourse-graphs.utils.json")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")
local textShapeLink =
  require("discourse-graphs.components.canvas.utils.textShapeLink")

local M = {}

local TEXT_SHAPE_TYPE = "text"
local DEFAULT_PROTOCOL = "https://"
local DIALOG_TITLE = "Edit link"
local URL_HINT = "Enter a URL."
local INVALID_URL_MESSAGE = "Invalid URL"

---@param shape table
---@return string
function M.readLinkUrl(shape)
  if shape.type == TEXT_SHAPE_TYPE then
    return textShapeLink.getTextShapeLinkUrl(shape)
  end
  local storedUrl = type(shape.props) == "table" and shape.props.url or nil
  local url = type(storedUrl) == "string" and jsString.trim(storedUrl) or ""
  return textShapeLink.isAllowedTextLinkUrl(url) and url or ""
end

---@param shape table
---@return boolean
function M.canEditLink(shape)
  return shape.type == TEXT_SHAPE_TYPE
    or (type(shape.props) == "table" and type(shape.props.url) == "string")
end

local toSafeUrl = function(url)
  if textShapeLink.isAllowedTextLinkUrl(url) then
    return url
  end
  local withProtocol = DEFAULT_PROTOCOL .. url
  local isValid = textShapeLink.isAllowedTextLinkUrl(withProtocol)
  return isValid and withProtocol or nil
end

local dropPrefilledProtocol = function(url)
  return (url:gsub("^https?://(https?://)", "%1"))
end

local setLinkUrl = function(shape, url)
  if shape.type ~= TEXT_SHAPE_TYPE then
    shape.props.url = url
    return
  end
  shape.meta = json.isObject(shape.meta) and shape.meta or json.object({})
  shape.meta.url = url
end

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, shape: table, onChange?: fun(shapeId: string) }
function M.open(params)
  local shape = params.shape
  if not M.canEditLink(shape) then
    return
  end
  local currentUrl = M.readLinkUrl(shape)
  picker.input({
    prompt = string.format("%s: %s ", DIALOG_TITLE, URL_HINT),
    default = currentUrl,
  }, function(text)
    if not text then
      return
    end
    local url = toSafeUrl(dropPrefilledProtocol(text))
    if not url then
      notice(INVALID_URL_MESSAGE)
      return
    end
    if url == currentUrl then
      return
    end
    local result = canvasOperations.updateShape({
      plugin = params.plugin,
      canvasFile = params.canvasFile,
      shapeId = shape.id,
      change = function(stored)
        setLinkUrl(stored, url)
      end,
    })
    if result.error then
      notice(errors.message(result.error))
    end
    if params.onChange then
      params.onChange(shape.id)
    end
  end)
end

return M
