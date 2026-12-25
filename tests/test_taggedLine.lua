local taggedLine = require("discourse-graphs.utils.taggedLine")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

T["extractListPrefix: list markers keep their indent"] = function()
  eq(taggedLine.extractListPrefix("- item"), "- ")
  eq(taggedLine.extractListPrefix("  * item"), "  * ")
  eq(taggedLine.extractListPrefix("+   item"), "+   ")
  eq(taggedLine.extractListPrefix("12. item"), "12. ")
  eq(taggedLine.extractListPrefix("\t3) item"), "\t3) ")
  eq(taggedLine.extractListPrefix("- [ ] task"), "- [ ] ")
  eq(taggedLine.extractListPrefix("  - [x] task"), "  - [x] ")
  eq(taggedLine.extractListPrefix("- [X]  task"), "- [X]  ")
end

T["extractListPrefix: other lines have no prefix"] = function()
  eq(taggedLine.extractListPrefix("plain text"), "")
  eq(taggedLine.extractListPrefix("-not a list"), "")
  eq(taggedLine.extractListPrefix("1.not a list"), "")
  eq(taggedLine.extractListPrefix("- [y] unknown box"), "- ")
  eq(taggedLine.extractListPrefix(""), "")
end

T["titleFromTaggedLine: list markers and every tag are removed"] = function()
  eq(
    taggedLine.titleFromTaggedLine(
      "- Swallows migrate south in winter #clm-candidate"
    ),
    "Swallows migrate south in winter"
  )
  eq(
    taggedLine.titleFromTaggedLine(
      "- [ ] How heavy is a coconut? #que-candidate #todo"
    ),
    "How heavy is a coconut?"
  )
end

T["titleFromTaggedLine: a quote or heading marker goes first"] = function()
  eq(
    taggedLine.titleFromTaggedLine(
      "> A swallow weighs five ounces #evd-candidate"
    ),
    "A swallow weighs five ounces"
  )
  eq(taggedLine.titleFromTaggedLine("## Heading #clm-candidate"), "Heading")
  eq(taggedLine.titleFromTaggedLine("  >- nested #x"), "nested")
end

T["titleFromTaggedLine: seven hashes are not a heading marker"] = function()
  eq(taggedLine.titleFromTaggedLine("####### deep"), "deep")
  eq(taggedLine.titleFromTaggedLine("###### six"), "six")
end

T["titleFromTaggedLine: slashes and colons go, spaces collapse"] = function()
  eq(
    taggedLine.titleFromTaggedLine("1. a/b\\c: d   e #clm-candidate  f"),
    "abc d e f"
  )
  eq(taggedLine.titleFromTaggedLine("#only-a-tag"), "")
end

T["titleFromTaggedLine: spaces are the ones of JavaScript"] = function()
  local nbsp = "\194\160"
  eq(
    taggedLine.titleFromTaggedLine(
      "-" .. nbsp .. "a" .. nbsp .. " b #tag" .. nbsp .. "c"
    ),
    "a b c"
  )
  eq(taggedLine.extractListPrefix("1." .. nbsp .. "a"), "1." .. nbsp)
end

return T
