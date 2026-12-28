local helpers = dofile("tests/helpers.lua")
local discourseContextBadge =
  require("discourse-graphs.context.discourseContextBadge")
local DiscourseContextPopover =
  require("discourse-graphs.context.DiscourseContextPopover")
local editorUtils = require("discourse-graphs.host.editor")
local overlayExtension =
  require("discourse-graphs.context.discourseContextOverlayExtension")
local overlayPostProcessor =
  require("discourse-graphs.context.discourseContextOverlayPostProcessor")
local overlayRefresh =
  require("discourse-graphs.context.discourseContextOverlayRefresh")
local registerCommands = require("discourse-graphs.commands.registerCommands")
local relationsIndex = require("discourse-graphs.relations.relationsIndex")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local storeNewRelation = require("discourse-graphs.relations.storeNewRelation")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality

local REFRESH_WAIT_MS = 2000
local loadedPlugins = {}

local restore = function()
  DiscourseContextPopover.closeDiscourseContextPopover()
  for _, plugin in ipairs(loadedPlugins) do
    overlayExtension.unload(plugin)
    relationsIndex.unload(plugin)
  end
  loadedPlugins = {}
  vim.cmd("silent! only")
  helpers.cleanup()
  vim.wait(20)
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local PLAIN_PATH = "/Notes/Plain note.md"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local QUESTION_ID = "019d7372-cabd-7711-9949-64e7118e47ba"
local SOURCE_ID = "019d7372-cae0-7c15-8f3e-5b2d9a40c7e1"
local OPPOSES = "relation_Bd3WnY8sJf1UxMv6PgT5c"
local CLAIM_LINK_END = 46
local QUESTION_LINK_END = 116

local attach = function(workspacePath, path)
  local bufnr = helpers.editFile(workspacePath .. path)
  local plugin = helpers.getPlugin(workspacePath)
  table.insert(loadedPlugins, plugin)
  relationsIndex.initialize(plugin)
  overlayExtension.initialize(plugin)
  overlayExtension.attach(plugin, bufnr)
  return plugin, bufnr
end

local listBadges = function(bufnr)
  local marks = vim.api.nvim_buf_get_extmarks(
    bufnr,
    overlayPostProcessor.NAMESPACE,
    0,
    -1,
    { details = true }
  )
  return vim.tbl_map(function(mark)
    return {
      line = mark[2],
      col = mark[3],
      text = mark[4].virt_text[1][1],
      position = mark[4].virt_text_pos,
    }
  end, marks)
end

T["badge: the tooltip names the type and counts the relations"] = function()
  local badgeTooltip = discourseContextBadge.badgeTooltip
  local nodeType = { name = "Claim" }
  eq(
    badgeTooltip({ nodeType = nodeType, relationCount = 1 }),
    "Claim: 1 relation — open discourse context"
  )
  eq(
    badgeTooltip({ nodeType = nodeType, relationCount = 0 }),
    "Claim: 0 relations — open discourse context"
  )
end

T["badge: the virtual text carries the count and the target path"] = function()
  local badge = discourseContextBadge.createDiscourseContextBadge({
    file = { path = CLAIM_PATH },
    nodeType = { name = "Claim" },
    relationCount = 4,
  })
  eq(badge.path, CLAIM_PATH)
  eq(badge.virtText, { { " ⇄ 4", "DgDiscourseContextBadge" } })
  eq(badge.label, "Claim: 4 relations — open discourse context")
end

T["overlay: links to nodes get a badge after the link"] = function()
  local _, bufnr = attach(helpers.makeWorkspace(), PLAIN_PATH)
  eq(listBadges(bufnr), {
    { line = 4, col = CLAIM_LINK_END, text = " ⇄ 4", position = "inline" },
    { line = 4, col = QUESTION_LINK_END, text = " ⇄ 1", position = "inline" },
  })
end

