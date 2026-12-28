local helpers = dofile("tests/helpers.lua")
local tripleMatching = require("discourse-graphs.import.tripleMatching")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

T["triple matching: names match as JavaScript folds them"] = function()
  eq(
    tripleMatching.matchNodeTypes(
      { name = "\194\160ÉVIDENCE" },
      { name = "évidence" }
    ),
    "name"
  )
end

return T
