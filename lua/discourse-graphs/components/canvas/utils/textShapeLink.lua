local jsString = require("discourse-graphs.utils.jsString")

local M = {}

local LINK_PROTOCOLS = { http = true, https = true, mailto = true }
local HOST_PROTOCOLS = { http = true, https = true }
local FORBIDDEN_HOST_CHARS = '[%s"<>%^`{|}%%\\]'

---@class ParsedUrl
---@field protocol string
---@field host string
---@field path string
---@field query string

---@param value string
---@return ParsedUrl?
function M.parseUrl(value)
  local url = jsString.trim(value):gsub("[\r\n\t]", "")
  local protocol, rest = url:match("^(%a[%w+.%-]*):(.*)$")
  if not protocol then
    return nil
  end
  protocol = protocol:lower()
  local beforeQuery, query = rest:gsub("#.*$", ""):match("^([^?]*)%??(.*)$")
  local authority, path = beforeQuery:match("^//([^/]*)(.*)$")
  if HOST_PROTOCOLS[protocol] then
    authority, path = beforeQuery:match("^[/\\]*([^/\\]*)(.*)$")
    if authority == "" or authority:find(FORBIDDEN_HOST_CHARS) then
      return nil
    end
  end
  return {
    protocol = protocol,
    host = (authority or ""):lower(),
    path = path or beforeQuery,
    query = query,
  }
end

---@param value string
---@return boolean
function M.isAllowedTextLinkUrl(value)
  if value == "" then
    return true
  end
  local url = M.parseUrl(value)
  if not url then
    return false
  end
  return LINK_PROTOCOLS[url.protocol] == true
end

---@param shape table
---@return string
function M.getTextShapeLinkUrl(shape)
  local raw = type(shape.meta) == "table" and shape.meta.url or nil
  if type(raw) ~= "string" or not M.isAllowedTextLinkUrl(raw) then
    return ""
  end
  return jsString.trim(raw)
end

return M
