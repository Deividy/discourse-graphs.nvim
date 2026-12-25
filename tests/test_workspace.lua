local helpers = dofile("tests/helpers.lua")
local config = require("discourse-graphs.config")
local errors = require("discourse-graphs.utils.errors")
local file = require("discourse-graphs.utils.file")
local json = require("discourse-graphs.utils.json")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local NEW_RELATION_ID = "019d7399-0000-7000-8000-00000000000a"

local listNames = function(folder)
  local names = {}
  for name in vim.fs.dir(folder) do
    table.insert(names, name)
  end
  table.sort(names)
  return names
end

local addRelation = function(id)
  return function(data)
    data.relations[id] = json.object(
      { id = id, type = "t", source = "s", destination = "d", created = 1 },
      { "id", "type", "source", "destination", "created" }
    )
    data.lastModified = 2
  end
end

T["workspace: the root is the folder with .discourse-graphs"] = function()
  local workspacePath = helpers.makeWorkspace()
  eq(workspace.findWorkspacePath(workspacePath .. "/" .. CLAIM), workspacePath)
  eq(
    workspace.findWorkspacePath(workspacePath .. "/DiscourseGraph"),
    workspacePath
  )
  eq(workspace.findWorkspacePath(workspacePath), workspacePath)
  eq(
    workspace.findWorkspacePath(workspacePath .. "/New folder/New note.md"),
    workspacePath
  )
  local bufnr = helpers.editFile(workspacePath .. "/" .. CLAIM)
  eq(workspace.getWorkspacePath(bufnr), workspacePath)
end

T["workspace: a new root is the git root or the file's folder"] = function()
  local folder = helpers.makeTemporaryFolder()
  helpers.writeFile(folder .. "/deep/note.md", "")
  eq(workspace.findWorkspacePath(folder .. "/deep/note.md"), folder .. "/deep")
  vim.fn.mkdir(folder .. "/.git")
  eq(workspace.findWorkspacePath(folder .. "/deep/note.md"), folder)
end

T["workspace: the configured workspacePath wins over the search"] = function()
  local workspacePath = helpers.makeWorkspace()
  local other = helpers.makeTemporaryFolder()
  config.setup({ workspacePath = workspacePath })
  eq(workspace.findWorkspacePath(other .. "/note.md"), workspacePath)
end

T["workspace: data.json and relations.json have fixed places"] = function()
  eq(workspace.getDataFilePath("/v"), "/v/.discourse-graphs/data.json")
  eq(
    workspace.getRelationsFilePath("/v"),
    "/v/.discourse-graphs/relations.json"
  )
end

