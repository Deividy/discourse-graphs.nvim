local json = require("discourse-graphs.utils.json")
local nodeShape =
  require("discourse-graphs.components.canvas.shapes.DiscourseNodeShape")

local M = {}

M.BOOKMARK_WIDTH = 300
M.BOOKMARK_HEIGHT = 46

local toInt32 = function(value)
  return bit.tobit(value)
end

local getHashForString = function(text)
  local hash = 0
  for index = 1, #text do
    hash = toInt32(bit.lshift(hash, 5) - hash + text:byte(index))
  end
  return tostring(hash)
end

---@param url string
---@return string
function M.getAssetId(url)
  return "asset:" .. getHashForString(url)
end

---@param url string
---@return table
function M.buildBookmarkAssetRecord(url)
  return json.object({
    id = M.getAssetId(url),
    typeName = "asset",
    type = "bookmark",
    props = json.object({
      src = url,
      description = "",
      image = "",
      favicon = "",
      title = "",
    }, { "src", "description", "image", "favicon", "title" }),
    meta = json.object({}),
  }, { "id", "typeName", "type", "props", "meta" })
end

---@param params { id: string, x: number, y: number, index: string, parentId: string, url: string }
---@return table
function M.buildBookmarkShapeRecord(params)
  return json.object({
    id = params.id,
    typeName = "shape",
    type = "bookmark",
    x = params.x,
    y = params.y,
    rotation = 0,
    index = params.index,
    parentId = params.parentId,
    isLocked = false,
    opacity = 1,
    meta = json.object({}),
    props = json.object({
      url = params.url,
      w = M.BOOKMARK_WIDTH,
      h = M.BOOKMARK_HEIGHT,
      assetId = M.getAssetId(params.url),
    }, { "url", "w", "h", "assetId" }),
  }, nodeShape.CREATED_RECORD_KEYS)
end

return M
