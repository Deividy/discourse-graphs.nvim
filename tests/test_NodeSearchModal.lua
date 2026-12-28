local helpers = dofile("tests/helpers.lua")
local editorUtils = require("discourse-graphs.host.editor")
local NodeSearchModal = require("discourse-graphs.search.NodeSearchModal")
local nodeSearchView = require("discourse-graphs.search.nodeSearchView")

local eq = MiniTest.expect.equality

local CLAIM_TYPE_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local QUESTION_TYPE_ID = "node_fX2kQ9wLr7TzN0aVbY3cD"
local CLAIM_TITLE = "CLM - Swallows can carry coconuts"
local EVIDENCE_TITLE =
  "EVD - A five ounce bird cannot carry a one pound coconut"
local QUESTION_TITLE = "QUE - What is the airspeed of an unladen swallow"
local ALL_ROWS = {
  "SRC  @python1975Grail",
  "CLM  CLM - Imported claim",
  "CLM  " .. CLAIM_TITLE,
  "EVD  " .. EVIDENCE_TITLE,
  "QUE  " .. QUESTION_TITLE,
}
local DEBOUNCE_WAIT_MS = 2000

local child = MiniTest.new_child_neovim()

local restore = function()
  if child.is_running() then
    child.lua("helpers.cleanup()")
    child.stop()
  end
  local modal = NodeSearchModal.getActive()
  if modal then
    NodeSearchModal.close(modal)
  end
  vim.cmd("silent! tabonly")
  vim.cmd("silent! only")
  helpers.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local openModal = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local bufnr = helpers.editFile(plugin.workspacePath .. "/Notes/Plain note.md")
  vim.api.nvim_win_set_cursor(0, { 5, 0 })
  local modal = NodeSearchModal.open({
    plugin = plugin,
    editor = editorUtils.getActiveEditor(),
  })
  return modal, plugin, bufnr
end

local readList = function(modal)
  return vim.api.nvim_buf_get_lines(modal.listBufnr, 0, -1, false)
end

