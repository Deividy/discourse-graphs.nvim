local helpers = dofile("tests/helpers.lua")
local InlineNodeTypePicker =
  require("discourse-graphs.components.InlineNodeTypePicker")
local NodeTagSuggestModal =
  require("discourse-graphs.components.NodeTagSuggestModal")
local editorUtils = require("discourse-graphs.utils.editor")
local nodeForm = dofile("tests/nodeForm.lua")
local pluginRegistry = require("discourse-graphs.plugin")
local tagNodeHandler = require("discourse-graphs.utils.tagNodeHandler")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local CLAIM, EVIDENCE = 2, 3
local DAILY_NOTE = "Daily Notes/2026-12-24.md"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local NAMESPACE = vim.api.nvim_create_namespace("discourse-graphs.tags")
local NODE_TYPE_NAMES = { "Question", "Claim", "Evidence", "Source", "Issue" }

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      require("discourse-graphs").setup({ attach = false })
    end,
    post_case = helpers.cleanup,
  },
})

local openDailyNote = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local bufnr = helpers.editFile(workspacePath .. "/" .. DAILY_NOTE)
  return {
    plugin = plugin,
    workspacePath = workspacePath,
    bufnr = bufnr,
    editor = editorUtils.getActiveEditor(),
    file = workspace.getActiveFile(plugin, bufnr),
  }
end

local readLines = function(bufnr)
  return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
end

local toSummary = function(ranges)
  return vim.tbl_map(function(range)
    return { range.line, range.from, range.to, range.tag }
  end, ranges)
end

local readPopover = function()
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(winid).relative ~= "" then
      return readLines(vim.api.nvim_win_get_buf(winid))
    end
  end
  return nil
end

local standInRelations = function()
  local added = {}
  helpers.standIn("components.canvas.utils.relationJsonUtils", {
    addRelationIfRequested = function(_, file, params)
      table.insert(added, {
        file = file.path,
        relationshipId = params.relationshipId,
        target = params.relationshipTargetFile.path,
      })
    end,
  })
  return added
end

T["tags: the fixture note has three candidate tags"] = function()
  local note = openDailyNote()
  local styles = tagNodeHandler.buildTagStyleIndex(note.plugin)
  local lines = readLines(note.bufnr)
  eq(toSummary(tagNodeHandler.collectTaggedRanges(lines, styles)), {
    { 2, 35, 49, "clm-candidate" },
    { 3, 30, 44, "que-candidate" },
    { 4, 31, 45, "evd-candidate" },
  })
end

T["tags: node types without a tag have no style"] = function()
  local note = openDailyNote()
  local styles = tagNodeHandler.buildTagStyleIndex(note.plugin)
  eq(vim.tbl_count(styles), 4)
  eq(styles["clm-candidate"], {
    nodeTypeId = "node_Hq8-mPz4RtUe1WsXoK6Jv",
    nodeIndex = 2,
    highlightGroup = "DgDiscourseTag2",
    backgroundColor = "#e8efdc",
    textColor = "#58722c",
  })
end

T["tags: frontmatter, code and glued hashes are not tags"] = function()
  local note = openDailyNote()
  local styles = tagNodeHandler.buildTagStyleIndex(note.plugin)
  local lines = {
    "---",
    "tags: #clm-candidate",
    "---",
    "text#clm-candidate glued",
    "```lua",
    "#clm-candidate in a fence",
    "```",
    "~~~~",
    "```",
    "#clm-candidate still fenced",
    "~~~~",
    "`#clm-candidate` then #clm-candidate, and #CLM-candidate",
    "#clm-candidate/nested #clm-candidates #123",
    "#evd-candidate.",
  }
  eq(toSummary(tagNodeHandler.collectTaggedRanges(lines, styles)), {
    { 11, 22, 36, "clm-candidate" },
    { 13, 0, 14, "evd-candidate" },
  })
end

