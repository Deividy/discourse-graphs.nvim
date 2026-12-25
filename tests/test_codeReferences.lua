local helpers = dofile("tests/helpers.lua")
local nodeForm = dofile("tests/nodeForm.lua")
local codeContext = require("discourse-graphs.utils.codeContext")
local codeReferences = require("discourse-graphs.utils.codeReferences")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local json = require("discourse-graphs.utils.json")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local CODE_PATH = "src/cache.lua"
local CODE = table.concat({
  "local M = {}",
  "",
  "function M.get(key)",
  "  return M.entries[key]",
  "end",
  "",
  "function M.clear()",
  "  M.entries = {}",
  "end",
  "",
  "return M",
  "",
}, "\n")
local CLAIM = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local VIEW_FILETYPE = "discourse-context-view"

local restore = function()
  vim.cmd("silent! only")
  helpers.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = restore } })

local openCode = function()
  vim.cmd("filetype on")
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(workspacePath .. "/" .. CODE_PATH, CODE)
  helpers.editFile(workspacePath .. "/" .. CODE_PATH)
  return helpers.getPlugin(workspacePath), workspacePath
end

local captureForm = function()
  local seen = {}
  helpers.standIn("components.ModifyNodeModal", {
    open = function(params)
      seen.params = params
    end,
  })
  return seen
end

local submit = function(plugin, seen, typeName, title)
  local nodeType
  for _, candidate in ipairs(plugin.settings.nodeTypes) do
    if candidate.name == typeName then
      nodeType = candidate
    end
  end
  return helpers.captureNotices(function()
    seen.params.onSubmit({ nodeType = nodeType, title = title })
  end)
end

local findNote = function(plugin, basename)
  for _, file in ipairs(workspace.getMarkdownFiles(plugin)) do
    if file.basename == basename then
      return file
    end
  end
  return nil
end

local getMarks = function()
  local namespace = vim.api.nvim_create_namespace("dg-code-references")
  return vim.tbl_map(function(mark)
    return { mark[2] + 1, vim.trim(mark[4].virt_text[1][1]) }
  end, vim.api.nvim_buf_get_extmarks(0, namespace, 0, -1, { details = true }))
end

local readView = function()
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    local bufnr = vim.api.nvim_win_get_buf(winid)
    if vim.bo[bufnr].filetype == VIEW_FILETYPE then
      return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), winid
    end
  end
  return nil, nil
end

local runGit = function(folder, arguments)
  local command = {
    "git",
    "-C",
    folder,
    "-c",
    "user.name=Ada",
    "-c",
    "user.email=ada@example.com",
    "-c",
    "commit.gpgsign=false",
  }
  local result = vim.system(vim.list_extend(command, arguments)):wait()
  assert(result.code == 0, result.stderr)
end

T["code: a selection becomes a node and the code is untouched"] = function()
  local plugin, workspacePath = openCode()
  local seen = captureForm()
  vim.cmd("3,5DG create-discourse-node")
  eq(seen.params.initialTitle, "")
  submit(plugin, seen, "Claim", "Lookups never fail")

  local note = assert(findNote(plugin, "CLM - Lookups never fail"))
  eq(frontmatterUtils.getFrontmatter(note).codeReferences, {
    "src/cache.lua#L3-L5",
  })
  local content = helpers.readFile(note.absolutePath)
  local body = table.concat({
    "`src/cache.lua#L3-L5` `M.get`",
    "",
    "```lua",
    "function M.get(key)",
    "  return M.entries[key]",
    "end",
    "```",
  }, "\n")
  eq(content:find(body, 1, true) ~= nil, true)
  eq(helpers.readFile(workspacePath .. "/" .. CODE_PATH), CODE)
  eq(vim.bo.modified, false)
  eq(getMarks(), { { 3, "● CLM - Lookups never fail" } })
end

T["code: without a selection the function at the cursor is taken"] = function()
  local plugin = openCode()
  local seen = captureForm()
  vim.api.nvim_win_set_cursor(0, { 8, 2 })
  vim.cmd("DG create-discourse-node")
  submit(plugin, seen, "Evidence", "Clear drops every entry")
  local note = assert(findNote(plugin, "EVD - Clear drops every entry"))
  eq(frontmatterUtils.getFrontmatter(note).codeReferences, {
    "src/cache.lua#L7-L9",
  })
end

T["code: outside a function the line at the cursor is taken"] = function()
  local plugin = openCode()
  local file = assert(workspace.getActiveFile(plugin))
  local editor = require("discourse-graphs.utils.editor").getActiveEditor()
  local context = codeContext.getCodeContext(editor, file)
  eq({ context.firstLine, context.lastLine, context.symbol }, { 1, 1, nil })