local typeQuery = function(modal, text)
  vim.api.nvim_buf_set_lines(modal.promptBufnr, 0, -1, false, { text })
  vim.api.nvim_win_set_cursor(modal.promptWinid, { 1, #text })
  vim.api.nvim_exec_autocmds("TextChangedI", { buffer = modal.promptBufnr })
end

local readVirtualTexts = function(bufnr)
  local marks =
    vim.api.nvim_buf_get_extmarks(bufnr, -1, 0, -1, { details = true })
  local texts = {}
  for _, mark in ipairs(marks) do
    if mark[4].virt_text then
      local chunks = vim.tbl_map(function(chunk)
        return chunk[1]
      end, mark[4].virt_text)
      table.insert(texts, table.concat(chunks))
    end
  end
  return texts
end

local readPanel = function(modal)
  return vim.api.nvim_buf_get_lines(modal.dropdown.listBufnr, 0, -1, false)
end

local readConfig = function(winid)
  local config = vim.api.nvim_win_get_config(winid)
  local join = function(chunks)
    return table.concat(vim.tbl_map(function(chunk)
      return chunk[1]
    end, chunks or {}))
  end
  return { title = join(config.title), footer = join(config.footer) }
end

T["search: opening lists every node in alphabetical order"] = function()
  local modal = openModal()
  eq(readList(modal), ALL_ROWS)
  eq(vim.api.nvim_get_current_win(), modal.promptWinid)
  eq(modal.activeIndex, 1)
  eq(
    readConfig(modal.listWinid).title,
    " Sort by Relevance — Best match first "
  )
  eq(
    readConfig(modal.listWinid).footer,
    " <C-l> insert link at cursor  <CR> open"
      .. "  <C-t> tab  <C-s> split  <Right> preview  <Esc> close "
  )
  eq(
    readConfig(modal.promptWinid).title,
    " <C-f> Filter by type  <C-o> Sort by  <C-d> Display options "
  )
end

T["search: a query ranks the matching titles"] = function()
  local modal = openModal()
  NodeSearchModal.setQuery(modal, "coconut")
  eq(readList(modal), { "CLM  " .. CLAIM_TITLE, "EVD  " .. EVIDENCE_TITLE })
  eq(modal.results[1].match.matches, { { 25, 32 } })
  NodeSearchModal.setQuery(modal, "no such node")
  eq(readList(modal), { "No results" })
end

T["search: typing in the prompt searches after the debounce"] = function()
  local modal = openModal()
  typeQuery(modal, "airspeed")
  eq(#readList(modal), 5)
  vim.wait(DEBOUNCE_WAIT_MS, function()
    return modal.query == "airspeed"
  end)
  eq(readList(modal), { "QUE  " .. QUESTION_TITLE })
end

T["search: a query typed and taken back leaves the list alone"] = function()
  local modal = openModal()
  typeQuery(modal, "airspeed")
  typeQuery(modal, "")
  vim.wait(DEBOUNCE_WAIT_MS / 4, function()
    return modal.query ~= ""
  end)
  eq(modal.query, "")
  eq(#readList(modal), 5)
end

T["search: at most fifty results are shown"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  for index = 1, 60 do
    helpers.writeFile(
      string.format("%s/Many/CLM - Bulk %02d.md", plugin.workspacePath, index),
      string.format("---\nnodeTypeId: %s\n---\n", CLAIM_TYPE_ID)
    )
  end
  local modal = NodeSearchModal.open({ plugin = plugin })
  NodeSearchModal.setQuery(modal, "bulk")
  eq(#readList(modal), 50)
  eq(#modal.results, 50)
  eq(modal.insertTarget, nil)
  eq(readConfig(modal.listWinid).footer:find("insert link", 1, true), nil)
end

T["search: the active row moves within the list"] = function()
  local modal = openModal()
  NodeSearchModal.moveActiveIndex(modal, -1)
  eq(modal.activeIndex, 1)
  NodeSearchModal.moveActiveIndex(modal, 1)
  NodeSearchModal.moveActiveIndex(modal, 1)
  eq(modal.activeIndex, 3)
  NodeSearchModal.moveActiveIndex(modal, 10)
  eq(modal.activeIndex, 5)
  eq(vim.api.nvim_win_get_cursor(modal.listWinid)[1], 5)
  NodeSearchModal.setQuery(modal, "swallow")
  eq(modal.activeIndex, 1)
end

T["search: the type filter narrows the list"] = function()
  local modal = openModal()
  NodeSearchModal.setSelectedNodeTypeIds(modal, { QUESTION_TYPE_ID })
  eq(readList(modal), { "QUE  " .. QUESTION_TITLE })
  eq(
    readConfig(modal.promptWinid).title,
    " <C-f> Filter by type, 1 selected  <C-o> Sort by  <C-d> Display options "
  )
  NodeSearchModal.setSelectedNodeTypeIds(modal, {})
  eq(#readList(modal), 5)
end

T["search: each toggle of the filter panel applies at once"] = function()
  local modal = openModal()
  helpers.press("<C-f>")
  eq(readConfig(modal.dropdown.listWinid).title, " Filter by type ")
  eq(readPanel(modal), {
    "[x] ● Question",
    "[x] ● Claim",
    "[x] ● Evidence",
    "[x] ● Source",
    "[x] ● Issue",
  })
  eq(readVirtualTexts(modal.dropdown.listBufnr), { "<C-o> Only" })
  helpers.press("<CR>")
  eq(#modal.selectedNodeTypeIds, 4)
  eq(readPanel(modal)[1], "Clear filter (4)")
  eq(readPanel(modal)[2], "[ ] ● Question")
  eq(#readList(modal), 4)

  helpers.press("j")
  helpers.press("j")
  helpers.press("<C-o>")
  eq(modal.selectedNodeTypeIds, { "node_Zc5Lw_0yBnG7dTfAqE2Ri" })
  eq(readList(modal), { "EVD  " .. EVIDENCE_TITLE })
  eq(readPanel(modal)[1], "Clear filter (1)")

  helpers.press("gg")
  helpers.press("k")
  helpers.press("k")
  helpers.press("k")
  helpers.press("<Space>")
  eq(modal.selectedNodeTypeIds, {})
  eq(#readPanel(modal), 5)
  helpers.press("<Esc>")
  eq(modal.dropdown, nil)
  eq(modal.isClosed, false)
  eq(vim.api.nvim_get_current_win(), modal.promptWinid)
end

T["search: no node types leave no filter to open"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  plugin.settings.nodeTypes = {}
  local modal = NodeSearchModal.open({ plugin = plugin })
  eq(
    readConfig(modal.promptWinid).title:find(
      "No discourse node types configured",
      1,
      true
    ) ~= nil,
    true
  )
  local notices = helpers.captureNotices(function()
    helpers.press("<C-f>")
  end)
  eq(notices, {})
  eq(modal.dropdown, nil)
  eq(modal.isClosed, false)
end

T["search: a type name and Tab become a filter chip"] = function()
  local modal = openModal()
  eq(readVirtualTexts(modal.promptBufnr), { "Search discourse nodes by title" })
  typeQuery(modal, "cl")
  eq(modal.query, "")
  eq(readVirtualTexts(modal.promptBufnr), { "aim <Tab>" })
  helpers.press("<Tab>")
  eq(modal.selectedNodeTypeIds, { CLAIM_TYPE_ID })
  eq(vim.api.nvim_buf_get_lines(modal.promptBufnr, 0, -1, false), { "" })
  eq(readVirtualTexts(modal.promptBufnr), { " Claim  " })
  eq(readList(modal), {
    "CLM  CLM - Imported claim",
    "CLM  " .. CLAIM_TITLE,
  })
  typeQuery(modal, "zzz")
  helpers.press("<Tab>")
  eq(modal.selectedNodeTypeIds, { CLAIM_TYPE_ID })
end

T["search: sorting covers every match before the cut"] = function()
  local modal, plugin = openModal()
  local setTime = function(path, seconds)
    assert(
      vim.uv.fs_utime(plugin.workspacePath .. "/" .. path, seconds, seconds)
    )
  end
  setTime("DiscourseGraph/" .. CLAIM_TITLE .. ".md", 3000)
  setTime("DiscourseGraph/" .. EVIDENCE_TITLE .. ".md", 5000)
  setTime("DiscourseGraph/" .. QUESTION_TITLE .. ".md", 4000)
  setTime("Sources/@python1975Grail.md", 2000)
  setTime("import/Other Vault/CLM - Imported claim.md", 1000)

  NodeSearchModal.setSort(modal, {
    sortKey = "dateModified",
    direction = "desc",
  })
  eq(readList(modal)[1], "EVD  " .. EVIDENCE_TITLE)
  eq(readList(modal)[5], "CLM  CLM - Imported claim")
  eq(
    readConfig(modal.listWinid).title,
    " Sort by Date modified — Newest first "
  )

  NodeSearchModal.setSort(modal, { sortKey = "title", direction = "desc" })
  eq(readList(modal)[1], "QUE  " .. QUESTION_TITLE)

  NodeSearchModal.setSort(modal, { sortKey = "author", direction = "asc" })
  eq(readList(modal)[1], "CLM  CLM - Imported claim")
end

T["search: a new sort key starts in its own direction"] = function()
  local modal = openModal()
  helpers.press("<C-o>")
  eq(readPanel(modal), {
    "Sort by",
    "✓ Relevance",
    "  Alphabetical",
    "  Date created",
    "  Date modified",
    "  Author",
    "  Asc",
    "✓ Desc",
  })
  eq(modal.dropdown.activeId, "key:relevance")
  helpers.press("j")
  helpers.press("<CR>")
  eq({ modal.sortKey, modal.sortDirection }, { "title", "asc" })
  eq(readPanel(modal)[7], "✓ Asc")
  helpers.press("k")
  helpers.press("k")
  eq(modal.dropdown.activeId, "direction:desc")
  eq(readVirtualTexts(modal.dropdown.listBufnr), { "Z to A" })
  helpers.press("<CR>")
  eq({ modal.sortKey, modal.sortDirection }, { "title", "desc" })
  eq(readList(modal)[1], "QUE  " .. QUESTION_TITLE)
  helpers.press("<C-o>")
  eq(modal.dropdown, nil)
end

T["search: the display options toggle the candidate nodes"] = function()
  local modal = openModal()
  helpers.press("<C-d>")
  eq(readConfig(modal.dropdown.listWinid).title, " Display options ")
  eq(readPanel(modal), { "[ ] Show candidate nodes" })
  helpers.press("<CR>")
  eq(readPanel(modal), { "[x] Show candidate nodes" })
  eq(#readList(modal), 8)
end

T["search: candidate nodes join the list when shown"] = function()
  local modal = openModal()
  NodeSearchModal.setShowCandidates(modal, true)
  eq(#readList(modal), 8)
  eq(
    readConfig(modal.listWinid).title,
    " Sort by Relevance — Best match first · Show candidate nodes "
  )
  NodeSearchModal.setQuery(modal, "migrate")
  eq(readList(modal), { "CLM  Swallows migrate south in winter" })
  eq(modal.results[1].tagLine, { line = 2, tag = "clm-candidate" })

  local details = {}
  local marks = vim.api.nvim_buf_get_extmarks(
    modal.listBufnr,
    -1,
    0,
    -1,
    { details = true }
  )
  for _, mark in ipairs(marks) do
    if mark[4].virt_text then
      table.insert(details, mark[4].virt_text[1][1])
    end
  end
  eq(details, { "#clm-candidate · 2026-12-24 · L3" })

  NodeSearchModal.setShowCandidates(modal, false)
  eq(readList(modal), { "No results" })
end

T["search: Enter opens the active node in the window"] = function()
  local modal, _, bufnr = openModal()
  local originWinid = modal.originWinid
  NodeSearchModal.setQuery(modal, "airspeed")
  helpers.press("<CR>")
  eq(NodeSearchModal.getActive(), nil)
  eq(vim.fn.expand("%:t"), QUESTION_TITLE .. ".md")
  eq(#vim.api.nvim_list_tabpages(), 1)
  eq(vim.api.nvim_get_current_win(), originWinid)
  eq(vim.api.nvim_win_get_buf(originWinid) ~= bufnr, true)
  eq(vim.api.nvim_win_is_valid(modal.listWinid or -1), false)
end

T["search: a node opens in a split or in a new tab"] = function()
  local modal = openModal()
  NodeSearchModal.setQuery(modal, "airspeed")
  NodeSearchModal.openActiveResult(modal, "split")
  eq(vim.fn.expand("%:t"), QUESTION_TITLE .. ".md")
  eq(#vim.api.nvim_tabpage_list_wins(0), 2)
  eq(vim.fn.winlayout()[1], "row")

  modal = NodeSearchModal.open({ plugin = modal.plugin })
  NodeSearchModal.setQuery(modal, "grail")
  NodeSearchModal.openActiveResult(modal, "tab")
  eq(vim.fn.expand("%:t"), "@python1975Grail.md")
  eq(#vim.api.nvim_list_tabpages(), 2)
end

T["search: a candidate opens at its tagged line"] = function()
  local modal = openModal()
  NodeSearchModal.setShowCandidates(modal, true)
  NodeSearchModal.setQuery(modal, "heavy coconut")
  NodeSearchModal.openActiveResult(modal, "tab")
  eq(vim.fn.expand("%:t"), "2026-12-24.md")
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
end

T["search: a link to the active node lands at the cursor"] = function()
  local modal, _, bufnr = openModal()
  NodeSearchModal.setQuery(modal, "coconuts")
  helpers.press("<C-l>")
  eq(NodeSearchModal.getActive(), nil)
  eq(vim.api.nvim_get_current_buf(), bufnr)
  eq(
    vim.api.nvim_buf_get_lines(bufnr, 4, 5, false)[1]:sub(1, 37),
    "[[" .. CLAIM_TITLE .. "]]"
  )
end

T["search: a candidate is a line, so there is no link to it"] = function()
  local modal, _, bufnr = openModal()
  local before = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  NodeSearchModal.setShowCandidates(modal, true)
  NodeSearchModal.setQuery(modal, "migrate")
  NodeSearchModal.insertLinkToActiveResult(modal)
  eq(NodeSearchModal.getActive(), modal)
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), before)
end

T["search: the preview shows the note, its dates and author"] = function()
  local modal = openModal()
  NodeSearchModal.setQuery(modal, "imported")
  NodeSearchModal.setPreviewOpen(modal, true)
  local lines = vim.api.nvim_buf_get_lines(modal.previewBufnr, 0, -1, false)
  eq(lines, { "Imported body." })
  local preview = readConfig(modal.previewWinid)
  eq(preview.title, " CLM - Imported claim ")
  eq(preview.footer:match("^ Created .+ · Modified .+ · Ada $") ~= nil, true)
  eq(
    readConfig(modal.listWinid).footer:find("<Left> close preview", 1, true)
      ~= nil,
    true
  )

  NodeSearchModal.setPreviewOpen(modal, false)
  eq(vim.api.nvim_win_is_valid(modal.previewWinid or -1), false)
end

T["search: the preview drops frontmatter and outer blank lines"] = function()
  local toPreviewLines = nodeSearchView.toPreviewLines
  eq({ toPreviewLines("\n---\na: b\n---\n\nBody\n  more\n\n") }, {
    { "Body", "  more" },
    5,
  })
  eq({ toPreviewLines("Body\r\nmore") }, { { "Body", "more" }, 0 })
  eq({ toPreviewLines(" \n ") }, { { "This note is empty." }, 0 })
  eq(toPreviewLines("---\na: b\n---\n"), { "" })
end

T["search: the preview of a candidate rests on its line"] = function()
  local modal, plugin = openModal()
  helpers.writeFile(plugin.workspacePath .. "/Notes/Blank.md", "\n")
  NodeSearchModal.setShowCandidates(modal, true)
  NodeSearchModal.setQuery(modal, "five ounces")
  NodeSearchModal.setPreviewOpen(modal, true)
  eq(vim.api.nvim_win_get_cursor(modal.previewWinid)[1], 5)
  NodeSearchModal.setQuery(modal, "no such node")
  eq(
    vim.api.nvim_buf_get_lines(modal.previewBufnr, 0, -1, false),
    { "Select a result to preview it." }
  )
end

T["search: Escape closes it and returns to the note"] = function()
  local modal, _, bufnr = openModal()
  helpers.press("<Esc>")
  eq(NodeSearchModal.getActive(), nil)
  eq(modal.isClosed, true)
  eq(vim.api.nvim_get_current_buf(), bufnr)
  eq(vim.api.nvim_win_is_valid(modal.listWinid or -1), false)
end

T["search: the command opens it"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  helpers.editFile(plugin.workspacePath .. "/Notes/Plain note.md")
  vim.cmd("DiscourseGraphs open-node-search")
  local modal = NodeSearchModal.getActive()
  eq(modal ~= nil, true)
  eq(modal.insertTarget.file.path, "Notes/Plain note.md")
  eq(#readList(modal), 5)
end

local openInChild = function()
  child.restart({ "-u", "scripts/minimal_init.lua", "--noplugin" })
  child.lua([[
    helpers = dofile("tests/helpers.lua")
    plugin = helpers.getPlugin(helpers.makeWorkspace())
    helpers.editFile(plugin.workspacePath .. "/Notes/Plain note.md")
  ]])
  child.cmd("DG open-node-search")
  child.lua([[
    modal = require("discourse-graphs.search.NodeSearchModal").getActive()
    readList = function()
      return vim.api.nvim_buf_get_lines(modal.listBufnr, 0, -1, false)
    end
    readPrompt = function()
      return vim.api.nvim_buf_get_lines(modal.promptBufnr, 0, -1, false)
    end
    readFooter = function()
      local footer = vim.api.nvim_win_get_config(modal.listWinid).footer
      return table.concat(vim.tbl_map(function(chunk)
        return chunk[1]
      end, footer))
    end
  ]])
end

T["search: typed keys search, move and open the node"] = function()
  openInChild()
  eq(child.api.nvim_get_mode().mode, "i")
  child.type_keys("c", "o", "c", "o", "n", "u", "t")
  vim.wait(DEBOUNCE_WAIT_MS, function()
    return child.lua_get("modal.query") == "coconut"
  end)
  eq(
    child.lua_get("readList()"),
    { "CLM  " .. CLAIM_TITLE, "EVD  " .. EVIDENCE_TITLE }
  )
  child.type_keys("<Right>")
  eq(child.lua_get("modal.isPreviewOpen"), true)
  child.type_keys("<Left>", "<Down>")
  eq(child.lua_get("{ modal.isPreviewOpen, modal.activeIndex }"), { false, 2 })
  child.type_keys("<CR>")
  eq(child.fn.expand("%:t"), EVIDENCE_TITLE .. ".md")
  eq(child.api.nvim_get_mode().mode, "n")
  eq(#child.api.nvim_list_tabpages(), 1)
  eq(#child.api.nvim_tabpage_list_wins(0), 1)
end

T["search: the preview hint shows with the caret at the end"] = function()
  openInChild()
  local hasPreviewHint = function()
    return child.lua_get("readFooter()"):find("<Right> preview", 1, true) ~= nil
  end
  child.type_keys("a", "b")
  eq(hasPreviewHint(), true)
  child.type_keys("<Left>")
  eq(hasPreviewHint(), false)
  child.type_keys("<Right>")
  eq(hasPreviewHint(), true)
end

T["search: Backspace focuses a chip before it removes it"] = function()
  openInChild()
  child.type_keys("c", "l", "<Tab>", "q", "u", "e", "s", "<Tab>")
  eq(#child.lua_get("modal.selectedNodeTypeIds"), 2)
  child.type_keys("<BS>")
  eq(child.lua_get("modal.input.focusedChipIndex"), 2)
  eq(#child.lua_get("modal.selectedNodeTypeIds"), 2)
  child.type_keys("<Left>")
  eq(child.lua_get("modal.input.focusedChipIndex"), 1)
  child.type_keys("<Del>")
  eq(child.lua_get("modal.selectedNodeTypeIds"), { QUESTION_TYPE_ID })
  eq(child.lua_get("modal.input.focusedChipIndex"), 1)
  child.type_keys("<Right>")
  eq(child.lua_get("modal.input.focusedChipIndex"), vim.NIL)
  child.type_keys("<BS>", "<BS>")
  eq(child.lua_get("modal.selectedNodeTypeIds"), {})
  child.type_keys("x")
  eq(child.lua_get("readPrompt()"), { "x" })
end

T["search: typing on a chip replaces the query"] = function()
  openInChild()
  child.type_keys("c", "l", "<Tab>", "o", "l", "d", "<Home>", "<Left>")
  eq(child.lua_get("modal.input.focusedChipIndex"), 1)
  child.type_keys("n", "e", "w")
  eq(child.lua_get("modal.input.focusedChipIndex"), vim.NIL)
  eq(child.lua_get("readPrompt()"), { "new" })
  eq(#child.lua_get("modal.selectedNodeTypeIds"), 1)
end

T["search: a closed panel gives the prompt back its caret"] = function()
  openInChild()
  child.type_keys("a", "c", "<Left>", "<C-f>")
  eq(child.api.nvim_get_mode().mode, "n")
  child.type_keys("<Tab>")
  eq(child.api.nvim_get_mode().mode, "i")
  child.type_keys("b")
  eq(child.lua_get("readPrompt()"), { "abc" })
  child.type_keys("<End>", "<C-o>", "<Esc>", "d")
  eq(child.lua_get("readPrompt()"), { "abcd" })
end

T["search: more than seven types can be searched in the panel"] = function()
  openInChild()
  child.lua([[
    for index = 1, 4 do
      table.insert(
        plugin.settings.nodeTypes,
        { id = "extra" .. index, name = "Extra " .. index, format = "" }
      )
    end
    readPanel = function()
      local bufnr = modal.dropdown.listBufnr
      return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    end
  ]])
  child.type_keys("<C-f>")
  eq(child.api.nvim_get_mode().mode, "i")
  eq(#child.lua_get("readPanel()"), 9)
  child.type_keys("t", "r", "a", " ", "2")
  eq(child.lua_get("readPanel()"), { "[x] ● Extra 2" })
  child.type_keys("<CR>")
  eq(child.lua_get("modal.selectedNodeTypeIds"), {})
  child.type_keys("<Down>", "<C-o>")
  eq(child.lua_get("modal.selectedNodeTypeIds"), { "extra2" })
  child.type_keys("z")
  eq(
    child.lua_get("readPanel()"),
    { "Clear filter (1)", "No matching node types" }
  )
  child.type_keys("<Esc>", "q")
  eq(child.lua_get("readPrompt()"), { "q" })
end

T["search: leaving its windows closes it"] = function()
  openInChild()
  child.type_keys("<C-f>")
  child.cmd("wincmd p")
  child.lua("vim.api.nvim_set_current_win(modal.originWinid)")
  eq(child.lua_get("modal.isClosed"), true)
  eq(#child.api.nvim_list_wins(), 1)
end

return T
