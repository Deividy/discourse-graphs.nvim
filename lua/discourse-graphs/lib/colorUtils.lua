local M = {}

local COLOR_HIGHLIGHT_PREFIX = "DgNodeTypeColor"
local HIGHLIGHT_COLOR = "^#(%x%x%x%x%x%x)$"

local COLOR_ARRAY = {
  "white",
  "red",
  "lightRed",
  "lightGreen",
  "green",
  "orange",
  "yellow",
  "lightBlue",
  "blue",
  "violet",
  "lightViolet",
  "grey",
  "black",
}
local COLOR_PALETTE = {
  white = "#ffffff",
  red = "#e03131",
  lightRed = "#ff8787",
  lightGreen = "#40c057",
  green = "#099268",
  orange = "#f76707",
  yellow = "#ffc078",
  lightBlue = "#4dabf7",
  blue = "#4263eb",
  violet = "#ae3ec9",
  lightViolet = "#e599f7",
  grey = "#adb5bd",
  black = "#1d1d1d",
}
local FALLBACK_COLOR = "#4263eb"
local BLACK_TEXT = "#000000"
local SHORT_HEX_LENGTH = 4
local HEX_LENGTHS = { [3] = true, [4] = true, [6] = true, [8] = true }
local MAX_CHANNEL = 255
local AAA_CONTRAST = 7.0
local AA_CONTRAST = 4.5
local SEARCH_PRECISION = 0.0001
local MAX_SEARCH_ITERATIONS = 24
local NEUTRAL_MAX_LIGHTNESS = 40
local LIGHT_BACKGROUND_LIGHTNESS = 85
local BACKGROUND_SOFTEN_AMOUNT = 0.12
local NUMBER = [[([+-]?\d*\.?\d+)]]
local ANGLE = NUMBER .. [[(deg|rad|grad|turn)?]]
local DEGREES_PER_UNIT = {
  grad = 360 / 400,
  turn = 360,
  rad = 360 / (2 * math.pi),
}
local COMMA = [[\s*,\s*]]
local ALPHA_AFTER_COMMA = [[\s*%(,\s*]] .. NUMBER .. [[\%?\s*)?\)$]]
local ALPHA_AFTER_SLASH = [[\s*%(/\s*]] .. NUMBER .. [[\%?\s*)?\)$]]