end

T["code: the whole form runs from a selection"] = function()
  local plugin = openCode()
  vim.cmd("3,5DG create-discourse-node")
  eq(nodeForm.findWindow() ~= nil, true)
  vim.api.nvim_win_close(nodeForm.findWindow(), true)
  eq(#getMarks(), 0)
  eq(plugin.workspacePath ~= nil, true)
end

T["code: an existing node takes more than one reference"] = function()
  local plugin = openCode()
  local seen = captureForm()
  local claim = assert(workspace.getFileByPath(plugin, CLAIM))
  for _, range in ipairs({ "3,5", "7,9", "7,9" }) do
    vim.cmd(range .. "DG create-discourse-node")
    seen.params.onSubmit({ selectedExistingNode = claim })
  end
  eq(frontmatterUtils.getFrontmatter(claim).codeReferences, {
    "src/cache.lua#L3-L5",
    "src/cache.lua#L7-L9",
  })
  local _, count = helpers.readFile(claim.absolutePath):gsub("```lua", "")
  eq(count, 2)
end

T["code: a reference follows its code and says when it changed"] = function()
  local plugin = openCode()
  local seen = captureForm()
  vim.cmd("7,9DG create-discourse-node")
  submit(plugin, seen, "Claim", "Clear is cheap")
  local file = assert(workspace.getActiveFile(plugin))

  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "-- one", "-- two" })
  local moved = codeReferences.getReferencesToFile(plugin, file)[1]
  eq({ moved.firstLine, moved.lastLine, moved.isChanged }, { 9, 11, false })

  vim.api.nvim_buf_set_lines(0, 9, 10, false, { "  M.entries = nil" })
  local changed = codeReferences.getReferencesToFile(plugin, file)[1]
  eq({ changed.firstLine, changed.isChanged }, { 9, true })
  vim.cmd("silent write")
  eq(getMarks(), { { 9, "● CLM - Clear is cheap (changed)" } })
end

T["code: the context view goes from the code to the node and back"] = function()
  local plugin = openCode()
  local seen = captureForm()
  vim.cmd("7,9DG create-discourse-node")
  submit(plugin, seen, "Claim", "Clear is cheap")
  vim.cmd("DG toggle-discourse-context")
  local lines, winid = readView()
  eq(lines, {
    "Discourse context",
    "",
    "Discourse nodes",
    "",
    "● CLM - Clear is cheap",
    "    src/cache.lua:7-9",
  })

  vim.api.nvim_set_current_win(winid)
  vim.api.nvim_win_set_cursor(winid, { 5, 0 })
  helpers.press("<CR>")
  eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), "CLM - Clear is cheap.md")
  eq(vim.list_slice(readView(), 5, 7), { "Code", "", "    src/cache.lua:7-9" })

  vim.api.nvim_set_current_win(winid)
  vim.api.nvim_win_set_cursor(winid, { 7, 0 })
  helpers.press("<CR>")
  eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), "cache.lua")
  eq(vim.api.nvim_win_get_cursor(0), { 7, 0 })
end

T["code: evidence can be related to the claim on the same code"] = function()
  local plugin, workspacePath = openCode()
  local seen = captureForm()
  vim.cmd("3,5DG create-discourse-node")
  submit(plugin, seen, "Claim", "Lookups never fail")
  vim.cmd("4,4DG create-discourse-node")
  local claim = assert(seen.params.currentFile)
  eq(claim.basename, "CLM - Lookups never fail")

  local claimTypeId = frontmatterUtils.getFrontmatter(claim).nodeTypeId
  local relation = vim.tbl_filter(function(candidate)
    return candidate.destinationId == claimTypeId
      and candidate.sourceId ~= claimTypeId
  end, plugin.settings.discourseRelations)[1]
  local evidenceType = vim.tbl_filter(function(candidate)
    return candidate.id == relation.sourceId
  end, plugin.settings.nodeTypes)[1]
  helpers.captureNotices(function()
    seen.params.onSubmit({
      nodeType = evidenceType,
      title = "Why",
      relationshipId = relation.id,
      relationshipTargetFile = claim,
    })
  end)
  local relationsPath = workspacePath .. "/.discourse-graphs/relations.json"
  local claimId = frontmatterUtils.getFrontmatter(claim).nodeInstanceId
  local relations = assert(json.decode(helpers.readFile(relationsPath)))
  local isRelated = false
  for _, id in ipairs(json.keys(relations.relations)) do
    local instance = relations.relations[id]
    isRelated = isRelated
      or instance.source == claimId
      or instance.destination == claimId
  end
  eq(isRelated, true)
end

