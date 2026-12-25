local colorUtils = require("discourse-graphs.utils.colorUtils")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

local UPSTREAM_COLORS = {
  ["#F2C123"] = { "#f9f0d2", "#5c4705" },
  ["#7DA13E"] = { "#e8efdc", "#58722c" },
  ["#DB134A"] = { "#f8d3dd", "#910d30" },
  ["#9E9E9E"] = { "#e6e6e6", "#4f4f4f" },
  ["#099268"] = { "#d2f9ed", "#02261c" },
  ["#8b4513"] = { "#f7e3d4", "#8b4513" },
  ["#f0f0f0"] = { "#f0f0f0", "#4f4f4f" },
  ["#000000"] = { "#e6e6e6", "#4f4f4f" },
  ["#abc"] = { "#e0e6eb", "#3b4f63" },
  ["#00ffff"] = { "#cffcfc", "#004d4d" },
}
local UPSTREAM_PALETTE = {
  { "#ffffff", "#f0f0f0", "#4f4f4f" },
  { "#e03131", "#f6d5d5", "#8a1515" },
  { "#ff8787", "#fccfcf", "#9e0000" },
  { "#40c057", "#daf1de", "#287736" },
  { "#099268", "#d2f9ed", "#02261c" },
  { "#f76707", "#fbe1d0", "#994005" },
  { "#ffc078", "#fce7cf", "#9e5400" },
  { "#4dabf7", "#d1e8fa", "#075697" },
  { "#4263eb", "#d3dbf8", "#0f298f" },
  { "#ae3ec9", "#edd9f2", "#6a237b" },
  { "#e599f7", "#f2d2f9", "#7a0c92" },
  { "#adb5bd", "#e3e6e8", "#464f58" },
  { "#1d1d1d", "#e6e6e6", "#4f4f4f" },
}

T["getNodeTagColors: a custom color gives upstream's colors"] = function()
  for color, expected in pairs(UPSTREAM_COLORS) do
    eq(colorUtils.getNodeTagColors({ color = color }, 1), {
      baseColor = color,
      backgroundColor = expected[1],
      textColor = expected[2],
    })
  end
end

T["getNodeTagColors: without a color the palette is used"] = function()
  for index, expected in ipairs(UPSTREAM_PALETTE) do
    eq(colorUtils.getNodeTagColors({}, index), {
      baseColor = expected[1],
      backgroundColor = expected[2],
      textColor = expected[3],
    })
  end
end

T["getNodeTagColors: outside the palette the first color is used"] = function()
  local first = colorUtils.getNodeTagColors({ color = "" }, 1)
  eq(colorUtils.getNodeTagColors({ color = "" }, 14), first)
  eq(colorUtils.getNodeTagColors({ color = "" }, 0), first)
end

T["getNodeTagColors: rgb and hsl strings are colors too"] = function()
  local expectedByColor = {
    ["rgb(66, 99, 235)"] = { "#d3dbf8", "#0f298f" },
    ["rgb(66 99 235 / 50%)"] = { "#d3dbf8", "#0f298f" },
    ["rgba(25.9%, 38.8%, 92.2%, 1)"] = { "#d3dbf8", "#0f298f" },
    ["RGB(300, -5, 10)"] = { "#fccfd1", "#9e0005" },
    ["hsl(228, 81%, 59%)"] = { "#d3dbf8", "#0f298f" },
    ["hsl(0.5turn 50% 40%)"] = { "#daf1f1", "#0a1f1f" },
    ["hsla(200grad, 50%, 40%, 0.3)"] = { "#daf1f1", "#0a1f1f" },
    ["hsl(-30, 120%, 40%)"] = { "#fccfe6", "#9e004f" },
    ["rgb(10%, 20, 30)"] = { "#e6e6e6", "#4f4f4f" },
  }
  for color, expected in pairs(expectedByColor) do
    eq(colorUtils.getNodeTagColors({ color = color }, 1), {
      baseColor = color,
      backgroundColor = expected[1],
      textColor = expected[2],
    })
  end
end

T["getNodeTagColors: a color name counts as black"] = function()
  eq(colorUtils.getNodeTagColors({ color = "tomato" }, 3), {
    baseColor = "tomato",
    backgroundColor = "#e6e6e6",
    textColor = "#4f4f4f",
  })
end

return T
