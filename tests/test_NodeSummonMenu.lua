local helpers = dofile("tests/helpers.lua")
local NodeSummonMenu = require("discourse-graphs.components.NodeSummonMenu")
local editorUtils = require("discourse-graphs.utils.editor")
local nodeSummonExtension =
  require("discourse-graphs.utils.nodeSummonExtension")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local CLAIM_TITLE = "CLM - Swallows can carry coconuts"
local QUESTION_TITLE = "QUE - What is the airspeed of an unladen swallow"
local EVIDENCE_TITLE =
  "EVD - A five ounce bird cannot carry a one pound coconut"
local QUESTION_TYPE_ID = "node_fX2kQ9wLr7TzN0aVbY3cD"
local REQUEST_TIMEOUT_MS = 2000
local FIRST_BODY_LINE = 4

local child = MiniTest.new_child_neovim()

local restore = function()
  if child.is_running() then
    child.lua("helpers.cleanup()")
    child.stop()
  end
  NodeSummonMenu.closeNodeSummonMenu()
  for _, client in ipairs(vim.lsp.get_clients()) do
    client:stop()
  end
  vim.cmd.stopinsert()
  helpers.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local openNote = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local bufnr = helpers.editFile(plugin.workspacePath .. "/Notes/Plain note.md")
  return plugin, bufnr
end