T["code: a whole file of any kind is referenced by its path"] = function()
  local plugin, workspacePath = openCode()
  helpers.writeFile(workspacePath .. "/data/run.csv", "a,b\n")
  helpers.editFile(workspacePath .. "/data/run.csv")
  local seen = captureForm()
  vim.cmd("DG convert-current-page-to-discourse-node")
  eq(seen.params.initialTitle, "run")
  submit(plugin, seen, "Evidence", "First run")
  local note = assert(findNote(plugin, "EVD - First run"))
  eq(frontmatterUtils.getFrontmatter(note).codeReferences, { "data/run.csv" })
  eq(helpers.readFile(workspacePath .. "/data/run.csv"), "a,b\n")
  eq(getMarks(), { { 1, "● EVD - First run" } })
end

T["code: committed code is linked to its commit"] = function()
  local plugin, workspacePath = openCode()
  runGit(workspacePath, { "init", "-q" })
  runGit(workspacePath, {
    "remote",
    "add",
    "origin",
    "https://ada:hidden@example.com/lab/birds.git",
  })
  runGit(workspacePath, { "add", CODE_PATH })
  runGit(workspacePath, { "commit", "-q", "-m", "cache" })

  local editor = require("discourse-graphs.utils.editor").getActiveEditor()
  local file = assert(workspace.getActiveFile(plugin))
  eq(codeContext.getCodeContext(editor, file).url, nil)
  runGit(workspacePath, { "update-ref", "refs/remotes/origin/main", "HEAD" })
  local context = codeContext.getCodeContext(editor, file)
  local pattern = "^https://example%.com/lab/birds/blob/(%x+)/"
    .. "src/cache%.lua#L1%-L1$"
  eq(vim.startswith(context.url:match(pattern), context.commit), true)

  helpers.writeFile(workspacePath .. "/" .. CODE_PATH, CODE .. "-- edited\n")
  eq(codeContext.getCodeContext(editor, file).commit, nil)
end

T["code: remotes become web addresses without credentials"] = function()
  local wanted = "https://github.com/lab/birds"
  for _, remote in ipairs({
    "git@github.com:lab/birds.git",
    "https://github.com/lab/birds",
    "https://ada:hidden@github.com/lab/birds.git",
    "ssh://git@github.com:22/lab/birds.git",
  }) do
    eq(codeContext.getWebUrl(remote), wanted)
  end
  eq(codeContext.getWebUrl("/srv/birds.git"), nil)
end

T["code: node_modules is not searched for notes"] = function()
  local plugin, workspacePath = openCode()
  helpers.writeFile(workspacePath .. "/node_modules/pkg/README.md", "# pkg\n")
  eq(findNote(plugin, "README"), nil)
end

T["code: a tagged comment starts a node and stays as it is"] = function()
  local _, workspacePath = openCode()
  local path = workspacePath .. "/" .. CODE_PATH
  local tagged = "-- cache is slow #clm-candidate\n" .. CODE
  helpers.writeFile(path, tagged)
  vim.cmd("edit!")
  vim.api.nvim_win_set_cursor(0, { 1, 20 })
  local seen = captureForm()
  vim.cmd("DG create-node-from-tag")
  eq(seen.params.initialTitle, "cache is slow")
  eq(seen.params.initialNodeType.name, "Claim")
  eq(
    table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n") .. "\n",
    tagged
  )
end

T["code: code in a hidden folder is found again"] = function()
  local plugin, workspacePath = openCode()
  helpers.writeFile(workspacePath .. "/.github/ci.yml", "on: push\n")
  helpers.editFile(workspacePath .. "/.github/ci.yml")
  local seen = captureForm()
  vim.cmd("DG create-discourse-node")
  submit(plugin, seen, "Evidence", "It runs on push")
  eq(getMarks(), { { 1, "● EVD - It runs on push" } })
end

T["code: a node written by another program shows after a while"] = function()
  local plugin = openCode()
  local listener = require("discourse-graphs.utils.fileChangeListener")
  codeReferences.initialize(plugin)
  listener.initialize(plugin)
  local file = assert(workspace.getActiveFile(plugin))
  eq(#codeReferences.getReferencesToFile(plugin, file), 0)
  helpers.writeFile(
    plugin.workspacePath .. "/Other.md",
    "---\nnodeTypeId: node_Hq8-mPz4RtUe1WsXoK6Jv\ncodeReferences:\n  - "
      .. CODE_PATH
      .. "\n---\n"
  )
  local isFound = vim.wait(8000, function()
    return #codeReferences.getReferencesToFile(plugin, file) == 1
  end, 50)
  codeReferences.unload(plugin)
  listener.unload(plugin)
  eq(isFound, true)
end

return T
