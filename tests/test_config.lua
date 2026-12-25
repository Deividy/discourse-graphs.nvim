local helpers = dofile("tests/helpers.lua")
local config = require("discourse-graphs.config")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local LOCAL_SUPABASE_URL = "http://127.0.0.1:54321"

local codeOf = function(run)
  local ok, err = pcall(run)
  eq(ok, false)
  return err.code
end

T["config: it works with no setup at all"] = function()
  local options = config.get()
  eq(options.workspacePath, nil)
  eq(options.picker, "auto")
  eq(options.attach, true)
  eq(options.discourseContextView, { side = "right", width = 40 })
  eq(options.supabaseUrl, nil)
  eq(options.supabasePublishableKey, nil)
  eq(options.nextApiRoot, nil)
end

T["config: setup wins over vim.g, which wins over the defaults"] = function()
  vim.g.discourse_graphs = {
    picker = "telescope",
    discourseContextView = { width = 50 },
  }
  eq(config.get().picker, "telescope")
  eq(config.get().discourseContextView, { side = "right", width = 50 })

  require("discourse-graphs").setup({ picker = "select", workspacePath = "/v" })
  eq(config.get().picker, "select")
  eq(config.get().workspacePath, "/v")
  eq(config.get().discourseContextView.width, 50)
end

T["config: a wrong option is refused with a code"] = function()
  local samples = {
    { workspacePath = 1 },
    { picker = "dmenu" },
    { attach = "yes" },
    { unknownOption = true },
    { discourseContextView = { side = "top" } },
    { discourseContextView = { height = 3 } },
    { supabaseUrl = 54321 },
  }
  for _, options in ipairs(samples) do
    eq(
      codeOf(function()
        config.setup(options)
      end),
      "invalidConfig"
    )
  end
  eq(config.get().picker, "auto")

  vim.g.discourse_graphs = { picker = "dmenu" }
  eq(codeOf(config.get), "invalidConfig")
end

T["config: sync has no backend until all three values are set"] = function()
  local supabaseConfig, err = config.getSupabaseConfig()
  eq(supabaseConfig, nil)
  eq(err.code, "notConfigured")

  config.setup({ supabaseUrl = LOCAL_SUPABASE_URL })
  eq(config.getSupabaseConfig(), nil)

  config.setup({
    supabaseUrl = LOCAL_SUPABASE_URL,
    supabasePublishableKey = "local-publishable-key",
    nextApiRoot = "http://127.0.0.1:3000/api",
  })
  eq(config.getSupabaseConfig(), {
    supabaseUrl = LOCAL_SUPABASE_URL,
    supabasePublishableKey = "local-publishable-key",
    nextApiRoot = "http://127.0.0.1:3000/api",
  })
end

return T
