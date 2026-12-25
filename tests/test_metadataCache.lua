local helpers = dofile("tests/helpers.lua")
local metadataCache = require("discourse-graphs.utils.metadataCache")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local CLAIM_TYPE_ID = "node_Hq8-mPz4RtUe1WsXoK6Jv"
local DAILY_NOTE_PATH = "Daily Notes/2026-12-24.md"
local LONG_KEY_COUNT = 400

local getFile = function(plugin, path)
  return assert(workspace.getFileByPath(plugin, path))
end

local listPaths = function(files)
  return vim.tbl_map(function(file)
    return file.path
  end, files)
end

T["metadataCache: frontmatter comes from the head of the file"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local frontmatter =
    metadataCache.getFrontmatter(plugin, getFile(plugin, CLAIM_PATH))
  eq(frontmatter.nodeTypeId, CLAIM_TYPE_ID)
  eq(frontmatter.source, "a user key that is not a relation")
end

T["metadataCache: a block longer than one chunk is read whole"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local keys = {}
  for index = 1, LONG_KEY_COUNT do
    table.insert(keys, string.format("key%d: value number %d", index, index))
  end
  local content = string.format(
    "---\n%s\nnodeTypeId: %s\n---\nBody\n",
    table.concat(keys, "\n"),
    CLAIM_TYPE_ID
  )
  helpers.writeFile(plugin.workspacePath .. "/Notes/Long.md", content)
  local frontmatter =
    metadataCache.getFrontmatter(plugin, getFile(plugin, "Notes/Long.md"))
  eq(frontmatter.nodeTypeId, CLAIM_TYPE_ID)
  eq(frontmatter.key400, "value number 400")
end

T["metadataCache: a note without frontmatter has none"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = getFile(plugin, "Notes/No frontmatter.md")
  eq(metadataCache.getFrontmatter(plugin, file), nil)
  eq(metadataCache.getFileCache(plugin, file).frontmatter, nil)
end

T["metadataCache: a missing file has no cache"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = workspace.makeFile(plugin, "Notes/Missing.md")
  eq(metadataCache.getFileCache(plugin, file), nil)
end

T["metadataCache: a file changed on disk is read again"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local path = plugin.workspacePath .. "/Notes/Changing.md"
  helpers.writeFile(path, "---\nnodeTypeId: first\n---\n")
  local file = getFile(plugin, "Notes/Changing.md")
  eq(metadataCache.getFrontmatter(plugin, file).nodeTypeId, "first")
  helpers.writeFile(path, "---\nnodeTypeId: second one\n---\n")
  eq(metadataCache.getFrontmatter(plugin, file).nodeTypeId, "second one")
end

T["metadataCache: an unsaved buffer wins over the disk"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local file = getFile(plugin, CLAIM_PATH)
  local bufnr = helpers.editFile(file.absolutePath)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
    "---",
    "nodeTypeId: unsaved",
    "---",
    "Typed but not written #clm-candidate",
  })
  local fileCache = metadataCache.getFileCache(plugin, file)
  eq(fileCache.frontmatter.nodeTypeId, "unsaved")
  eq(fileCache.tags, { { tag = "#clm-candidate", line = 3 } })
end

T["metadataCache: tags are read outside code and frontmatter"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local fileCache =
    metadataCache.getFileCache(plugin, getFile(plugin, DAILY_NOTE_PATH))
  eq(fileCache.tags, {
    { tag = "#clm-candidate", line = 2 },
    { tag = "#que-candidate", line = 3 },
    { tag = "#todo", line = 3 },
    { tag = "#evd-candidate", line = 4 },
    { tag = "#someday", line = 5 },
  })
end

T["metadataCache: the tag grammar follows Obsidian"] = function()
  local content = table.concat({
    "---",
    "tags: #not-a-tag",
    "---",
    "# Heading is not a tag",
    "#start-of-line and a nested #area/sub_topic-1 tag",
    "word#glued #123 [[Note#heading]] https://example.org/#anchor",
    "```lua",
    "#inside-fence",
    "```",
    "~~~",
    "#inside-tilde-fence",
    "~~~",
    "`#inline-code` then #after-code",
    "$$",
    "#inside-math",
    "$$",
    "%%",
    "#inside-comment",
    "%%",
    "#año-2026 #2026q4",
    "#claim\226\128\148note (#in-parens) *#in-emphasis* #a+b",
    "",
    "    #indented-code",
  }, "\n")
  eq(metadataCache.getTags(content), {
    { tag = "#start-of-line", line = 4 },
    { tag = "#area/sub_topic-1", line = 4 },
    { tag = "#after-code", line = 12 },
    { tag = "#año-2026", line = 19 },
    { tag = "#2026q4", line = 19 },
    { tag = "#claim", line = 20 },
    { tag = "#in-emphasis", line = 20 },
    { tag = "#a", line = 20 },
  })
end

T["metadataCache: a link resolves by path, then by name"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  local resolve = function(linkpath, sourcePath)
    local file =
      metadataCache.getFirstLinkpathDest(plugin, linkpath, sourcePath)
    return file and file.path
  end
  eq(resolve("CLM - Swallows can carry coconuts", ""), CLAIM_PATH)
  eq(resolve("clm - swallows can carry coconuts.md", ""), CLAIM_PATH)
  eq(resolve(CLAIM_PATH:gsub("%.md$", ""), ""), CLAIM_PATH)
  eq(
    resolve("Other Vault/CLM - Imported claim", "Notes/Plain note.md"),
    "import/Other Vault/CLM - Imported claim.md"
  )
  eq(resolve("./Plain note", "Notes/Windows note.md"), "Notes/Plain note.md")
  eq(resolve("No such note", "Notes/Plain note.md"), nil)
  eq(resolve("", "Notes/Plain note.md"), "Notes/Plain note.md")
  eq(resolve("Plain note#Heading", ""), nil)
end

T["metadataCache: files under the source folder win equal names"] = function()
  local plugin = helpers.getPlugin(helpers.makeWorkspace())
  helpers.writeFile(plugin.workspacePath .. "/Archive/Old/Twin.md", "far")
  helpers.writeFile(plugin.workspacePath .. "/Notes/Twin.md", "near")
  helpers.writeFile(plugin.workspacePath .. "/Notes/figure.png", "png")
  local resolve = function(linkpath, sourcePath)
    return metadataCache.getFirstLinkpathDest(plugin, linkpath, sourcePath).path
  end
  eq(resolve("Twin", "Notes/Plain note.md"), "Notes/Twin.md")
  eq(resolve("Twin", "Archive/Old/Source.md"), "Archive/Old/Twin.md")
  eq(resolve("Twin", "Daily Notes/2026-12-24.md"), "Notes/Twin.md")
  eq(resolve("figure.png", "Daily Notes/2026-12-24.md"), "Notes/figure.png")
end

T["metadataCache: a shorter path wins outside the source folder"] = function()
  local plugin = helpers.getPlugin(helpers.makeEmptyWorkspace())
  for _, path in ipairs({ "x/y/T.md", "long/T.md", "z/T.md" }) do
    helpers.writeFile(plugin.workspacePath .. "/" .. path, "t")
  end
  local resolve = function(linkpath, sourcePath)
    local file =
      metadataCache.getFirstLinkpathDest(plugin, linkpath, sourcePath)
    return file and file.path
  end
  eq(resolve("T", "x/note.md"), "x/y/T.md")
  eq(resolve("T", "other/note.md"), "z/T.md")
  eq(resolve("y/T", "z/note.md"), "x/y/T.md")
  eq(resolve("/T", "z/note.md"), nil)
  eq(resolve("/z/T", "x/note.md"), "z/T.md")
  eq(resolve("../z/T", "x/note.md"), "z/T.md")
end

return T
