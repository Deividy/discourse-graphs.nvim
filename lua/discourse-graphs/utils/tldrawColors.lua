local M = {}

---@alias TldrawColorName
---| "black"
---| "grey"
---| "light-violet"
---| "violet"
---| "blue"
---| "light-blue"
---| "yellow"
---| "orange"
---| "green"
---| "light-green"
---| "light-red"
---| "red"
---| "white"

---@type TldrawColorName[]
M.TLDRAW_COLOR_NAMES = {
  "black",
  "grey",
  "light-violet",
  "violet",
  "blue",
  "light-blue",
  "yellow",
  "orange",
  "green",
  "light-green",
  "light-red",
  "red",
  "white",
}

---@type table<TldrawColorName, string>
M.TLDRAW_COLOR_LABELS = {
  black = "Black",
  grey = "Grey",
  ["light-violet"] = "Light Violet",
  violet = "Violet",
  blue = "Blue",
  ["light-blue"] = "Light Blue",
  yellow = "Yellow",
  orange = "Orange",
  green = "Green",
  ["light-green"] = "Light Green",
  ["light-red"] = "Light Red",
  red = "Red",
  white = "White",
}

---@type TldrawColorName
M.DEFAULT_TLDRAW_COLOR = "black"

---@type table<string, string>
M.COLOR_PALETTE = {
  black = "#1d1d1d",
  blue = "#4263eb",
  green = "#099268",
  grey = "#adb5bd",
  ["light-blue"] = "#4dabf7",
  ["light-green"] = "#40c057",
  ["light-red"] = "#ff8787",
  ["light-violet"] = "#e599f7",
  orange = "#f76707",
  red = "#e03131",
  violet = "#ae3ec9",
  white = "#ffffff",
  yellow = "#ffc078",
}

---@param color string?
---@return TldrawColorName
function M.toTldrawColor(color)
  if not color or color == "" then
    return M.DEFAULT_TLDRAW_COLOR
  end
  if vim.list_contains(M.TLDRAW_COLOR_NAMES, color) then
    return color
  end

  local hex = color:lower()
  for _, name in ipairs(M.TLDRAW_COLOR_NAMES) do
    if M.COLOR_PALETTE[name] == hex then
      return name
    end
  end
  return M.DEFAULT_TLDRAW_COLOR
end

return M