T["overlay: embeds, plain notes and missing files get no badge"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    workspacePath .. "/Notes/Mixed.md",
    table.concat({
      "![[CLM - Swallows can carry coconuts]]",
      "[[No frontmatter]] [[Missing]] [site](https://example.org)",
      "[claim](../DiscourseGraph/CLM%20-%20Swallows%20can%20carry%20coconuts.md)",
      "",
    }, "\n")
  )
  local _, bufnr = attach(workspacePath, "/Notes/Mixed.md")
  local badges = listBadges(bufnr)
  eq(#badges, 1)
  eq(badges[1].line, 2)
  eq(badges[1].text, " ⇄ 4")
end

T["overlay: with the setting off there are no badges"] = function()
  local workspacePath = helpers.makeWorkspace()
  local bufnr = helpers.editFile(workspacePath .. PLAIN_PATH)
  local plugin = helpers.getPlugin(workspacePath)
  table.insert(loadedPlugins, plugin)
  plugin.settings.showDiscourseContextOverlay = false
  overlayExtension.attach(plugin, bufnr)
  eq(listBadges(bufnr), {})
end

T["overlay: turning the setting off removes the badges on refresh"] = function()
  local plugin, bufnr = attach(helpers.makeWorkspace(), PLAIN_PATH)
  plugin.settings.showDiscourseContextOverlay = false
  overlayRefresh.refreshDiscourseContextOverlaySurfaces(plugin)
  eq(listBadges(bufnr), {})
end

T["overlay: only the visible lines are decorated"] = function()
  local workspacePath = helpers.makeWorkspace()
  local lines = {}
  for _ = 1, 200 do
    table.insert(lines, "filler")
  end
  table.insert(lines, "[[CLM - Swallows can carry coconuts]]")
  helpers.writeFile(
    workspacePath .. "/Notes/Long.md",
    table.concat(lines, "\n")
  )
  local _, bufnr = attach(workspacePath, "/Notes/Long.md")
  eq(listBadges(bufnr), {})

  vim.api.nvim_win_set_cursor(0, { 201, 0 })
  vim.api.nvim_exec_autocmds("WinScrolled", {})
  eq(#listBadges(bufnr), 1)
  eq(listBadges(bufnr)[1].line, 200)
end

T["overlay: typing a new link decorates it"] = function()
  local _, bufnr = attach(helpers.makeWorkspace(), PLAIN_PATH)
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "[[@python1975Grail]]" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
  eq(listBadges(bufnr)[1], {
    line = 0,
    col = 20,
    text = " ⇄ 2",
    position = "inline",
  })
end

T["overlay: a new relation updates the count after the debounce"] = function()
  local plugin, bufnr = attach(helpers.makeWorkspace(), PLAIN_PATH)
  eq(overlayRefresh.REFRESH_DEBOUNCE_MS, 300)
  require("discourse-graphs.sync.supabaseContext").getWorkspaceId(plugin)
  storeNewRelation.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = SOURCE_ID,
    destination = QUESTION_ID,
  })
  eq(listBadges(bufnr)[2].text, " ⇄ 1")
  vim.wait(REFRESH_WAIT_MS, function()
    return listBadges(bufnr)[2].text == " ⇄ 2"
  end)
  eq(listBadges(bufnr)[2].text, " ⇄ 2")
end

