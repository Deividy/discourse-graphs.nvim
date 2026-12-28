local helpers = dofile("tests/helpers.lua")
local editorMenuUtils = require("discourse-graphs.commands.editorMenuUtils")
local editorUtils = require("discourse-graphs.host.editor")
local nodeForm = dofile("tests/nodeForm.lua")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality

local CLAIM = 2
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local IMAGE_PATH = "attachments/swallow in flight.png"

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      require("discourse-graphs").setup({ attach = false })
    end,
    post_case = helpers.cleanup,
  },
})

local makeWorkspaceWithImage = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(workspacePath .. "/" .. IMAGE_PATH, "png")
  local plugin = helpers.getPlugin(workspacePath)
  return plugin, workspacePath, workspace.getFileByPath(plugin, IMAGE_PATH)
end

T["isImageFile: image extensions match in any letter case"] = function()
  local extensions = {
    "png",
    "jpg",
    "jpeg",
    "gif",
    "svg",
    "bmp",
    "webp",
    "avif",
    "tif",
    "tiff",
    "PNG",
    "JpEg",
  }
  for _, extension in ipairs(extensions) do
    eq(editorMenuUtils.isImageFile({ extension = extension }), true)
  end
  for _, extension in ipairs({ "md", "pdf", "pngx", "jpe", "" }) do
    eq(editorMenuUtils.isImageFile({ extension = extension }), false)
  end
end

T["convert image: a new node embeds the image"] = function()
  local plugin, workspacePath, imageFile = makeWorkspaceWithImage()
  helpers.captureNotices(function()
    editorMenuUtils.openConvertImageToNodeModal({
      plugin = plugin,
      imageFile = imageFile,
      disableExistingNodeSearch = true,
    })
    eq(nodeForm.read().placeholder, "Enter content")
    nodeForm.write("Swallow in flight")
    nodeForm.selectType("Claim")
    nodeForm.press("<CR>")
  end)
  local content = helpers.readFile(
    workspacePath .. "/DiscourseGraph/CLM - Swallow in flight.md"
  )
  eq(
    (content:gsub("nodeInstanceId: [^\n]+\n", "")),
    "---\nnodeTypeId: node_Hq8-mPz4RtUe1WsXoK6Jv\nstatus: draft\n"
      .. "tags:\n  - dg/claim\n---\n## Reasoning\n\n## Evidence\n"
      .. "\n![[swallow in flight.png]]\n"
  )
end

T["convert image: an existing node gets the image appended"] = function()
  local plugin, workspacePath, imageFile = makeWorkspaceWithImage()
  local claim = workspace.getFileByPath(plugin, CLAIM_PATH)
  local before = helpers.readFile(claim.absolutePath)
  helpers.standInQueryEngine({ claim })
  editorMenuUtils.openConvertImageToNodeModal({
    plugin = plugin,
    imageFile = imageFile,
  })
  nodeForm.write("coconuts")
  eq(nodeForm.waitForRow(claim.basename), true)
  nodeForm.press("<Down><CR><CR>")
  eq(
    helpers.readFile(workspacePath .. "/" .. CLAIM_PATH),
    before .. "\n![[swallow in flight.png]]\n"
  )
end

T["convert image: the open note's embed becomes a node link"] = function()
  local plugin, workspacePath, imageFile = makeWorkspaceWithImage()
  helpers.writeFile(
    workspacePath .. "/Notes/Gallery.md",
    "Other ![[missing.png]] first ![[swallow in flight.png|200]] "
      .. "then ![[swallow in flight.png]].\n"
  )
  local bufnr = helpers.editFile(workspacePath .. "/Notes/Gallery.md")
  helpers.captureNotices(function()
    editorMenuUtils.openConvertImageToNodeModal({
      plugin = plugin,
      imageFile = imageFile,
      initialNodeType = plugin.settings.nodeTypes[CLAIM],
      disableExistingNodeSearch = true,
    })
    nodeForm.write("Swallow in flight")
    nodeForm.press("<CR>")
  end)
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
    "Other ![[missing.png]] first [[CLM - Swallow in flight]] "
      .. "then ![[swallow in flight.png]].",
  })
end

T["convert image: a markdown embed is replaced too"] = function()
  local plugin, workspacePath, imageFile = makeWorkspaceWithImage()
  helpers.writeFile(
    workspacePath .. "/Notes/Gallery.md",
    "![a bird](../attachments/swallow%20in%20flight.png)\n"
  )
  local bufnr = helpers.editFile(workspacePath .. "/Notes/Gallery.md")
  helpers.captureNotices(function()
    editorMenuUtils.openConvertImageToNodeModal({
      plugin = plugin,
      imageFile = imageFile,
      initialNodeType = plugin.settings.nodeTypes[CLAIM],
      disableExistingNodeSearch = true,
    })
    nodeForm.write("Bird")
    nodeForm.press("<CR>")
  end)
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { "[[CLM - Bird]]" })
end

T["convert image: a name that cannot be a node creates nothing"] = function()
  local plugin, workspacePath, imageFile = makeWorkspaceWithImage()
  local notices = helpers.captureNotices(function()
    editorMenuUtils.openConvertImageToNodeModal({
      plugin = plugin,
      imageFile = imageFile,
      initialNodeType = plugin.settings.nodeTypes[CLAIM],
      disableExistingNodeSearch = true,
    })
    nodeForm.write("a | b")
    nodeForm.press("<CR>")
  end)
  eq(#notices, 1)
  eq(vim.api.nvim_win_get_config(0).relative, "editor")
  eq(workspace.exists(workspacePath .. "/DiscourseGraph/CLM - a | b.md"), false)
end

T["convert image: embeds in frontmatter and code are skipped"] = function()
  local plugin, workspacePath, imageFile = makeWorkspaceWithImage()
  local lines = {
    "---",
    'cover: "![[swallow in flight.png]]"',
    "---",
    "`![[swallow in flight.png]]`",
    "```",
    "![[swallow in flight.png]]",
    "```",
    "![[swallow in flight.png]]",
  }
  helpers.writeFile(
    workspacePath .. "/Notes/Gallery.md",
    table.concat(lines, "\n") .. "\n"
  )
  local bufnr = helpers.editFile(workspacePath .. "/Notes/Gallery.md")
  helpers.captureNotices(function()
    editorMenuUtils.openConvertImageToNodeModal({
      plugin = plugin,
      imageFile = imageFile,
      initialNodeType = plugin.settings.nodeTypes[CLAIM],
      disableExistingNodeSearch = true,
    })
    nodeForm.write("Bird")
    nodeForm.press("<CR>")
  end)
  lines[8] = "[[CLM - Bird]]"
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), lines)
end

T["convert image: the embed under the cursor opens the form"] = function()
  local plugin, workspacePath = makeWorkspaceWithImage()
  helpers.writeFile(
    workspacePath .. "/Notes/Gallery.md",
    "A ![[swallow in flight.png|200]] flies\n"
  )
  local bufnr = helpers.editFile(workspacePath .. "/Notes/Gallery.md")
  local convertAt = function(column)
    vim.api.nvim_win_set_cursor(0, { 1, column })
    editorMenuUtils.convertImageEmbedAtCursor({
      plugin = plugin,
      editor = editorUtils.getActiveEditor(),
      file = workspace.getActiveFile(plugin, bufnr),
    })
  end
  convertAt(0)
  eq(nodeForm.findWindow(), nil)
  convertAt(5)
  eq(
    nodeForm.read().placeholder,
    "Search for existing nodes or enter new content"
  )
end

return T
