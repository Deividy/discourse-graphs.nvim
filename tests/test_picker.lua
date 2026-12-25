local helpers = dofile("tests/helpers.lua")
local config = require("discourse-graphs.config")
local picker = require("discourse-graphs.components.picker")

local eq = MiniTest.expect.equality

local ADAPTER_MODULE = "discourse-graphs.components.pickers.telescope"

local restore = function()
  package.loaded[ADAPTER_MODULE] = nil
  helpers.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local NODE_TYPES = {
  { id = "node_a", name = "Question" },
  { id = "node_b", name = "Claim" },
  { id = "node_c", name = "Evidence" },
}

local formatItem = function(nodeType)
  return nodeType.name
end

T["picker: without an adapter vim.ui.select shows the items"] = function()
  local shown = helpers.answerSelectWith({ 2 })
  local chosen, chosenIndex
  picker.select(NODE_TYPES, {
    prompt = "Select node type",
    formatItem = formatItem,
  }, function(item, index)
    chosen, chosenIndex = item, index
  end)
  eq(picker.getAdapterName(), "select")
  eq(shown, {
    {
      prompt = "Select node type",
      labels = { "Question", "Claim", "Evidence" },
    },
  })
  eq(chosen.id, "node_b")
  eq(chosenIndex, 2)
end

T["picker: a cancelled choice is nil"] = function()
  helpers.answerSelectWith({})
  local wasCalled, chosen = false, "unset"
  picker.select(NODE_TYPES, { formatItem = formatItem }, function(item)
    wasCalled, chosen = true, item
  end)
  eq(wasCalled, true)
  eq(chosen, nil)
end

T["picker: many items are toggled, then confirmed"] = function()
  local shown = helpers.answerSelectWith({ 3, 2, 1 })
  local chosen
  picker.selectMany(NODE_TYPES, {
    prompt = "Select node types",
    formatItem = formatItem,
    isSelected = function(nodeType)
      return nodeType.id == "node_a"
    end,
  }, function(items)
    chosen = items
  end)
  eq(shown[1].labels, {
    "Confirm (1 selected)",
    "[x] Question",
    "[ ] Claim",
    "[ ] Evidence",
  })
  eq(shown[3].labels, {
    "Confirm (1 selected)",
    "[ ] Question",
    "[x] Claim",
    "[ ] Evidence",
  })
  eq(vim.tbl_map(formatItem, chosen), { "Claim" })
end

T["picker: an adapter that is available takes over"] = function()
  local calls = {}
  package.loaded[ADAPTER_MODULE] = {
    isAvailable = function()
      return true
    end,
    select = function(items, options, onChoice)
      table.insert(calls, options.prompt)
      onChoice(items[1], 1)
    end,
  }
  local chosen
  picker.select(NODE_TYPES, { prompt = "Pick" }, function(item)
    chosen = item
  end)
  eq(picker.getAdapterName(), "telescope")
  eq(calls, { "Pick" })
  eq(chosen.id, "node_a")

  config.setup({ picker = "select" })
  eq(picker.getAdapterName(), "select")
  config.setup({ picker = "fzf-lua" })
  eq(picker.getAdapterName(), "select")
end

T["picker: an error in the callback is one notice"] = function()
  helpers.answerSelectWith({ 1 })
  local notices = helpers.captureNotices(function()
    picker.select(NODE_TYPES, { prompt = "Pick" }, function()
      error("boom")
    end)
  end)
  eq(#notices, 1)
  eq(notices[1]:find("Pick failed: ", 1, true), 1)
end

T["picker: input passes the prompt and the default"] = function()
  local seen
  vim.ui.input = function(options, onSubmit)
    seen = options
    onSubmit("typed")
  end
  local text
  picker.input({ prompt = "Content", default = "seed" }, function(value)
    text = value
  end)
  eq(seen, { prompt = "Content", default = "seed" })
  eq(text, "typed")
end

T["picker: the node type modal offers the configured types"] = function()
  local shown = helpers.answerSelectWith({ 4 })
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local chosen
  require("discourse-graphs.components.NodeTypeModal").open(
    plugin,
    function(nodeType)
      chosen = nodeType
    end
  )
  eq(shown[1].labels, { "Question", "Claim", "Evidence", "Source", "Issue" })
  eq(chosen.format, "@{content}")
end

return T