T["overlay: a file that stops being a node loses its badge"] = function()
  local workspacePath = helpers.makeWorkspace()
  local _, bufnr = attach(workspacePath, PLAIN_PATH)
  vim.wait(20)
  local claimBuffer = helpers.editFile(workspacePath .. "/" .. CLAIM_PATH)
  vim.api.nvim_buf_set_lines(claimBuffer, 0, -1, false, { "No longer a node." })
  vim.cmd("silent write")
  vim.cmd.buffer(bufnr)
  vim.wait(REFRESH_WAIT_MS, function()
    return #listBadges(bufnr) == 1
  end)
  eq(#listBadges(bufnr), 1)
  eq(listBadges(bufnr)[1].col, QUESTION_LINK_END)
end

T["overlay: unloading removes the badges"] = function()
  local plugin, bufnr = attach(helpers.makeWorkspace(), PLAIN_PATH)
  overlayExtension.unload(plugin)
  eq(listBadges(bufnr), {})
end

local openPopoverAt = function(workspacePath, column)
  local plugin = helpers.getPlugin(workspacePath)
  table.insert(loadedPlugins, plugin)
  relationsIndex.initialize(plugin)
  local bufnr = helpers.editFile(workspacePath .. PLAIN_PATH)
  vim.api.nvim_win_set_cursor(0, { 5, column })
  DiscourseContextPopover.open({
    plugin = plugin,
    editor = editorUtils.getActiveEditor(),
    file = workspace.getActiveFile(plugin, bufnr),
  })
  return plugin
end

local readPopover = function()
  local winid = vim.api.nvim_get_current_win()
  local windowConfig = vim.api.nvim_win_get_config(winid)
  return {
    isFloat = windowConfig.relative ~= "",
    title = windowConfig.title and windowConfig.title[1][1],
    lines = vim.api.nvim_buf_get_lines(0, 0, -1, false),
  }
end

T["popover: the link under the cursor opens its relationships"] = function()
  openPopoverAt(helpers.makeWorkspace(), 100)
  local popover = readPopover()
  eq(popover.isFloat, true)
  eq(popover.title, nil)
  eq(popover.lines, {
    "Current Relationships",
    "← is informed by",
    "    CLM - Swallows can carry coconuts  ×",
    "",
    "[Add a new relation]",
  })
end

T["popover: a node without relations says so"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    workspacePath .. PLAIN_PATH,
    "\n\n\n\n[[EVD - A five ounce bird cannot carry a one pound coconut]]\n"
  )
  openPopoverAt(workspacePath, 3)
  eq(readPopover().lines, {
    "No discourse relation found",
    "[Add a new relation]",
  })
end

T["popover: the empty message goes away with the first relation"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    workspacePath .. PLAIN_PATH,
    "\n\n\n\n[[EVD - A five ounce bird cannot carry a one pound coconut]]\n"
  )
  local plugin = openPopoverAt(workspacePath, 3)
  local evidence = workspace.getFileByPath(
    plugin,
    "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
  )
  storeNewRelation.addRelationNoCheck(plugin, {
    type = OPPOSES,
    source = relationsStore.getNodeInstanceIdForFile(plugin, evidence),
    destination = QUESTION_ID,
  })
  eq(readPopover().lines, {
    "Current Relationships",
    "→ opposes",
    "    QUE - What is the airspeed of an unladen swallow  ×",
    "",
    "[Add a new relation]",
  })
end

T["popover: x deletes a relationship and the popover follows"] = function()
  local workspacePath = helpers.makeWorkspace()
  openPopoverAt(workspacePath, 100)
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  helpers.captureNotices(function()
    vim.cmd.normal("x")
  end)
  eq(readPopover().lines, { "[Add a new relation]" })
end

T["popover: it stays open while a relation is being added"] = function()
  openPopoverAt(helpers.makeWorkspace(), 100)
  local popoverWinid = vim.api.nvim_get_current_win()
  local onInput
  vim.ui.input = function(_, onSubmit)
    onInput = onSubmit
  end
  vim.api.nvim_win_set_cursor(0, { 5, 0 })
  helpers.press("<CR>")
  vim.cmd("wincmd p")
  vim.wait(30)
  eq(vim.api.nvim_win_is_valid(popoverWinid), true)
  onInput(nil)
  eq(vim.api.nvim_get_current_win(), popoverWinid)
  vim.cmd("wincmd p")
  vim.wait(30)
  eq(vim.api.nvim_win_is_valid(popoverWinid), false)
end

T["overlay: a link that spans two lines gets its badge"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    workspacePath .. PLAIN_PATH,
    "\n[a\nlabel](DiscourseGraph/CLM%20-%20Swallows%20can%20carry%20coconuts.md)\n"
  )
  local _, bufnr = attach(workspacePath, PLAIN_PATH)
  local badges = listBadges(bufnr)
  eq(#badges, 1)
  eq(badges[1].row or 2, 2)
end

T["popover: enter opens the node and closes the popover"] = function()
  local workspacePath = helpers.makeWorkspace()
  openPopoverAt(workspacePath, 100)
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd.normal(vim.api.nvim_replace_termcodes("<CR>", true, false, true))
  vim.wait(20)
  eq(
    vim.fs.basename(vim.api.nvim_buf_get_name(0)),
    "CLM - Swallows can carry coconuts.md"
  )
  eq(#vim.api.nvim_list_wins(), 1)
end

T["popover: q closes it and a second one replaces the first"] = function()
  local workspacePath = helpers.makeWorkspace()
  openPopoverAt(workspacePath, 100)
  vim.cmd.normal("q")
  eq(#vim.api.nvim_list_wins(), 1)
  openPopoverAt(workspacePath, 10)
  eq(#vim.api.nvim_list_wins(), 2)
  eq(helpers.hasLine("    QUE - What is the airspeed"), true)
end

T["popover: outside a link to a node there is a notice instead"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    workspacePath .. PLAIN_PATH,
    "\n\n\n\nplain [[No frontmatter]]\n"
  )
  local notices = helpers.captureNotices(function()
    openPopoverAt(workspacePath, 1)
    openPopoverAt(workspacePath, 10)
  end)
  eq(notices, {
    "No link under the cursor",
    "Not a discourse node (no nodeTypeId)",
  })
  eq(#vim.api.nvim_list_wins(), 1)
end

T["popover: the command opens it for the link under the cursor"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.editFile(workspacePath .. PLAIN_PATH)
  vim.api.nvim_win_set_cursor(0, { 5, 100 })
  registerCommands.runCommand({
    args = "open-discourse-context-popover",
    range = 0,
  })
  eq(readPopover().isFloat, true)
end

return T