T["tags: a name is read up to its first underscore"] = function()
  local note = openDailyNote()
  note.plugin.settings.nodeTypes[1].tag = "my"
  note.plugin.settings.nodeTypes[2].tag = "my_tag"
  local styles = tagNodeHandler.buildTagStyleIndex(note.plugin)
  eq(toSummary(tagNodeHandler.collectTaggedRanges({ "a #my_tag b" }, styles)), {
    { 0, 2, 9, "my" },
  })
end

T["tags: links, comments, math and indented code are not tags"] = function()
  local note = openDailyNote()
  local styles = tagNodeHandler.buildTagStyleIndex(note.plugin)
  local lines = {
    "",
    "    #clm-candidate is code",
    "[[A note #clm-candidate]]",
    "%% a comment",
    "#clm-candidate still commented %%",
    "<!-- #clm-candidate -->",
    "$$",
    "x #clm-candidate",
    "$$",
    "costs $x #clm-candidate y$",
    "- item",
    "    #clm-candidate in a list",
  }
  eq(toSummary(tagNodeHandler.collectTaggedRanges(lines, styles)), {
    { 11, 4, 18, "clm-candidate" },
  })
end

T["refresh: new colors reach every open note"] = function()
  local note = openDailyNote()
  tagNodeHandler.attach(note.plugin, note.bufnr)
  vim.cmd.enew()
  note.plugin.settings.nodeTypes[1].tag = nil
  tagNodeHandler.refreshDiscourseTagColors(note.plugin)
  eq(#vim.api.nvim_buf_get_extmarks(note.bufnr, NAMESPACE, 0, -1, {}), 2)
end

T["attach: candidate tags are highlighted with the node colors"] = function()
  local note = openDailyNote()
  tagNodeHandler.attach(note.plugin, note.bufnr)
  local marks = vim.api.nvim_buf_get_extmarks(
    note.bufnr,
    NAMESPACE,
    0,
    -1,
    { details = true }
  )
  eq(
    vim.tbl_map(function(mark)
      return { mark[2], mark[3], mark[4].end_col, mark[4].hl_group }
    end, marks),
    {
      { 2, 35, 49, "DgDiscourseTag2" },
      { 3, 30, 44, "DgDiscourseTag1" },
      { 4, 31, 45, "DgDiscourseTag3" },
    }
  )
  local highlight = vim.api.nvim_get_hl(0, { name = "DgDiscourseTag2" })
  eq(string.format("#%06x", highlight.bg), "#e8efdc")
  eq(string.format("#%06x", highlight.fg), "#58722c")
end

T["attach: highlights follow the text as it changes"] = function()
  local note = openDailyNote()
  tagNodeHandler.attach(note.plugin, note.bufnr)
  vim.api.nvim_buf_set_lines(note.bufnr, 0, -1, false, { "New #evd-candidate" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = note.bufnr })
  local marks = vim.api.nvim_buf_get_extmarks(note.bufnr, NAMESPACE, 0, -1, {})
  eq(#marks, 1)
  eq({ marks[1][2], marks[1][3] }, { 0, 4 })
end

T["attach: the node tag hotkey is a buffer insert mapping"] = function()
  local note = openDailyNote()
  tagNodeHandler.attach(note.plugin, note.bufnr)
  local mapping = vim.fn.maparg("\\", "i", false, true)
  eq(mapping.buffer, 1)
  eq(mapping.desc, "Discourse Graphs: insert node tag")
  vim.cmd.enew()
  eq(vim.fn.maparg("\\", "i"), "")
end

T["attach: the mapping follows the hotkey setting"] = function()
  local note = openDailyNote()
  tagNodeHandler.attach(note.plugin, note.bufnr)
  pluginRegistry.saveSettings(note.plugin, function(settings)
    settings.nodeTagHotkey = "<"
  end)
  tagNodeHandler.syncNodeTagHotkey(note.plugin, note.bufnr)
  eq(vim.fn.maparg("\\", "i"), "")
  eq(vim.fn.maparg("<lt>", "i", false, true).buffer, 1)

  pluginRegistry.saveSettings(note.plugin, function(settings)
    settings.nodeTagHotkey = ""
  end)
  vim.api.nvim_exec_autocmds("BufEnter", { buffer = note.bufnr })
  eq(vim.fn.maparg("<lt>", "i"), "")
end

T["hotkey: typing it in insert mode inserts the chosen tag"] = function()
  local note = openDailyNote()
  tagNodeHandler.attach(note.plugin, note.bufnr)
  local selects = helpers.answerSelectWith({ 2 })
  vim.api.nvim_win_set_cursor(0, { 7, 0 })
  vim.api.nvim_feedkeys(
    vim.api.nvim_replace_termcodes("iA \\claim<Esc>", true, false, true),
    "xt",
    false
  )
  eq(selects, {
    {
      prompt = "Insert node tag",
      labels = {
        "#que-candidate  Question",
        "#clm-candidate  Claim",
        "#evd-candidate  Evidence",
        "#src-candidate  Source",
      },
    },
  })
  eq(readLines(note.bufnr)[7], "A #clm-candidate claim")
end

T["hotkey: a cancelled menu types the key"] = function()
  local note = openDailyNote()
  tagNodeHandler.attach(note.plugin, note.bufnr)
  helpers.answerSelectWith({ false })
  vim.api.nvim_win_set_cursor(0, { 7, 0 })
  helpers.press("iA \\b<Esc>")
  eq(readLines(note.bufnr)[7], "A \\b")
end

T["hotkey: inside a word or code the key is typed"] = function()
  local note = openDailyNote()
  tagNodeHandler.attach(note.plugin, note.bufnr)
  local selects = helpers.answerSelectWith({ 1, 1 })
  vim.api.nvim_buf_set_lines(note.bufnr, 0, -1, false, { "", "```", "", "```" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  helpers.press("i$\\frac$<Esc>")
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  helpers.press("i\\n<Esc>")
  eq(readLines(note.bufnr), { "$\\frac$", "```", "\\n", "```" })
  eq(selects, {})
  eq(vim.fn.maparg("\\", "x"), "")
end

T["insert-node-tag: the tag goes in at the cursor"] = function()
  local note = openDailyNote()
  helpers.answerSelectWith({ 3 })
  vim.api.nvim_win_set_cursor(0, { 6, 3 })
  NodeTagSuggestModal.open(note)
  eq(readLines(note.bufnr)[6], "1. #evd-candidate Not a candidate #someday")
  eq(vim.api.nvim_win_get_cursor(0), { 6, 18 })
end

T["insert-node-tag: cancelling or having no tags inserts nothing"] = function()
  local note = openDailyNote()
  local before = readLines(note.bufnr)
  helpers.answerSelectWith({ false })
  NodeTagSuggestModal.open(note)
  eq(readLines(note.bufnr), before)

  pluginRegistry.saveSettings(note.plugin, function(settings)
    for _, nodeType in ipairs(settings.nodeTypes) do
      nodeType.tag = nil
    end
  end)
  local notices = helpers.captureNotices(function()
    NodeTagSuggestModal.open(note)
  end)
  eq(notices, {})
  eq(readPopover(), { "No node tags available" })
  eq(readLines(note.bufnr), before)
end

T["insert-node-tag: a selection becomes a node of a picked type"] = function()
  local note = openDailyNote()
  helpers.standInQueryEngine({})
  standInRelations()
  local selects = helpers.answerSelectWith({ EVIDENCE })
  note.editor.selection =
    { from = { line = 5, ch = 3 }, to = { line = 5, ch = 18 } }
  helpers.captureNotices(function()
    NodeTagSuggestModal.open(note)
    eq(nodeForm.read().content, "Not a candidate")
    nodeForm.press("<CR>")
  end)
  eq(selects, {
    { prompt = "Turn into discourse node", labels = NODE_TYPE_NAMES },
  })
  eq(readLines(note.bufnr)[6], "1. [[EVD - Not a candidate]] #someday")
  eq(
    workspace.exists(
      note.workspacePath .. "/DiscourseGraph/EVD - Not a candidate.md"
    ),
    true
  )
end

T["type picker: node types without a name are not offered"] = function()
  local note = openDailyNote()
  local selects = helpers.answerSelectWith({ false })
  InlineNodeTypePicker.open({
    editor = note.editor,
    nodeTypes = { { id = "a", name = "A" }, { id = "b", name = "" } },
    plugin = note.plugin,
    selectedText = "x",
  })
  eq(selects[1].labels, { "A" })

  local notices = helpers.captureNotices(function()
    InlineNodeTypePicker.open({
      editor = note.editor,
      nodeTypes = {},
      plugin = note.plugin,
      selectedText = "x",
    })
  end)
  eq(notices, {})
  eq(readPopover(), { "No node types available" })
end

T["from tag: the line becomes a link, the list marker stays"] = function()
  local note = openDailyNote()
  helpers.standInQueryEngine({})
  vim.api.nvim_win_set_cursor(0, { 4, 30 })
  local notices = helpers.captureNotices(function()
    tagNodeHandler.createNodeFromTagAtCursor(note)
    eq(nodeForm.read().content, "How heavy is a coconut?")
    eq(nodeForm.isTypeSelected("Question"), true)
    nodeForm.press("<CR>")
  end)
  eq(notices, { "Created discourse node: QUE - How heavy is a coconut?" })
  eq(readLines(note.bufnr)[4], "- [ ] [[QUE - How heavy is a coconut?]]")
  eq(
    (
      helpers
        .readFile(
          note.workspacePath
            .. "/DiscourseGraph/QUE - How heavy is a coconut?.md"
        )
        :gsub("nodeInstanceId: [^\n]+\n", "")
    ),
    "---\nnodeTypeId: node_fX2kQ9wLr7TzN0aVbY3cD\n---\n## Why it matters\n"
  )
end

T["from tag: an existing node is linked, nothing is created"] = function()
  local note = openDailyNote()
  local claim = workspace.getFileByPath(note.plugin, CLAIM_PATH)
  helpers.standInQueryEngine({ claim })
  vim.api.nvim_win_set_cursor(0, { 3, 36 })
  local notices = helpers.captureNotices(function()
    tagNodeHandler.createNodeFromTagAtCursor(note)
    eq(nodeForm.waitForRow(claim.basename), true)
    nodeForm.press("<Down><CR><CR>")
  end)
  eq(notices, {})
  eq(readLines(note.bufnr)[3], "- [[CLM - Swallows can carry coconuts]]")
end

T["from tag: a requested relation is added to the new node"] = function()
  local note = openDailyNote()
  helpers.standInQueryEngine({})
  local added = standInRelations()
  helpers.captureNotices(function()
    tagNodeHandler.createNodeFromTag({
      plugin = note.plugin,
      nodeType = note.plugin.settings.nodeTypes[EVIDENCE],
      title = "A swallow weighs five ounces",
      editor = note.editor,
      lineNumber = 4,
      relationshipId = "rel3_Fh3ZuN7wKj5YbQe0TkX4g",
      relationshipTargetFile = workspace.getFileByPath(note.plugin, CLAIM_PATH),
    })
  end)
  eq(added, {
    {
      file = "DiscourseGraph/EVD - A swallow weighs five ounces.md",
      relationshipId = "rel3_Fh3ZuN7wKj5YbQe0TkX4g",
      target = CLAIM_PATH,
    },
  })
  eq(readLines(note.bufnr)[5], "[[EVD - A swallow weighs five ounces]]")
end

T["from tag: invalid characters are not checked, as upstream"] = function()
  local note = openDailyNote()
  helpers.captureNotices(function()
    tagNodeHandler.createNodeFromTag({
      plugin = note.plugin,
      nodeType = note.plugin.settings.nodeTypes[CLAIM],
      title = "Swallows ^ coconuts",
      editor = note.editor,
      lineNumber = 2,
    })
  end)
  eq(readLines(note.bufnr)[3], "- [[CLM - Swallows ^ coconuts]]")
end

T["from tag: failures are reported and the line is kept"] = function()
  local note = openDailyNote()
  local before = readLines(note.bufnr)
  local claim = note.plugin.settings.nodeTypes[CLAIM]
  local notices = helpers.captureNotices(function()
    tagNodeHandler.createNodeFromTag({
      plugin = note.plugin,
      nodeType = { id = "node_x", name = "X", format = "fixed" },
      title = "t",
      editor = note.editor,
      lineNumber = 2,
    })
    tagNodeHandler.createNodeFromTag({
      plugin = note.plugin,
      nodeType = claim,
      title = "a/b",
      editor = note.editor,
      lineNumber = 2,
    })
    tagNodeHandler.createNodeFromTag({
      plugin = note.plugin,
      nodeType = claim,
      title = "Beyond the end",
      editor = note.editor,
      lineNumber = 99,
    })
  end)
  eq(notices[1], "Failed to format node name")
  eq(vim.startswith(notices[2], "Error creating node: "), true)
  eq(notices[3], "Failed to create discourse node file")
  eq(notices[4], "Created discourse node: CLM - Beyond the end")
  eq(notices[5], "Could not replace tag with discourse node")
  eq(readLines(note.bufnr), before)
end

T["from tag: an error while adding the relation is shown"] = function()
  local note = openDailyNote()
  helpers.standIn("components.canvas.utils.relationJsonUtils", {
    addRelationIfRequested = function()
      error("relations.json is locked", 0)
    end,
  })
  local notices = helpers.captureNotices(function()
    tagNodeHandler.createNodeFromTag({
      plugin = note.plugin,
      nodeType = note.plugin.settings.nodeTypes[EVIDENCE],
      title = "Fails late",
      editor = note.editor,
      lineNumber = 4,
      relationshipId = "rel3_Fh3ZuN7wKj5YbQe0TkX4g",
      relationshipTargetFile = workspace.getFileByPath(note.plugin, CLAIM_PATH),
    })
  end)
  eq(notices[2], "Error creating discourse node: relations.json is locked")
end

T["from tag: only a tag under the cursor opens the form"] = function()
  local note = openDailyNote()
  local notices = helpers.captureNotices(function()
    for _, position in ipairs({ { 6, 0 }, { 4, 0 } }) do
      vim.api.nvim_win_set_cursor(0, position)
      tagNodeHandler.createNodeFromTagAtCursor(note)
    end
  end)
  local message = "No node tag under the cursor"
  eq(notices, { message, message })
  eq(nodeForm.findWindow(), nil)
end

T["from tag: the tag under the cursor picks the type"] = function()
  local note = openDailyNote()
  vim.api.nvim_buf_set_lines(
    note.bufnr,
    0,
    1,
    false,
    { "Both #clm-candidate and #evd-candidate" }
  )
  helpers.standInQueryEngine({})
  vim.api.nvim_win_set_cursor(0, { 1, 28 })
  tagNodeHandler.createNodeFromTagAtCursor(note)
  eq(nodeForm.isTypeSelected("Evidence"), true)
  eq(nodeForm.read().content, "Both and")
  nodeForm.press("<Esc>")
  vim.api.nvim_win_set_cursor(0, { 1, 5 })
  tagNodeHandler.createNodeFromTagAtCursor(note)
  eq(nodeForm.isTypeSelected("Claim"), true)
end

return T
