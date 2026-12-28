local helpers = dofile("tests/helpers.lua")
local json = require("discourse-graphs.lib.json")
local templates = require("discourse-graphs.templates.templates")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local QUESTION, CLAIM = 1, 2

local makePlugin = function()
  local workspacePath = helpers.makeWorkspace()
  return helpers.getPlugin(workspacePath), workspacePath
end

local setTemplatesFolder = function(folder)
  require("discourse-graphs").setup({ templatesFolder = folder })
end

T["getTemplatePluginInfo: the folder comes from the config"] = function()
  local plugin = makePlugin()
  eq(templates.getTemplatePluginInfo(plugin), {
    isEnabled = true,
    folderPath = "templates",
  })
end

T["getTemplateFiles: direct markdown children, sorted by name"] = function()
  local plugin, workspacePath = makePlugin()
  helpers.writeFile(workspacePath .. "/templates/Alpha.md", "a")
  helpers.writeFile(workspacePath .. "/templates/notes.txt", "t")
  helpers.writeFile(workspacePath .. "/templates/Nested/Deep.md", "d")
  eq(templates.getTemplateFiles(plugin), { "Alpha", "Claim", "Question" })
end

T["getTemplateFiles: a missing folder lists nothing"] = function()
  local plugin = makePlugin()
  setTemplatesFolder("Nowhere")
  eq(templates.getTemplateFiles(plugin), {})
end

T["mergeFrontmatter: the current value wins over the template"] = function()
  local merged = templates.mergeFrontmatter(
    json.object({ status = "draft", rating = 1 }, { "status", "rating" }),
    json.object({ rating = 5, nodeTypeId = "x" }, { "rating", "nodeTypeId" })
  )
  eq(json.keys(merged), { "status", "rating", "nodeTypeId" })
  eq(merged.status, "draft")
  eq(merged.rating, 5)
  eq(merged.nodeTypeId, "x")
end

T["mergeFrontmatter: lists are joined without duplicates"] = function()
  local merged = templates.mergeFrontmatter(
    json.object({ tags = { "dg/claim", "shared" } }),
    json.object({ tags = { "shared", "mine" } })
  )
  eq(merged.tags, { "dg/claim", "shared", "mine" })
end

T["mergeFrontmatter: maps are merged key by key"] = function()
  local merged = templates.mergeFrontmatter(
    json.object({ meta = json.object({ a = 1, b = 2 }, { "a", "b" }) }),
    json.object({ meta = json.object({ b = 3, c = 4 }, { "b", "c" }) })
  )
  eq(json.keys(merged.meta), { "a", "b", "c" })
  eq({ merged.meta.a, merged.meta.b, merged.meta.c }, { 1, 3, 4 })
end

T["mergeFrontmatter: a list never merges with a scalar or a null"] = function()
  local merged = templates.mergeFrontmatter(
    json.object({ tags = { "a" }, lead = vim.NIL }, { "tags", "lead" }),
    json.object({ tags = "one", lead = { "x" } }, { "tags", "lead" })
  )
  eq(merged.tags, "one")
  eq(merged.lead, { "x" })
end

T["mergeFrontmatter: the template is not changed"] = function()
  local template = json.object({ tags = { "a" } })
  templates.mergeFrontmatter(template, json.object({ tags = { "b" } }))
  eq(template.tags, { "a" })
end

T["applyTemplate: frontmatter is merged and the body appended"] = function()
  local plugin, workspacePath = makePlugin()
  local path = workspacePath .. "/Notes/Target.md"
  helpers.writeFile(path, "---\ntags:\n  - mine\nstatus: final\n---\nBody\n")
  eq(
    templates.applyTemplate({
      plugin = plugin,
      targetFile = workspace.getFileByPath(plugin, "Notes/Target.md"),
      templateName = "Claim",
    }),
    true
  )
  eq(
    helpers.readFile(path),
    "---\ntags:\n  - dg/claim\n  - mine\nstatus: final\n---\nBody\n"
      .. "## Reasoning\n\n## Evidence\n"
  )