local setBodyLine = function(bufnr, text)
  vim.api.nvim_buf_set_lines(bufnr, FIRST_BODY_LINE, -1, false, { text })
  vim.api.nvim_win_set_cursor(0, { FIRST_BODY_LINE + 1, #text })
end

local openMenuAt = function(plugin, bufnr, text, trigger)
  setBodyLine(bufnr, text)
  return NodeSummonMenu.openNodeSummonMenu({
    plugin = plugin,
    editor = editorUtils.getActiveEditor(),
    triggerFrom = { line = FIRST_BODY_LINE, ch = #text - #trigger },
    trigger = trigger,
  })
end

local readMenu = function(menu)
  return vim.api.nvim_buf_get_lines(menu.menuBufnr, 0, -1, false)
end

local startChild = function(nodeSearchTrigger)
  child.restart({ "-u", "scripts/minimal_init.lua", "--noplugin" })
  child.lua(
    [[
      local nodeSearchTrigger = ...
      helpers = dofile("tests/helpers.lua")
      NodeSummonMenu =
        require("discourse-graphs.components.NodeSummonMenu")
      plugin = helpers.getPlugin(helpers.makeWorkspace())
      plugin.settings.nodeSearchTrigger = nodeSearchTrigger
      bufnr = helpers.editFile(plugin.workspacePath .. "/Notes/Plain note.md")
      require("discourse-graphs.utils.nodeSummonExtension").attach(
        plugin,
        bufnr
      )
      setBodyLine = function(text)
        vim.api.nvim_buf_set_lines(bufnr, 4, -1, false, { text })
        vim.api.nvim_win_set_cursor(0, { 5, #text })
      end
      readBody = function()
        return vim.api.nvim_buf_get_lines(bufnr, 4, -1, false)
      end
      readMenu = function()
        local menu = NodeSummonMenu.getActiveNodeSummonMenu()
        if not menu then
          return vim.NIL
        end
        return vim.api.nvim_buf_get_lines(menu.menuBufnr, 0, -1, false)
      end
    ]],
    { nodeSearchTrigger or "@" }
  )
end

local setChildLine = function(text)
  child.lua("setBodyLine(...)", { text })
end

local readChildBody = function()
  return child.lua_get("readBody()")
end

local readChildMenu = function()
  return child.lua_get("readMenu()")
end

local isChildMenuOpen = function()
  return readChildMenu() ~= vim.NIL
end

T["summon: the menu groups every node under its type"] = function()
  local plugin, bufnr = openNote()
  local menu = openMenuAt(plugin, bufnr, "See @", "@")
  eq(readMenu(menu), {
    "● QUESTION",
    "  " .. QUESTION_TITLE,
    "● CLAIM",
    "  CLM - Imported claim",
    "  " .. CLAIM_TITLE,
    "● EVIDENCE",
    "  " .. EVIDENCE_TITLE,
    "● SOURCE",
    "  @python1975Grail",
  })
  eq(NodeSummonMenu.getActiveNodeSummonMenu(), menu)
  eq(vim.api.nvim_win_get_config(menu.menuWinid).focusable, false)
  eq(vim.api.nvim_get_current_buf(), bufnr)
end

T["summon: a query narrows the groups"] = function()
  local plugin, bufnr = openNote()
  local menu = openMenuAt(plugin, bufnr, "See @", "@")
  NodeSummonMenu.setQuery(menu, "coconut")
  eq(readMenu(menu), {
    "● CLAIM",
    "  " .. CLAIM_TITLE,
    "● EVIDENCE",
    "  " .. EVIDENCE_TITLE,
  })
  NodeSummonMenu.setQuery(menu, "zzz")
  eq(readMenu(menu), { "No matching nodes" })
end

T["summon: moving wraps around the items"] = function()
  local plugin, bufnr = openNote()
  local menu = openMenuAt(plugin, bufnr, "See @", "@")
  eq(menu.activeIndex, 1)
  NodeSummonMenu.move(menu, -1)
  eq(menu.activeIndex, 5)
  eq(vim.api.nvim_win_get_cursor(menu.menuWinid)[1], 9)
  NodeSummonMenu.move(menu, 1)
  eq(menu.activeIndex, 1)
  NodeSummonMenu.move(menu, 1)
  eq(menu.activeIndex, 2)
  eq(vim.api.nvim_win_get_cursor(menu.menuWinid)[1], 4)
end

T["summon: the filter panel applies each choice at once"] = function()
  local plugin, bufnr = openNote()
  local menu = openMenuAt(plugin, bufnr, "See @", "@")
  local pressKey = function(key)
    vim.fn.maparg(key, "i", false, true).callback()
  end
  eq(vim.api.nvim_win_get_config(menu.menuWinid).title, {
    { " <C-f> Filter by type ", "DgSummonMuted" },
  })
  pressKey("<C-f>")
  eq(vim.list_slice(readMenu(menu), 1, 6), {
    "[x] ● Question",
    "[x] ● Claim",
    "[x] ● Evidence",
    "[x] ● Source",
    "[x] ● Issue",
    "● QUESTION",
  })
  pressKey("<CR>")
  eq(#menu.selectedNodeTypeIds, 4)
  eq(readMenu(menu)[1], "Clear filter (4)")
  eq(readMenu(menu)[7], "● CLAIM")

  pressKey("<Down>")
  pressKey("<Down>")
  pressKey("<Up>")
  pressKey("<Up>")
  pressKey("<C-o>")
  eq(menu.selectedNodeTypeIds, { QUESTION_TYPE_ID })
  eq(menu.isFilterOpen, false)
  eq(readMenu(menu), { "● QUESTION", "  " .. QUESTION_TITLE })
  eq(vim.api.nvim_win_get_config(menu.menuWinid).title[1][2], "DgSummonActive")
end

T["summon: its keys are gone once it closes"] = function()
  local plugin, bufnr = openNote()
  vim.keymap.set("i", "<C-n>", "<Nop>", { buffer = bufnr, desc = "mine" })
  local menu = openMenuAt(plugin, bufnr, "See @", "@")
  local readMapping = function(key)
    return vim.fn.maparg(key, "i", false, true)
  end
  eq(readMapping("<CR>").buffer, 1)
  eq(readMapping("<C-n>").desc, nil)
  NodeSummonMenu.close(menu)
  eq(readMapping("<CR>"), {})
  eq(readMapping("<Down>"), {})
  eq(readMapping("<C-n>").desc, "mine")
  NodeSummonMenu.close(menu)
end

T["summon: typing the trigger opens the menu and Enter links"] = function()
  startChild()
  setChildLine("See ")
  child.type_keys("A", "@")
  eq(#readChildMenu(), 9)
  eq(
    child.lua_get("NodeSummonMenu.getActiveNodeSummonMenu().triggerFrom"),
    { line = FIRST_BODY_LINE, ch = 4 }
  )
  child.type_keys("a", "i", "r", "s", "p")
  eq(readChildMenu(), { "● QUESTION", "  " .. QUESTION_TITLE })
  child.type_keys("<CR>", " ", "d", "o", "n", "e")
  eq(readChildBody(), { "See [[" .. QUESTION_TITLE .. "]] done" })
  eq(isChildMenuOpen(), false)
  eq(child.fn.maparg("<CR>", "i"), "")
end

T["summon: the arrow keys move the choice while typing"] = function()
  startChild()
  setChildLine("")
  child.type_keys("A", "@", "c", "o", "c", "o", "n", "u", "t")
  eq(#readChildMenu(), 4)
  child.type_keys("<Down>")
  eq(child.lua_get("NodeSummonMenu.getActiveNodeSummonMenu().activeIndex"), 2)
  child.type_keys("<Down>", "<Up>", "<CR>")
  eq(readChildBody(), { "[[" .. EVIDENCE_TITLE .. "]]" })
end

T["summon: an address or a code span does not open the menu"] = function()
  startChild()
  setChildLine("mail me")
  child.type_keys("A", "@")
  eq(isChildMenuOpen(), false)
  child.type_keys("<Esc>")

  setChildLine("see `code ` here")
  child.api.nvim_win_set_cursor(0, { FIRST_BODY_LINE + 1, 9 })
  child.type_keys("a", "@")
  eq(readChildBody(), { "see `code @` here" })
  eq(isChildMenuOpen(), false)
  child.type_keys("<Esc>")

  setChildLine("prose ")
  child.type_keys("A", "@")
  eq(isChildMenuOpen(), true)
end

T["summon: a space after the trigger closes the menu"] = function()
  startChild()
  setChildLine("meet ")
  child.type_keys("A", "@")
  eq(isChildMenuOpen(), true)
  child.type_keys(" ")
  eq(isChildMenuOpen(), false)
  child.type_keys("t", "h", "e")
  eq(isChildMenuOpen(), false)
  eq(readChildBody(), { "meet @ the" })
end

T["summon: Escape and leaving insert mode close the menu"] = function()
  startChild()
  setChildLine("")
  child.type_keys("A", "@", "<Esc>")
  eq(isChildMenuOpen(), false)
  eq(child.api.nvim_get_mode().mode, "n")
  child.type_keys("A", " ", "@")
  eq(isChildMenuOpen(), true)
  child.type_keys("<C-c>")
  eq(isChildMenuOpen(), false)
  eq(child.api.nvim_get_mode().mode, "n")
end

T["summon: deleting the trigger closes the menu"] = function()
  startChild()
  setChildLine("")
  child.type_keys("A", "@", "c")
  eq(isChildMenuOpen(), true)
  child.type_keys("<BS>")
  eq(isChildMenuOpen(), true)
  child.type_keys("<BS>")
  eq(isChildMenuOpen(), false)
end

T["summon: Enter with no match closes and breaks the line"] = function()
  startChild()
  setChildLine("")
  child.type_keys("A", "@", "z", "z", "z")
  eq(readChildMenu(), { "No matching nodes" })
  child.type_keys("<CR>", "n", "e", "x", "t")
  eq(readChildBody(), { "@zzz", "next" })
  eq(isChildMenuOpen(), false)
end

T["summon: an empty trigger disables the menu"] = function()
  startChild("")
  setChildLine("prose ")
  child.type_keys("A", "@")
  eq(isChildMenuOpen(), false)
end

T["summon: text typed before the trigger moves it along"] = function()
  startChild()
  setChildLine("See ")
  child.type_keys("A", "@", "a", "i", "r", "s", "p")
  child.api.nvim_buf_set_text(0, 0, 0, 0, 0, { "new line", "" })
  child.api.nvim_buf_set_text(
    0,
    FIRST_BODY_LINE + 1,
    0,
    FIRST_BODY_LINE + 1,
    0,
    { "Now: " }
  )
  child.type_keys("e")
  eq(
    child.lua_get("NodeSummonMenu.getActiveNodeSummonMenu().triggerFrom"),
    { line = FIRST_BODY_LINE + 1, ch = 9 }
  )
  child.type_keys("<CR>")
  eq(child.api.nvim_get_current_line(), "Now: See [[" .. QUESTION_TITLE .. "]]")
end

T["summon: a menu left open elsewhere does not block this one"] = function()
  startChild()
  child.lua([[
    local other = helpers.editFile(plugin.workspacePath .. "/Notes/Other.md")
    NodeSummonMenu.openNodeSummonMenu({
      plugin = plugin,
      editor = require("discourse-graphs.utils.editor").getActiveEditor(),
      triggerFrom = { line = 0, ch = 0 },
      trigger = "",
    })
    vim.cmd("noautocmd buffer! " .. bufnr)
  ]])
  setChildLine("See ")
  child.type_keys("A", "@")
  eq(
    child.lua_get(
      "NodeSummonMenu.getActiveNodeSummonMenu().editor.bufnr == bufnr"
    ),
    true
  )
end

T["summon: a longer trigger opens once it is typed whole"] = function()
  startChild(";;")
  setChildLine("prose ")
  child.type_keys("A", ";")
  eq(isChildMenuOpen(), false)
  child.type_keys(";")
  eq(isChildMenuOpen(), true)
  child.type_keys("g", "r", "a", "i", "l", "<CR>")
  eq(readChildBody(), { "prose [[@python1975Grail]]" })
end

T["summon: the command searches from the cursor"] = function()
  startChild()
  setChildLine("Read  first")
  child.api.nvim_win_set_cursor(0, { FIRST_BODY_LINE + 1, 5 })
  child.cmd("DiscourseGraphs insert-node-link")
  eq(child.lua_get("NodeSummonMenu.getActiveNodeSummonMenu().trigger"), "")
  eq(child.api.nvim_get_mode().mode, "i")
  child.type_keys("g", "r", "a", "i", "l")
  eq(readChildMenu(), { "● SOURCE", "  @python1975Grail" })
  child.type_keys("<CR>")
  eq(readChildBody(), { "Read [[@python1975Grail]] first" })
end

T["summon: frontmatter, code, links and math are not prose"] = function()
  local _, bufnr = openNote()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
    "---",
    "title: Plain note",
    "---",
    "Prose with `code` and more",
    "```lua",
    "local inside = true",
    "```",
    "A [[wiki link]] and [text](https://example.org) here",
    "Costs $5 and math $x + y$ end",
    "Hidden %%comment%% shown",
    "Half `open code",
    "Half [open link",
    "- [ ] task",
    "<!-- html",
    "still --> shown",
    "$$",
    "x + y",
    "$$",
    "",
    "    indented",
    "after %%open",
    "",
    "still hidden",
  })
  local isInNonProse = function(line, ch)
    return nodeSummonExtension.isInNonProse(bufnr, { line = line, ch = ch })
  end
  eq(isInNonProse(1, 3), true)
  eq(isInNonProse(3, 5), false)
  eq(isInNonProse(3, 14), true)
  eq(isInNonProse(3, 20), false)
  eq(isInNonProse(5, 4), true)
  eq(isInNonProse(7, 8), true)
  eq(isInNonProse(7, 17), false)
  eq(isInNonProse(7, 22), true)
  eq(isInNonProse(7, 30), false)
  eq(isInNonProse(7, 50), false)
  eq(isInNonProse(8, 3), false)
  eq(isInNonProse(8, 21), true)
  eq(isInNonProse(8, 27), false)
  eq(isInNonProse(9, 12), true)
  eq(isInNonProse(9, 22), false)
  eq(isInNonProse(10, 10), true)
  eq(isInNonProse(11, 10), true)
  eq(isInNonProse(12, 8), false)
  eq(isInNonProse(13, 7), true)
  eq(isInNonProse(14, 3), true)
  eq(isInNonProse(14, 12), false)
  eq(isInNonProse(16, 2), true)
  eq(isInNonProse(19, 8), true)
  eq(isInNonProse(20, 3), false)
  eq(isInNonProse(22, 3), true)
end

local requestCompletion = function(bufnr, line, character)
  local client = vim.lsp.get_clients({
    bufnr = bufnr,
    name = nodeSummonExtension.LSP_CLIENT_NAME,
  })[1]
  local response = client:request_sync("textDocument/completion", {
    textDocument = { uri = vim.uri_from_bufnr(bufnr) },
    position = { line = line, character = character },
  }, REQUEST_TIMEOUT_MS, bufnr)
  return response.result, client
end

T["completion: every file completes after two brackets"] = function()
  local plugin, bufnr = openNote()
  nodeSummonExtension.attach(plugin, bufnr)
  setBodyLine(bufnr, "See [[CL")
  local result, client = requestCompletion(bufnr, FIRST_BODY_LINE, 8)
  eq(client.offset_encoding, "utf-8")
  eq(client.server_capabilities.completionProvider.triggerCharacters, { "[" })
  eq(result.isIncomplete, false)
  local byLabel = {}
  for _, item in ipairs(result.items) do
    byLabel[item.label] = item
  end
  eq(#result.items, #workspace.getFiles(plugin))
  eq(byLabel["Plain note"].detail, nil)
  eq(byLabel["@python1975Grail"].detail, "Source")
  eq(byLabel[CLAIM_TITLE].detail, "Claim")
  eq(byLabel[CLAIM_TITLE].insertTextFormat, 2)
  eq(byLabel[CLAIM_TITLE].textEdit, {
    newText = CLAIM_TITLE .. "]]",
    range = {
      start = { line = FIRST_BODY_LINE, character = 6 },
      ["end"] = { line = FIRST_BODY_LINE, character = 8 },
    },
  })
end

T["completion: files that share a name complete by path"] = function()
  local plugin, bufnr = openNote()
  helpers.writeFile(plugin.workspacePath .. "/Archive/Plain note.md", "")
  nodeSummonExtension.attach(plugin, bufnr)
  setBodyLine(bufnr, "See [[")
  local result = requestCompletion(bufnr, FIRST_BODY_LINE, 6)
  local labels = vim.tbl_map(function(item)
    return item.label
  end, result.items)
  eq(vim.list_contains(labels, "Archive/Plain note"), true)
  eq(vim.list_contains(labels, "Notes/Plain note"), true)
  eq(vim.list_contains(labels, "Plain note"), false)
end

T["completion: brackets already closed are not doubled"] = function()
  local plugin, bufnr = openNote()
  nodeSummonExtension.attach(plugin, bufnr)
  setBodyLine(bufnr, "See [[]] and more")
  local result = requestCompletion(bufnr, FIRST_BODY_LINE, 6)
  for _, item in ipairs(result.items) do
    eq(item.textEdit.newText, item.label)
  end
end

T["completion: the link follows the link options"] = function()
  local plugin, bufnr = openNote()
  require("discourse-graphs").setup({
    useMarkdownLinks = true,
    newLinkFormat = "absolute",
  })
  nodeSummonExtension.attach(plugin, bufnr)
  setBodyLine(bufnr, "See [[Pl]] and more")
  local result = requestCompletion(bufnr, FIRST_BODY_LINE, 8)
  local item = vim.iter(result.items):find(function(candidate)
    return candidate.label == "Notes/Plain note"
  end)
  eq(item.filterText, "[[Notes/Plain note")
  eq(item.textEdit, {
    newText = "[Plain note](Notes/Plain%20note.md)",
    range = {
      start = { line = FIRST_BODY_LINE, character = 4 },
      ["end"] = { line = FIRST_BODY_LINE, character = 10 },
    },
  })
end

T["completion: a title with snippet characters is escaped"] = function()
  local plugin, bufnr = openNote()
  helpers.writeFile(
    plugin.workspacePath .. "/DiscourseGraph/CLM - Costs $5 {or} more.md",
    "---\nnodeTypeId: node_Hq8-mPz4RtUe1WsXoK6Jv\n---\n"
  )
  nodeSummonExtension.attach(plugin, bufnr)
  setBodyLine(bufnr, "See [[")
  local result = requestCompletion(bufnr, FIRST_BODY_LINE, 6)
  local item = vim.iter(result.items):find(function(candidate)
    return candidate.label == "CLM - Costs $5 {or} more"
  end)
  eq(item.textEdit.newText, "CLM - Costs \\$5 {or\\} more]]")
end

T["completion: nothing is offered outside an open link"] = function()
  local plugin, bufnr = openNote()
  nodeSummonExtension.attach(plugin, bufnr)
  local complete = function(text)
    setBodyLine(bufnr, text)
    return requestCompletion(bufnr, FIRST_BODY_LINE, #text).items
  end
  eq(complete("See [single"), {})
  eq(complete("See [[closed]] then"), {})
  eq(complete("See [[note|alias"), {})
  eq(complete("See [[note#heading"), {})
  eq(#complete("See [[closed]] and [["), #workspace.getFiles(plugin))
end

T["completion: omni completion inserts the chosen title"] = function()
  startChild()
  setChildLine("See ")
  child.type_keys("A", "[", "[", "Q", "U")
  eq(child.bo.omnifunc ~= "", true)
  child.type_keys("<C-x><C-o>")
  local listWords = function()
    return vim.tbl_map(function(item)
      return item.word
    end, child.fn.complete_info({ "items" }).items)
  end
  vim.wait(REQUEST_TIMEOUT_MS, function()
    return #listWords() > 0
  end)
  eq(listWords(), { QUESTION_TITLE })
  child.type_keys("<C-y>")
  local expected = { "See [[" .. QUESTION_TITLE .. "]]" }
  vim.wait(REQUEST_TIMEOUT_MS, function()
    return vim.deep_equal(readChildBody(), expected)
  end)
  eq(readChildBody(), expected)
end

T["summon: near the bottom the menu opens above the line"] = function()
  startChild()
  child.type_keys("G", "o", ("line<CR>"):rep(40), "see @")
  local anchor = child.lua_get(
    "vim.api.nvim_win_get_config("
      .. "NodeSummonMenu.getActiveNodeSummonMenu().menuWinid).anchor"
  )
  eq(anchor, "SW")
end

T["completion: unloading stops the source of that workspace"] = function()
  local plugin, bufnr = openNote()
  nodeSummonExtension.attach(plugin, bufnr)
  eq(#vim.lsp.get_clients({ name = nodeSummonExtension.LSP_CLIENT_NAME }), 1)
  nodeSummonExtension.unload(plugin)
  vim.wait(REQUEST_TIMEOUT_MS, function()
    return #vim.lsp.get_clients({ name = "discourse-graphs" }) == 0
  end)
  eq(#vim.lsp.get_clients({ name = nodeSummonExtension.LSP_CLIENT_NAME }), 0)
end

return T