T["workspace: a file knows its workspace path, name and extension"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = helpers.getPlugin(workspacePath)
  local claim = workspace.getFileByPath(plugin, CLAIM)
  eq(claim, {
    path = CLAIM,
    name = "CLM - Swallows can carry coconuts.md",
    basename = "CLM - Swallows can carry coconuts",
    extension = "md",
    absolutePath = workspacePath .. "/" .. CLAIM,
  })
  eq(workspace.getFileByPath(plugin, workspacePath .. "/" .. CLAIM), claim)
  eq(workspace.getFileByPath(plugin, "missing.md"), nil)
  eq(workspace.getFileByPath(plugin, "DiscourseGraph"), nil)
  eq(workspace.makeFile(plugin, "/somewhere/else.md"), nil)
  eq(
    workspace.makeFile(plugin, "Sources/@python1975Grail.md").basename,
    "@python1975Grail"
  )
  eq(workspace.makeFile(plugin, "a.b/no extension").extension, "")
  eq(workspace.normalizePath("//a\\b//c/"), "a/b/c")
  helpers.editFile(workspacePath .. "/" .. CLAIM)
  eq(workspace.getActiveFile(plugin), claim)
end

T["workspace: markdown files are listed without hidden folders"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local paths = vim.tbl_map(function(one)
    return one.path
  end, workspace.getMarkdownFiles(plugin))
  eq(#paths, 12)
  eq(vim.list_contains(paths, CLAIM), true)
  eq(
    vim.list_contains(paths, "import/Other Vault/CLM - Imported claim.md"),
    true
  )
  for _, path in ipairs(paths) do
    eq(path:match("^%.") == nil and path:match("/%.") == nil, true)
  end
end

T["workspace: paths are normalized as Obsidian normalizes them"] = function()
  eq(workspace.normalizePath(""), "/")
  eq(workspace.normalizePath("/"), "/")
  eq(workspace.normalizePath("a\194\160b\226\128\175c.md"), "a b c.md")
  eq(workspace.normalizePath("Cafe\204\129.md"), "Caf\195\169.md")
end

T["workspace: an extension is lower case and never empty dots"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local shouting = assert(workspace.makeFile(plugin, "Notes/Loud.MD"))
  eq(shouting.extension, "md")
  eq(shouting.basename, "Loud")
  eq(shouting.name, "Loud.MD")
  eq(assert(workspace.makeFile(plugin, "Notes/dots..")).extension, "")
end

T["workspace: a file is found by its exact case only"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  eq(workspace.getFileByPath(plugin, "Notes/Plain note.md") ~= nil, true)
  eq(workspace.getFileByPath(plugin, "Notes/plain note.md"), nil)
  eq(workspace.getFileByPath(plugin, "notes/Plain note.md"), nil)
end

T["workspace: files are listed from the last name to the first"] = function()
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  for _, path in ipairs({ "a.md", "b/one.md", "b/two.md", "c.md" }) do
    helpers.writeFile(plugin.workspacePath .. "/" .. path, "x")
  end
  local paths = vim.tbl_map(function(one)
    return one.path
  end, workspace.getFiles(plugin))
  eq(paths, { "c.md", "b/two.md", "b/one.md", "a.md" })
end

T["workspace: links to files and folders outside are followed"] = function()
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  local outside = helpers.makeTemporaryFolder()
  helpers.writeFile(outside .. "/shared/Linked.md", "x")
  helpers.writeFile(outside .. "/Single.md", "x")
  helpers.writeFile(plugin.workspacePath .. "/Notes/Own.md", "x")
  local link = function(target, path)
    assert(vim.uv.fs_symlink(target, plugin.workspacePath .. "/" .. path))
  end
  link(outside .. "/shared", "Shared")
  link(outside .. "/shared", "Again")
  link(outside .. "/Single.md", "Single.md")
  link(plugin.workspacePath .. "/Notes", "Loop")
  link(outside .. "/gone.md", "Broken.md")
  local paths = vim.tbl_map(function(one)
    return one.path
  end, workspace.getFiles(plugin))
  eq(paths, { "Single.md", "Shared/Linked.md", "Notes/Own.md" })
  eq(workspace.read(workspace.getFileByPath(plugin, "Shared/Linked.md")), "x")
end

T["rename: only the case of a name can change"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local note = assert(workspace.getFileByPath(plugin, "Notes/Plain note.md"))
  local bufnr = helpers.editFile(note.absolutePath)
  local renamed, err = workspace.rename(plugin, note, "Notes/PLAIN note.md")
  eq(err, nil)
  eq(renamed.path, "Notes/PLAIN note.md")
  eq(
    vim.list_contains(
      listNames(plugin.workspacePath .. "/Notes"),
      "PLAIN note.md"
    ),
    true
  )
  eq(vim.fs.basename(vim.api.nvim_buf_get_name(bufnr)), "PLAIN note.md")
  local result = workspace.process(renamed, function(content)
    return content .. "More.\n"
  end)
  eq(result.error, nil)
  eq(vim.endswith(helpers.readFile(renamed.absolutePath), "More.\n"), true)
end

T["rename: an occupied path is refused in the words of Obsidian"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local note = assert(workspace.getFileByPath(plugin, "Notes/Plain note.md"))
  local renamed, err = workspace.rename(plugin, note, CLAIM)
  eq(renamed, nil)
  eq(err.message, "Destination file already exists!")
  eq(workspace.rename(plugin, note, note.path), note)
end

T["workspace: stat gives milliseconds and size"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local stats = workspace.stat(workspace.getFileByPath(plugin, CLAIM))
  eq(stats.size, #helpers.readFile(plugin.workspacePath .. "/" .. CLAIM))
  eq(stats.mtime > 1700000000000, true)
  eq(stats.mtime == math.floor(stats.mtime), true)
  eq(workspace.stat(plugin.workspacePath .. "/missing.md"), nil)
end

T["process: a changed file is written whole, with no leftovers"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspacePath .. "/Notes/Plain note.md"
  local before = listNames(workspacePath .. "/Notes")
  local result = workspace.process(path, function(content)
    return content .. "More.\n"
  end)
  eq(result.outcome, "written")
  eq(result.target, "disk")
  eq(vim.endswith(helpers.readFile(path), "the question]].\nMore.\n"), true)
  eq(result.content, helpers.readFile(path))
  eq(listNames(workspacePath .. "/Notes"), before)
end

T["process: the same content or nil is unchanged and not written"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Plain note.md"
  local before = vim.uv.fs_stat(path).mtime
  eq(
    workspace.process(path, function(content)
      return content
    end).outcome,
    "unchanged"
  )
  eq(
    workspace.process(path, function()
      return nil
    end).outcome,
    "unchanged"
  )
  eq(vim.uv.fs_stat(path).mtime, before)
end

T["process: an error from the transform is never written"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Plain note.md"
  local content = helpers.readFile(path)
  local result = workspace.process(path, function()
    return nil, errors.new("malformedJson", "nope")
  end)
  eq(result.outcome, "unreadable")
  eq(result.error.code, "malformedJson")
  eq(helpers.readFile(path), content)
end

T["process: a missing file is unreadable unless it may be created"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/New.md"
  local missing = workspace.process(path, function()
    return "x"
  end)
  eq(missing.outcome, "unreadable")
  eq(missing.error.code, "fileNotFound")
  local created = workspace.process(path, function(content)
    eq(content, nil)
    return "x"
  end, { create = true })
  eq(created.outcome, "written")
  eq(helpers.readFile(path), "x")
end

T["process: a version it was not shown is never overwritten"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Plain note.md"
  local lastKnown = helpers.readFile(path)
  helpers.writeFile(path, "Changed by Obsidian.\n")
  local wasCalled = false
  local result = workspace.process(path, function()
    wasCalled = true
    return "mine"
  end, { lastKnown = lastKnown })
  eq(result.outcome, "diverged")
  eq(result.onDisk, "Changed by Obsidian.\n")
  eq(wasCalled, false)
  eq(helpers.readFile(path), "Changed by Obsidian.\n")
end

T["process: a write that lands mid transform is merged, not lost"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Plain note.md"
  local calls = 0
  local result = workspace.process(path, function(content)
    calls = calls + 1
    if calls == 1 then
      helpers.writeFile(path, "Obsidian wrote this meanwhile.\n")
    end
    return content .. "Ours.\n"
  end)
  eq(result.outcome, "written")
  eq(calls, 2)
  eq(helpers.readFile(path), "Obsidian wrote this meanwhile.\nOurs.\n")
end

T["process: a file that never stops changing is still written"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Plain note.md"
  local calls = 0
  local result = workspace.process(path, function(content)
    calls = calls + 1
    helpers.writeFile(path, string.format("Rewrite %d.\n", calls))
    return content .. "Ours.\n"
  end)
  eq(result.outcome, "written")
  eq(helpers.readFile(path), string.format("Rewrite %d.\nOurs.\n", calls - 1))
end

T["process: a write keeps the birth time and the inode"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Plain note.md"
  local getIdentity = function()
    local stats = vim.uv.fs_stat(path)
    return { stats.birthtime, stats.ino }
  end
  local addLine = function(content)
    return content .. "More.\n"
  end
  local before = getIdentity()
  vim.uv.sleep(20)
  eq(workspace.modify(path, "Modified.\n"), true)
  eq(getIdentity(), before)
  eq(workspace.process(path, addLine).outcome, "written")
  eq(getIdentity(), before)

  local bufnr = helpers.editFile(path)
  vim.bo[bufnr].backupcopy = "no"
  eq(workspace.process(path, addLine).target, "disk")
  eq(getIdentity(), before)
  eq(vim.bo[bufnr].backupcopy, "no")
  eq(helpers.readFile(path), "Modified.\nMore.\nMore.\n")
end

T["process: the file mode survives a write"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Plain note.md"
  vim.uv.fs_chmod(path, 384)
  workspace.process(path, function()
    return "x"
  end)
  eq(vim.uv.fs_stat(path).mode % 4096, 384)
end

T["process: a clean buffer takes the text on disk first"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Plain note.md"
  local bufnr = helpers.editFile(path)
  vim.bo[bufnr].autoread = false
  vim.o.autoread = false
  helpers.writeFile(path, "Changed by Obsidian.\n")
  local result = workspace.process(path, function(content)
    return content .. "Ours.\n"
  end)
  vim.o.autoread = true
  eq(result.outcome, "written")
  eq(helpers.readFile(path), "Changed by Obsidian.\nOurs.\n")
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
    "Changed by Obsidian.",
    "Ours.",
  })
end

T["process: read gives the unsaved buffer, not the disk"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/No frontmatter.md"
  local bufnr = helpers.editFile(path)
  eq(workspace.read(path), helpers.readFile(path))
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "Edited." })
  eq(workspace.read(path), "Edited.\n\n---\n\nWith a horizontal rule.\n")
  eq(workspace.findBuffer(path), bufnr)
end

T["workspace: modify replaces the whole file without reading it"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspace.getRelationsFilePath(workspacePath)
  helpers.writeFile(path, "{ not json")
  eq(workspace.modify(path, '{"version":1}'), true)
  eq(helpers.readFile(path), '{"version":1}')
  eq(#vim.fn.glob(workspacePath .. "/.*.tmp", true, true), 0)

  local _, err =
    workspace.modify(workspacePath .. "/missing/folder/file.json", "{}")
  eq(err.code, "unreadable")
end

T["workspace: create refuses a path that is taken"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local created = assert(workspace.create(plugin, "Notes/Fresh.md", ""))
  eq(created.path, "Notes/Fresh.md")
  eq(helpers.readFile(created.absolutePath), "")
  local again, err = workspace.create(plugin, "Notes/Fresh.md", "x")
  eq(again, nil)
  eq(err.code, "fileExists")
  local nowhere, folderError =
    workspace.create(plugin, "No folder/Fresh.md", "x")
  eq(nowhere, nil)
  eq(folderError.code, "unreadable")
end

T["workspace: the listing follows files added and removed"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local listPaths = function()
    return vim.tbl_map(function(file)
      return file.path
    end, workspace.getMarkdownFiles(plugin))
  end
  local before = listPaths()

  helpers.writeFile(plugin.workspacePath .. "/Notes/Deep/New note.md", "new")
  helpers.writeFile(plugin.workspacePath .. "/Notes/image.png", "png")
  local added = listPaths()
  eq(vim.list_contains(added, "Notes/Deep/New note.md"), true)
  eq(vim.list_contains(added, "Notes/image.png"), false)
  eq(#added, #before + 1)
  local allPaths = vim.tbl_map(function(file)
    return file.path
  end, workspace.getFiles(plugin))
  eq(vim.list_contains(allPaths, "Notes/image.png"), true)

  vim.fn.delete(plugin.workspacePath .. "/Notes/Deep", "rf")
  eq(listPaths(), before)
end

T["workspace: create writes a path that only a buffer holds"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local bufnr = helpers.editFile(plugin.workspacePath .. "/Notes/Fresh.md")
  local created = assert(workspace.create(plugin, "Notes/Fresh.md", "new\n"))
  eq(helpers.readFile(created.absolutePath), "new\n")
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { "new" })
  eq(vim.bo[bufnr].modified, false)

  local unsaved = helpers.editFile(plugin.workspacePath .. "/Notes/Draft.md")
  vim.api.nvim_buf_set_lines(unsaved, 0, -1, false, { "typed" })
  local draft = assert(workspace.create(plugin, "Notes/Draft.md", "made\n"))
  eq(helpers.readFile(draft.absolutePath), "made\n")
  eq(vim.api.nvim_buf_get_lines(unsaved, 0, -1, false), { "typed" })
end

T["workspace: folders are created and unique names found"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  assert(file.checkAndCreateFolder(plugin, "Deep/Folder/Here"))
  assert(file.checkAndCreateFolder(plugin, "Deep/Folder/Here"))
  assert(file.checkAndCreateFolder(plugin, ""))
  eq(workspace.exists(plugin.workspacePath .. "/Deep/Folder/Here"), true)

  local unique = function(filename)
    return file.getNewUniqueFilepath({
      plugin = plugin,
      filename = filename,
      folderpath = "Notes",
    })
  end
  eq(unique("Brand new.md"), "Notes/Brand new.md")
  eq(unique("Plain note.md"), "Notes/Plain note 1.md")
  assert(workspace.create(plugin, "Notes/Plain note 1.md", ""))
  eq(unique("Plain note.md"), "Notes/Plain note 2.md")
end

T["workspace: append, rename and delete act on the file"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local note = workspace.getFileByPath(plugin, "Notes/No frontmatter.md")
  eq(workspace.append(note, "\n![[figure.png]]\n").outcome, "written")
  local appended = helpers.readFile(note.absolutePath)
  eq(vim.endswith(appended, "rule.\n\n![[figure.png]]\n"), true)

  local taken, takenError =
    workspace.rename(plugin, note, "Notes/Plain note.md")
  eq(taken, nil)
  eq(takenError.code, "fileExists")

  local renamed = assert(workspace.rename(plugin, note, "Moved/Renamed.md"))
  eq(renamed.path, "Moved/Renamed.md")
  eq(workspace.exists(note), false)
  eq(workspace.exists(renamed), true)
  assert(workspace.delete(renamed))
  eq(workspace.exists(renamed), false)
end

return T