end

T["applyTemplate: a body-only template keeps the frontmatter"] = function()
  local plugin, workspacePath = makePlugin()
  local path = workspacePath .. "/Notes/No frontmatter.md"
  local before = helpers.readFile(path)
  eq(
    templates.applyTemplate({
      plugin = plugin,
      targetFile = workspace.getFileByPath(plugin, "Notes/No frontmatter.md"),
      templateName = "Question",
    }),
    true
  )
  eq(helpers.readFile(path), before .. "## Why it matters\n")
end

T["applyTemplate: a missing template or folder gives false"] = function()
  local plugin, workspacePath = makePlugin()
  local targetFile = workspace.getFileByPath(plugin, "Notes/Plain note.md")
  local before = helpers.readFile(targetFile.absolutePath)
  local apply = function()
    return templates.applyTemplate({
      plugin = plugin,
      targetFile = targetFile,
      templateName = "Missing",
    })
  end
  eq(apply(), false)
  setTemplatesFolder("")
  eq(apply(), false)
  eq(helpers.readFile(targetFile.absolutePath), before)
end

T["readTemplateContent: the whole template file is returned"] = function()
  local plugin = makePlugin()
  eq(
    templates.readTemplateContent({ plugin = plugin, templateName = "Claim" }),
    "---\nstatus: draft\ntags:\n  - dg/claim\n---\n"
      .. "## Reasoning\n\n## Evidence\n"
  )
  eq(
    templates.readTemplateContent({
      plugin = plugin,
      templateName = "Question.md",
    }),
    "## Why it matters\n"
  )
  eq(
    templates.readTemplateContent({ plugin = plugin, templateName = "Nope" }),
    nil
  )
end

T["createTemplateFile: the name is sanitized and returned"] = function()
  local plugin, workspacePath = makePlugin()
  eq(
    templates.createTemplateFile({
      plugin = plugin,
      templateName = "../../Evil\\name.MD",
      content = "body",
    }),
    {
      created = true,
      templateName = "..-..-Evil-name",
      path = "templates/..-..-Evil-name.md",
    }
  )
  eq(helpers.readFile(workspacePath .. "/templates/..-..-Evil-name.md"), "body")
end

T["createTemplateFile: an existing template is never overwritten"] = function()
  local plugin, workspacePath = makePlugin()
  local before = helpers.readFile(workspacePath .. "/templates/Claim.md")
  eq(
    templates.createTemplateFile({
      plugin = plugin,
      templateName = "Claim",
      content = "new",
    }),
    { created = false, reason = "template already exists" }
  )
  eq(helpers.readFile(workspacePath .. "/templates/Claim.md"), before)
end

T["createTemplateFile: a failed write is raised"] = function()
  local plugin, workspacePath = makePlugin()
  local folder = workspacePath .. "/templates"
  vim.uv.fs_chmod(folder, tonumber("555", 8))
  local ok, err = pcall(templates.createTemplateFile, {
    plugin = plugin,
    templateName = "New",
    content = "x",
  })
  vim.uv.fs_chmod(folder, tonumber("755", 8))
  eq(ok, false)
  eq(type(err.message), "string")
end

T["createTemplateFile: a missing templates folder is created"] = function()
  local plugin, workspacePath = makePlugin()
  setTemplatesFolder("New/Templates")
  eq(
    templates.createTemplateFile({
      plugin = plugin,
      templateName = "  ",
      content = "x",
    }).templateName,
    "Imported template"
  )
  eq(
    helpers.readFile(workspacePath .. "/New/Templates/Imported template.md"),
    "x"
  )
end

T["createTemplateFile: an empty templatesFolder is refused"] = function()
  local plugin, workspacePath = makePlugin()
  local params = { plugin = plugin, templateName = "T", content = "x" }
  setTemplatesFolder("")
  eq(templates.createTemplateFile(params), {
    created = false,
    reason = "Templates folder path is not configured",
  })
