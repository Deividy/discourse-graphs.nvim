local jsString = require("discourse-graphs.utils.jsString")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

local NO_BREAK_SPACE = "\194\160"
local IDEOGRAPHIC_SPACE = "\227\128\128"
local BYTE_ORDER_MARK = "\239\187\191"
local ZERO_WIDTH_SPACE = "\226\128\139"
local COMBINING_ACUTE = "\204\129"

local sortNames = function(names)
  return jsString.sortStable(names, jsString.localeCompare)
end

T["jsString: trim removes every JavaScript whitespace character"] = function()
  local padding = NO_BREAK_SPACE .. "\t" .. IDEOGRAPHIC_SPACE .. BYTE_ORDER_MARK
  eq(jsString.trim(padding .. "a b" .. padding), "a b")
  eq(jsString.trim(padding), "")
  eq(jsString.trim(ZERO_WIDTH_SPACE .. "a"), ZERO_WIDTH_SPACE .. "a")
end

T["jsString: isWhitespace knows the characters of the \\s class"] = function()
  eq(jsString.isWhitespace(" "), true)
  eq(jsString.isWhitespace(NO_BREAK_SPACE), true)
  eq(jsString.isWhitespace(BYTE_ORDER_MARK), true)
  eq(jsString.isWhitespace(ZERO_WIDTH_SPACE), false)
  eq(jsString.isWhitespace("a"), false)
  eq(jsString.isWhitespace(""), false)
end

T["jsString: collapseWhitespace turns each run into one space"] = function()
  eq(jsString.collapseWhitespace(" a \n" .. NO_BREAK_SPACE .. "b"), " a b")
  eq(jsString.collapseWhitespace("à" .. IDEOGRAPHIC_SPACE .. " é"), "à é")
end

T["jsString: toLowerCase folds letters outside ASCII"] = function()
  eq(jsString.toLowerCase("QUESTÃO"), "questão")
  eq(jsString.toLowerCase("ЁЖ ŁÓDŹ"), "ёж łódź")
  eq(jsString.toLowerCase("ΟΔΟΣ ΣΑΣ"), "οδος σας")
  eq(jsString.toLowerCase("ŉΣ"), "ŉς")
  eq(jsString.toLowerCase("aΣŉ"), "aσŉ")
  eq(jsString.toLowerCase("A\226\128\139Σ"), "a\226\128\139ς")
  eq(jsString.toLowerCase("İ"), "i\204\135")
end

T["jsString: localeCompare puts punctuation before digits"] = function()
  eq(
    sortNames({ "b", "1 x", "[[CLM]] - x", "A", "a", "_z", "é", "f", "e" }),
    { "_z", "[[CLM]] - x", "1 x", "a", "A", "b", "e", "é", "f" }
  )
end

T["jsString: localeCompare ranks accents above case"] = function()
  eq(
    sortNames({ "Résumé", "resume", "Resume", "résumé", "resumé" }),
    { "resume", "Resume", "resumé", "résumé", "Résumé" }
  )
  eq(sortNames({ "az", "æ", "ae", "ad" }), { "ad", "ae", "æ", "az" })
end

T["jsString: localeCompare returns -1, 0 or 1"] = function()
  eq(jsString.localeCompare("a", "b"), -1)
  eq(jsString.localeCompare("b", "a"), 1)
  eq(jsString.localeCompare("a", "a"), 0)
  eq(jsString.localeCompare("é", "e" .. COMBINING_ACUTE), 0)
  eq(jsString.localeCompare("", "a"), -1)
end

T["jsString: sortStable keeps the order of equal items"] = function()
  local items = {}
  for index = 1, 25 do
    table.insert(items, { rank = index % 3, index = index })
  end
  local sorted = jsString.sortStable(items, function(a, b)
    return a.rank - b.rank
  end)
  eq(sorted, items)
  for position = 2, #sorted do
    local previous, item = sorted[position - 1], sorted[position]
    local isOrdered = previous.rank < item.rank
      or (previous.rank == item.rank and previous.index < item.index)
    eq(isOrdered, true)
  end
end

return T