local makePattern = function(prefix, values, separator, alpha)
  return [[\v\c^]]
    .. prefix
    .. [[\(\s*]]
    .. table.concat(values, separator)
    .. alpha
end

local RGB_VALUES =
  { NUMBER .. [[(\%)?]], NUMBER .. [[(\%)?]], NUMBER .. [[(\%)?]] }
local HSL_VALUES = { ANGLE, NUMBER .. [[\%]], NUMBER .. [[\%]] }
local RGB_PATTERNS = {
  makePattern("rgba?", RGB_VALUES, COMMA, ALPHA_AFTER_COMMA),
  makePattern("rgba?", RGB_VALUES, [[\s+]], ALPHA_AFTER_SLASH),
}
local HSL_PATTERNS = {
  makePattern("hsla?", HSL_VALUES, COMMA, ALPHA_AFTER_COMMA),
  makePattern("hsla?", HSL_VALUES, [[\s+]], ALPHA_AFTER_SLASH),
}

---@class NodeTagColors
---@field baseColor string
---@field backgroundColor string
---@field textColor string

---@class Rgba
---@field r number
---@field g number
---@field b number
---@field a number

---@class Hsla
---@field h number
---@field s number
---@field l number
---@field a number

---@type table<string, { background: string, text: string }>
local pleasingColorCache = {}

local round = function(number)
  return math.floor(number + 0.5)
end

local clamp = function(number, min, max)
  return math.max(min, math.min(max, number))
end

local clampHue = function(degrees)
  local hue = math.fmod(degrees, 360)
  if hue > 0 then
    return hue
  end
  return hue + 360
end

local parseHexPair = function(hex, first, last)
  return tonumber(hex:sub(first, last), 16)
end

local parseHex = function(input)
  local hex = vim.trim(input):match("^#(%x+)$")
  if not hex or not HEX_LENGTHS[#hex] then
    return nil
  end
  if #hex <= SHORT_HEX_LENGTH then
    hex = hex:gsub("%x", "%0%0")
  end
  return {
    r = parseHexPair(hex, 1, 2),
    g = parseHexPair(hex, 3, 4),
    b = parseHexPair(hex, 5, 6),
    a = 1,
  }
end

local hsvaToRgba = function(hsva)
  local hue = hsva.h / 360 * 6
  local saturation = hsva.s / 100
  local value = hsva.v / 100
  local sector = math.floor(hue)
  local low = value * (1 - saturation)
  local falling = value * (1 - (hue - sector) * saturation)
  local rising = value * (1 - (1 - hue + sector) * saturation)
  local index = sector % 6 + 1
  return {
    r = MAX_CHANNEL * ({ value, falling, low, low, rising, value })[index],
    g = MAX_CHANNEL * ({ rising, value, value, falling, low, low })[index],
    b = MAX_CHANNEL * ({ low, low, rising, value, value, falling })[index],
    a = hsva.a,
  }
end

local fromHsl = function(hsl)
  local hue = clampHue(hsl.h)
  local lightness = clamp(hsl.l, 0, 100)
  local chroma = clamp(hsl.s, 0, 100)
    * (lightness < 50 and lightness or 100 - lightness)
    / 100
  return hsvaToRgba({
    h = hue,
    s = chroma > 0 and 2 * chroma / (lightness + chroma) * 100 or 0,
    v = lightness + chroma,
    a = 1,
  })
end

local matchColor = function(input, patterns)
  for _, pattern in ipairs(patterns) do
    local match = vim.fn.matchlist(input, pattern)
    if #match > 0 then
      return match
    end
  end
  return nil
end

local parseRgbString = function(input)
  local match = matchColor(input, RGB_PATTERNS)
  if not match or match[3] ~= match[5] or match[5] ~= match[7] then
    return nil
  end
  local toChannel = function(text)
    local scale = match[3] == "%" and MAX_CHANNEL / 100 or 1
    return clamp(tonumber(text) * scale, 0, MAX_CHANNEL)
  end
  return {
    r = toChannel(match[2]),
    g = toChannel(match[4]),
    b = toChannel(match[6]),
    a = 1,
  }
end

local parseHslString = function(input)
  local match = matchColor(input, HSL_PATTERNS)
  if not match then
    return nil
  end
  return fromHsl({
    h = tonumber(match[2]) * (DEGREES_PER_UNIT[match[3]:lower()] or 1),
    s = tonumber(match[4]),
    l = tonumber(match[5]),
  })
end

local parseColor = function(input)
  local text = vim.trim(input)
  return parseHex(text)
    or parseRgbString(text)
    or parseHslString(text)
    or { r = 0, g = 0, b = 0, a = 1 }
end

local findHueSector = function(rgba, max, delta)
  if delta == 0 then
    return 0
  end
  if max == rgba.r then
    return (rgba.g - rgba.b) / delta
  end
  if max == rgba.g then
    return 2 + (rgba.b - rgba.r) / delta
  end
  return 4 + (rgba.r - rgba.g) / delta
end

local toUnroundedHsl = function(rgba)
  local max = math.max(rgba.r, rgba.g, rgba.b)
  local delta = max - math.min(rgba.r, rgba.g, rgba.b)
  local sector = findHueSector(rgba, max, delta)
  local saturation = max ~= 0 and delta / max * 100 or 0
  local value = max / MAX_CHANNEL * 100
  local doubleLightness = (200 - saturation) * value / 100
  local hasSaturation = doubleLightness > 0 and doubleLightness < 200
  local span = doubleLightness <= 100 and doubleLightness
    or 200 - doubleLightness
  return {
    h = 60 * (sector < 0 and sector + 6 or sector),
    s = hasSaturation and saturation * value / 100 / span * 100 or 0,
    l = doubleLightness / 2,
    a = rgba.a,
  }
end

local toHsl = function(rgba)
  local hsl = toUnroundedHsl(rgba)
  return { h = round(hsl.h), s = round(hsl.s), l = round(hsl.l), a = hsl.a }
end

local toRgb = function(rgba)
  return {
    r = round(rgba.r),
    g = round(rgba.g),
    b = round(rgba.b),
    a = rgba.a,
  }
end

local toHex = function(rgba)
  local rounded = toRgb(rgba)
  return string.format("#%02x%02x%02x", rounded.r, rounded.g, rounded.b)
end

local linearize = function(channel)
  local ratio = channel / MAX_CHANNEL
  if ratio < 0.04045 then
    return ratio / 12.92
  end
  return ((ratio + 0.055) / 1.055) ^ 2.4
end

local getLuminance = function(rgba)
  return 0.2126 * linearize(rgba.r)
    + 0.7152 * linearize(rgba.g)
    + 0.0722 * linearize(rgba.b)
end

local contrast = function(rgba, other)
  local first = getLuminance(rgba)
  local second = getLuminance(toRgb(other))
  local lighter = math.max(first, second)
  local darker = math.min(first, second)
  return math.floor(100 * (lighter + 0.05) / (darker + 0.05)) / 100
end

local setLightness = function(rgba, lightness)
  local hsl = toHsl(rgba)
  return fromHsl({ h = hsl.h, s = hsl.s, l = clamp(lightness, 0, 100) })
end

local softenBg = function(rgba, amount)
  local hsl = toHsl(rgba)
  local saturation = hsl.l > LIGHT_BACKGROUND_LIGHTNESS and hsl.s * (1 - amount)
    or hsl.s
  return fromHsl({ h = hsl.h, s = clamp(saturation, 0, 100), l = hsl.l })
end

local searchNeutralTextForAA = function(background)
  local low = 0
  local high = NEUTRAL_MAX_LIGHTNESS
  local best = nil
  for _ = 1, MAX_SEARCH_ITERATIONS do
    local middle = (low + high) / 2
    local candidate = fromHsl({ h = 0, s = 0, l = middle })
    local ratio = contrast(background, candidate)
    if ratio >= AA_CONTRAST then
      best = { color = candidate, ratio = ratio }
      high = middle - SEARCH_PRECISION
    else
      low = middle + SEARCH_PRECISION
    end
    if math.abs(high - low) < SEARCH_PRECISION then
      break
    end
  end
  if best then
    return best
  end
  local black = parseColor(BLACK_TEXT)
  return { color = black, ratio = contrast(background, black) }
end

---@class SearchToneOptions
---@field target number
---@field lowL number
---@field highL number

local searchTone = function(seed, fixed, options)
  local low = options.lowL
  local high = options.highL
  local best = nil
  local fixedLightness = toHsl(fixed).l

  for _ = 1, MAX_SEARCH_ITERATIONS do
    local middle = (low + high) / 2
    local candidate = setLightness(seed, middle)
    local ratio = contrast(candidate, fixed)
    local isEnough = ratio >= options.target
    if isEnough and (not best or ratio < best.ratio) then
      best = { color = candidate, ratio = ratio }
    end

    local isLighter = toHsl(candidate).l > fixedLightness
    if isEnough == isLighter then
      low = middle + SEARCH_PRECISION
    else
      high = middle - SEARCH_PRECISION
    end

    if math.abs(high - low) < SEARCH_PRECISION then
      break
    end
  end

  return best
end

local findTextWithTargetContrast = function(textSeed, background)
  local maxTextLightness = math.min(60, toHsl(background).l - 5)
  for _, target in ipairs({ AAA_CONTRAST, AA_CONTRAST }) do
    local found = searchTone(textSeed, background, {
      target = target,
      lowL = 2,
      highL = maxTextLightness,
    })
    if found then
      return found.color, target
    end
  end
  return textSeed, AA_CONTRAST
end

local getPleasingColors = function(base)
  local hsl = toHsl(base)
  local backgroundLightness = math.max(88, math.min(94, math.max(hsl.l, 90)))
  local background = softenBg(
    fromHsl({ h = hsl.h, s = hsl.s, l = backgroundLightness }),
    BACKGROUND_SOFTEN_AMOUNT
  )
  local textLightness = math.max(8, math.min(50, hsl.l - 35))
  local textSeed = fromHsl({ h = hsl.h, s = hsl.s, l = textLightness })

  local text, target = findTextWithTargetContrast(textSeed, background)
  local ratio = contrast(background, text)

  if ratio < target then
    local found = searchTone(background, text, {
      target = target,
      lowL = math.max(toHsl(text).l + 5, 70),
      highL = 98,
    })
    if found then
      background = found.color
      ratio = found.ratio
    end
  end

  if ratio < AA_CONTRAST then
    local neutral = searchNeutralTextForAA(background)
    if neutral.ratio >= AA_CONTRAST then
      text = neutral.color
    end
  end

  return { background = toHex(background), text = toHex(text) }
end

local getCachedPleasingColors = function(baseColor)
  local cached = pleasingColorCache[baseColor]
  if cached then
    return cached
  end
  local colors = getPleasingColors(parseColor(baseColor))
  pleasingColorCache[baseColor] = colors
  return colors
end

---@param color? string
---@return string
function M.getColorHighlight(color)
  local hex = type(color) == "string" and color:match(HIGHLIGHT_COLOR)
  if not hex then
    return "Normal"
  end
  local group = COLOR_HIGHLIGHT_PREFIX .. hex:upper()
  vim.api.nvim_set_hl(0, group, { fg = "#" .. hex })
  return group
end

---@param nodeType DiscourseNode
---@param nodeIndex integer
---@return NodeTagColors
function M.getNodeTagColors(nodeType, nodeIndex)
  local customColor = nodeType.color or ""
  local isInPalette = nodeIndex >= 1 and nodeIndex <= #COLOR_ARRAY
  local paletteName = COLOR_ARRAY[isInPalette and nodeIndex or 1]
  local paletteColor = COLOR_PALETTE[paletteName]

  local baseColor = customColor ~= "" and customColor
    or paletteColor
    or FALLBACK_COLOR
  local colors = getCachedPleasingColors(baseColor)

  return {
    baseColor = baseColor,
    backgroundColor = colors.background,
    textColor = colors.text,
  }
end

return M