end

T["unique template name: the source is part of the name"] = function()
  local plugin, workspacePath = makePlugin()
  local params = {
    plugin = plugin,
    templateName = "Claim.md",
    sourceName = "Lab/Workspace",
    content = "imported",
  }
  eq(
    templates.getImportedTemplateFileName(params),
    "Claim (from Lab-Workspace)"
  )
  eq(templates.createTemplateFileWithUniqueName(params), {
    created = true,
    templateName = "Claim (from Lab-Workspace)",
    path = "templates/Claim (from Lab-Workspace).md",
  })
  eq(
    helpers.readFile(
      workspacePath .. "/templates/Claim (from Lab-Workspace).md"
    ),
    "imported"
  )
  eq(templates.createTemplateFileWithUniqueName(params), {
    created = false,
    reason = "template already imported from this space",
  })
end

T["getTemplateBasenameFromPath: only markdown has a basename"] = function()
  eq(templates.getTemplateBasenameFromPath("templates/Claim.md"), "Claim")
  eq(templates.getTemplateBasenameFromPath("Claim.MD"), "Claim")
  eq(templates.getTemplateBasenameFromPath("Meta/Claim.txt"), nil)
end

T["isDirectTemplateChild: nested files are not templates"] = function()
  local folderPath = "templates"
  eq(templates.isDirectTemplateChild("templates/Claim.md", folderPath), true)
  eq(
    templates.isDirectTemplateChild("templates/Sub/Claim.md", folderPath),
    false
  )
  eq(templates.isDirectTemplateChild("Other/Claim.md", folderPath), false)
end

T["template sync: a renamed template updates its node types"] = function()
  local plugin = makePlugin()
  local before = plugin.settings.nodeTypes[CLAIM].modified
  local result = templates.syncNodeTypeTemplatesOnTemplateFileChange({
    plugin = plugin,
    oldPath = "templates/Claim.md",
    newFile = workspace.makeFile(plugin, "templates/Assertion.md"),
  })
  eq(result, { updatedNodeTypeNames = { "Claim" }, action = "updated" })
  eq(plugin.settings.nodeTypes[CLAIM].template, "Assertion")
  eq(plugin.settings.nodeTypes[CLAIM].modified > before, true)
  eq(plugin.settings.nodeTypes[QUESTION].template, "Question")
end

T["template sync: a deleted or moved-out template is cleared"] = function()
  local plugin = makePlugin()
  eq(
    templates.syncNodeTypeTemplatesOnTemplateFileChange({
      plugin = plugin,
      oldPath = "templates/Claim.md",
    }),
    { updatedNodeTypeNames = { "Claim" }, action = "cleared" }
  )
  eq(plugin.settings.nodeTypes[CLAIM].template, nil)
  eq(
    templates.syncNodeTypeTemplatesOnTemplateFileChange({
      plugin = plugin,
      oldPath = "templates/Question.md",
      newFile = workspace.makeFile(plugin, "Archive/Question.md"),
    }),
    { updatedNodeTypeNames = { "Question" }, action = "cleared" }
  )
  eq(plugin.settings.nodeTypes[QUESTION].template, nil)
end

T["template sync: files that are not templates change nothing"] = function()
  local plugin = makePlugin()
  local unchanged = { updatedNodeTypeNames = {} }
  eq(
    templates.syncNodeTypeTemplatesOnTemplateFileChange({
      plugin = plugin,
      oldPath = "Notes/Claim.md",
    }),
    unchanged
  )
  eq(
    templates.syncNodeTypeTemplatesOnTemplateFileChange({
      plugin = plugin,
      oldPath = "templates/Unused.md",
    }),
    unchanged
  )
  eq(plugin.settings.nodeTypes[CLAIM].template, "Claim")
end

return T
