local helpers = dofile("tests/helpers.lua")
local picker = require("discourse-graphs.components.picker")
local fzfLua = require("discourse-graphs.components.pickers.fzfLua")
local miniPick = require("discourse-graphs.components.pickers.miniPick")
local snacks = require("discourse-graphs.components.pickers.snacks")
local telescope = require("discourse-graphs.components.pickers.telescope")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local SCHEDULE_WAIT_MS = 1000
local NODE_TYPES = {
  { id = "node_a", name = "Question" },
  { id = "node_b", name = "Claim" },
}
local FILES = {
  node_a = { absolutePath = "/workspace/QUE - One.md" },
}

local formatItem = function(nodeType)
  return nodeType.name
end

local getFile = function(nodeType)
  return FILES[nodeType.id]
end

local OPTIONS = { prompt = "Select node type", formatItem = formatItem }
local OPTIONS_WITH_FILES = {
  prompt = "Open node",
  formatItem = formatItem,
  getFile = getFile,
}

local captureChoice = function()
  local choice = { count = 0 }
  return choice,
    function(item, index)
      choice.count = choice.count + 1
      choice.item = item
      choice.index = index
    end
end

local waitForChoice = function(choice)
  vim.wait(SCHEDULE_WAIT_MS, function()
    return choice.count > 0
  end)
end

T["pickers: none is available when no plugin is installed"] = function()
  eq(snacks.isAvailable(), false)
  eq(telescope.isAvailable(), false)
  eq(fzfLua.isAvailable(), false)
  eq(miniPick.isAvailable(), false)
  eq(picker.getAdapterName(), "select")
end

T["pickers: snacks gets text items and a select layout"] = function()
  local choice, onChoice = captureChoice()
  local pickerOptions = snacks.makePickerOptions(NODE_TYPES, OPTIONS, onChoice)
  eq(pickerOptions.items, {
    { idx = 1, text = "Question", item = NODE_TYPES[1] },
    { idx = 2, text = "Claim", item = NODE_TYPES[2] },
  })
  eq(pickerOptions.title, "Select node type")
  eq(pickerOptions.source, "select")
  eq(pickerOptions.format, "text")
  eq(pickerOptions.preview, nil)
  eq(pickerOptions.layout, { preset = "select" })

  local closeCount = 0
  local openPicker = {
    close = function()
      closeCount = closeCount + 1
      pickerOptions.on_close()
    end,
  }
  pickerOptions.actions.confirm(openPicker, pickerOptions.items[2])
  waitForChoice(choice)
  eq(closeCount, 1)
  eq(choice, { count = 1, item = NODE_TYPES[2], index = 2 })
end

T["pickers: snacks previews the file of an item"] = function()
  local choice, onChoice = captureChoice()
  local pickerOptions =
    snacks.makePickerOptions(NODE_TYPES, OPTIONS_WITH_FILES, onChoice)
  eq(pickerOptions.items[1].file, "/workspace/QUE - One.md")
  eq(pickerOptions.items[2].file, nil)
  eq(pickerOptions.preview, "file")
  eq(pickerOptions.layout, { preset = "default" })
  pickerOptions.on_close()
  pickerOptions.on_close()
  waitForChoice(choice)
  eq(choice, { count = 1 })
end

T["pickers: telescope gets entries with an ordinal and a path"] = function()
  eq(telescope.makeEntries(NODE_TYPES, OPTIONS_WITH_FILES), {
    {
      value = { item = NODE_TYPES[1], index = 1 },
      display = "Question",
      ordinal = "Question",
      path = "/workspace/QUE - One.md",
    },
    {
      value = { item = NODE_TYPES[2], index = 2 },
      display = "Claim",
      ordinal = "Claim",
    },
  })
  eq(telescope.makeEntries({ 7 }, {})[1].display, "7")
end

T["pickers: fzf-lua gets numbered lines it can map back"] = function()
  local lines = fzfLua.makeLines(
    { { name = "Question" }, { name = "Two\nlines" } },
    OPTIONS
  )
  eq(lines, { "1. Question", "2. Two lines" })
  eq(fzfLua.parseIndex(lines[2]), 2)
  eq(fzfLua.parseIndex("12. 3. Third"), 12)
  eq(fzfLua.parseIndex("no index"), nil)
  eq(fzfLua.parseIndex(nil), nil)
end

T["pickers: fzf-lua chooses on enter and cancels otherwise"] = function()
  local choice, onChoice = captureChoice()
  local fzfOptions = fzfLua.makeFzfOptions(NODE_TYPES, OPTIONS, onChoice)
  eq(fzfOptions.prompt, "Select node type> ")
  fzfOptions.actions.enter({ "2. Claim" })
  eq(choice, { count = 1, item = NODE_TYPES[2], index = 2 })
  fzfOptions.fn_selected(nil, {})
  vim.wait(SCHEDULE_WAIT_MS, function()
    return choice.count > 1
  end)
  eq(choice.count, 1)

  local cancelled, onCancel = captureChoice()
  fzfLua.makeFzfOptions(NODE_TYPES, {}, onCancel).fn_selected(nil, {})
  waitForChoice(cancelled)
  eq(cancelled, { count = 1 })
end

T["pickers: mini.pick gets items with text and a path"] = function()
  local startOptions = miniPick.makeStartOptions(NODE_TYPES, OPTIONS_WITH_FILES)
  eq(startOptions.source.name, "Open node")
  eq(startOptions.source.items, {
    {
      text = "Question",
      item = NODE_TYPES[1],
      index = 1,
      path = "/workspace/QUE - One.md",
    },
    { text = "Claim", item = NODE_TYPES[2], index = 2 },
  })
  eq(startOptions.source.choose(startOptions.source.items[1]), nil)
end

return T
