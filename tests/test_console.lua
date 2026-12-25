local console = require("discourse-graphs.utils.console")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

T["console: each level writes to :messages"] = function()
  vim.cmd("messages clear")
  console.log("synced", 3)
  console.warn("will retry", "a.md")
  console.error("Failed:", { code = 500 })
  local messages = vim.api.nvim_exec2("messages", { output = true }).output
  eq(messages, "synced 3\nwill retry a.md\nFailed: { code = 500 }")
end

return T
