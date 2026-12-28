local helpers = dofile("tests/helpers.lua")
local frontmatter = require("discourse-graphs.host.frontmatter")
local json = require("discourse-graphs.lib.json")
local yamlParser = require("discourse-graphs.lib.yamlParser")
local yamlWriter = require("discourse-graphs.lib.yamlWriter")

local splitFrontmatter = frontmatter.splitFrontmatter

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local QUESTION =
  "/DiscourseGraph/QUE - What is the airspeed of an unladen swallow.md"
local CLAIM = "/DiscourseGraph/CLM - Swallows can carry coconuts.md"
local EVIDENCE =
  "/DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local SOURCE = "/Sources/@python1975Grail.md"
local IMPORTED = "/import/Other Vault/CLM - Imported claim.md"
local WINDOWS_NOTE = "/Notes/Windows note.md"
local NO_FRONTMATTER = "/Notes/No frontmatter.md"
local NODE_FILES =
  { QUESTION, CLAIM, EVIDENCE, SOURCE, IMPORTED, WINDOWS_NOTE, NO_FRONTMATTER }

local listMarkdownFiles
listMarkdownFiles = function(folder, files)
  for name, kind in vim.fs.dir(folder) do
    local path = vim.fs.joinpath(folder, name)
    if kind == "directory" then
      listMarkdownFiles(path, files)
    elseif name:match("%.md$") then
      table.insert(files, path)
    end
  end
  return files
end

T["split: the block counts only at the very start of the file"] = function()
  eq(splitFrontmatter("---\na: 1\n---\nbody").yaml, "a: 1")
  eq(splitFrontmatter("---\na: 1\n---\nbody").body, "body")
  eq(splitFrontmatter("---\n---\nbody").yaml, "")
  eq(splitFrontmatter("text\n---\na: 1\n---\n").yaml, nil)
  eq(splitFrontmatter("---\na: 1\nno end").yaml, nil)
  eq(splitFrontmatter("--- x\na: 1\n---\n").yaml, nil)
  eq(splitFrontmatter("---\r\na: 1\r\n--- \t\r\nbody").yaml, "a: 1")
  eq(splitFrontmatter("---\na: 1\n---").body, "")
end

T["split: the body starts where the properties end"] = function()
  local block = "---\na: 1\n---\n"
  local withMark = "\239\187\191" .. block .. "body"
  eq(frontmatter.readFrontmatter(withMark).a, 1)
  eq(splitFrontmatter(withMark), { yaml = "a: 1", body = "body" })

  local withSpaces = "---  \na: 1\n---\nbody"
  eq(frontmatter.readFrontmatter(withSpaces), nil)
  eq(splitFrontmatter(withSpaces), { body = withSpaces })
end

T["yaml: reads the scalars upstream writes"] = function()
  local yaml = table.concat({
    "plain: in progress",
    'double: "[[Experiment]]"',
    "single: 'it''s'",
    'escaped: "a\\tb\\n\\"c\\" \\u00e9"',
    'empty: ""',
    "nothing:",
    "tilde: ~",
    "integer: 3",
    "timestamp: 1775758395954",
    "decimal: -2.5",
    "yes: true",
    "no: False",
    "id: 019ddeb2-6af8-7af8-aba8-587d1e23e64a",
    "url: http://example.test/a#b",
    "commented: value # note",
    "date: 2026-12-24",
  }, "\n")
  local value = assert(yamlParser.parse(yaml))
  eq(value.plain, "in progress")
  eq(value.double, "[[Experiment]]")
  eq(value.single, "it's")
  eq(value.escaped, 'a\tb\n"c" \195\169')
  eq(value.empty, "")
  eq(value.nothing, vim.NIL)
  eq(value.tilde, vim.NIL)
  eq(value.integer, 3)
  eq(value.timestamp, 1775758395954)
  eq(value.decimal, -2.5)
  eq(value.yes, true)
  eq(value.no, false)
  eq(value.id, "019ddeb2-6af8-7af8-aba8-587d1e23e64a")
  eq(value.url, "http://example.test/a#b")
  eq(value.commented, "value")
  eq(value.date, "2026-12-24")
  eq(json.keys(value)[1], "plain")
  eq(json.keys(value)[16], "date")
end

T["yaml: reads lists in block and flow form"] = function()
  local yaml = table.concat({
    "indented:",
    "  - a",
    '  - "b c"',
    "flush:",
    "- x",
    "- y",
    'flow: [one, "two, three", 4]',
    "spanning: [a,",
    "  b]",
    "none: []",
    "objects:",
    "  - name: first",
    "    size: 1",
    "  - name: second",
  }, "\n")
  local value = assert(yamlParser.parse(yaml))
  eq(value.indented, { "a", "b c" })
  eq(value.flush, { "x", "y" })
  eq(value.flow, { "one", "two, three", 4 })
  eq(value.spanning, { "a", "b" })
  eq(value.none, {})
  eq(value.objects[1].name, "first")
  eq(value.objects[1].size, 1)
  eq(value.objects[2].name, "second")
end

T["yaml: reads nested maps and block scalars"] = function()
  local yaml = table.concat({
    "importedAssets:",
    "  3f2a9c1b: import/Other Vault/attachments/figure.png",
    "  inner:",
    "    deep: 1",
    "flow: { a: 1, b: [x] }",
    "literal: |-",
    "  first: line",
    "",
    "  third",
    "clipped: |",
    "  one",
    "folded: >-",
    "  joined",
    "  words",
    "after: done",
  }, "\n")
  local value = assert(yamlParser.parse(yaml))
  eq(
    value.importedAssets["3f2a9c1b"],
    "import/Other Vault/attachments/figure.png"
  )
  eq(value.importedAssets.inner.deep, 1)
  eq(value.flow.a, 1)
  eq(value.flow.b, { "x" })
  eq(value.literal, "first: line\n\nthird")
  eq(value.clipped, "one\n")
  eq(value.folded, "joined words")
  eq(value.after, "done")
end

T["yaml: what it cannot read is an error, not a guess"] = function()
  local samples = {
    "a: [unclosed",
    'a: "unterminated',
    "a: 1\na: 2",
    "a: *missing",
    "a: 1\n   b: 2\n  c: 3",
    "- top\n- level\nkey: mixed",
  }
  for _, sample in ipairs(samples) do
    local value, err = yamlParser.parse(sample)
    eq(value, nil)
    eq(err.code, "malformedFrontmatter")
  end
end

T["yaml: writes values the way upstream does"] = function()
  local value = json.object({}, {})
  value.nodeTypeId = "node_fX2kQ9wLr7TzN0aVbY3cD"
  value.template = "[[Question]]"
  value.alias = "@handle"
  value.status = "in progress"
  value.keywords = ""
  value.lead = vim.NIL
  value.looksLikeNumber = "42"
  value.looksLikeBoolean = "true"
  value.colon = "a: b"
  value.rating = 3
  value.lastModified = 1775759000000
  value.done = false
  value.tags = { "a", "dg/claim" }
  value.none = {}
  value.importedAssets = json.object({ hash = "path/to file.png" })
  value.abstract = "one\ntwo"
  eq(
    yamlWriter.stringify(value),
    table.concat({
      "nodeTypeId: node_fX2kQ9wLr7TzN0aVbY3cD",
      'template: "[[Question]]"',
      'alias: "@handle"',
      "status: in progress",
      'keywords: ""',
      "lead:",
      'looksLikeNumber: "42"',
      'looksLikeBoolean: "true"',
      'colon: "a: b"',
      "rating: 3",
      "lastModified: 1775759000000",
      "done: false",
      "tags:",
      "  - a",
      "  - dg/claim",
      "none: []",
      "importedAssets:",
      "  hash: path/to file.png",
      "abstract: |-",
      "  one",
      "  two",
      "",
    }, "\n")
  )
end

T["yaml: what it writes it reads back the same"] = function()
  local value = json.object({}, {})
  value.text = 'quote " and \\ and \t tab'
  value.multi = "a\n\nb\n"
  value.list = { "x: y", "- dash", "#hash", " padded ", 1.5, true, vim.NIL }
  value.objects = { json.object({ a = 1, b = { "c" } }, { "a", "b" }) }
  value.map = json.object({ ["key: odd"] = "v", empty = json.object({}) })
  local parsed = assert(yamlParser.parse(yamlWriter.stringify(value)))
  eq(vim.deep_equal(parsed, value), true)
end

T["frontmatter: parseFrontmatter gives the fields and the body"] = function()
  local parsed = frontmatter.parseFrontmatter(
    "---\nnodeTypeId: 7f3a9c12-4b8e\nimportedFromRid: rid://abc-123\n---\nbody"
  )
  eq(parsed.frontmatter.nodeTypeId, "7f3a9c12-4b8e")
  eq(parsed.frontmatter.importedFromRid, "rid://abc-123")
  eq(parsed.body, "body")
end

T["frontmatter: no block or bad yaml is an empty frontmatter"] = function()
  eq(next(frontmatter.parseFrontmatter("just body").frontmatter), nil)
  eq(frontmatter.parseFrontmatter("just body").body, "just body")
  local broken = frontmatter.parseFrontmatter("---\na: [unclosed\n---\nbody")
  eq(next(broken.frontmatter), nil)
  eq(broken.body, "body")
end

T["yaml: anchors and tags read as the library does"] = function()
  local value = assert(yamlParser.parse(table.concat({
    "base: &base [a, b]",
    "same: *base",
    "text: !!str 12",
    "nested:",
    "  - - x",
    "    - y",
    "  - - z",
  }, "\n")))
  eq(value.same, { "a", "b" })
  eq(value.text, "12")
  eq(value.nested, { { "x", "y" }, { "z" } })
end

local stringifyOne = function(value)
  return yamlWriter.stringify(json.object({ k = value }))
end

T["yaml: quotes and escapes are those of the library"] = function()
  eq(stringifyOne('say "hi": now'), "k: 'say \"hi\": now'\n")
  eq(stringifyOne('it\'s: "x"'), 'k: "it\'s: \\"x\\""\n')
  eq(stringifyOne("bell\a"), 'k: "bell\\a"\n')
  eq(stringifyOne("nul\0 del\127"), 'k: "nul\\0 del\127"\n')
  eq(stringifyOne("- dash"), 'k: "- dash"\n')
  eq(stringifyOne("007"), 'k: "007"\n')
  eq(stringifyOne("0x1F"), 'k: "0x1F"\n')
  eq(stringifyOne(0 / -1), "k: -0\n")
  eq(stringifyOne(math.huge), "k: .inf\n")
end

T["yaml: text on several lines is a block"] = function()
  eq(stringifyOne("a\nb"), "k: |-\n  a\n  b\n")
  eq(stringifyOne("a\nb\n"), "k: |\n  a\n  b\n")
  eq(stringifyOne("a\n\n"), "k: |+\n  a\n\n")
  eq(stringifyOne("  a\nb"), "k: |2-\n    a\n  b\n")
  eq(stringifyOne("a\n  "), 'k: "a\\n  "\n')
end

T["yaml: a list inside a list starts on the same line"] = function()
  eq(
    stringifyOne({ { "x", "y" }, { "z" } }),
    table.concat({
      "k:",
      "  - - x",
      "    - y",
      "  - - z",
      "",
    }, "\n")
  )
end

T["frontmatter: a change of nothing still writes yaml again"] = function()
  local content = helpers.readFile(helpers.FIXTURE_WORKSPACE .. QUESTION)
  local updated = assert(frontmatter.applyFrontMatter(content, function() end))
  eq(updated:find("# kept by hand", 1, true), nil)
  eq(updated:find("cssclasses:\n  - dg-que\n  - wide\n", 1, true) ~= nil, true)
  eq(updated:find("  - QUE - airspeed?\n", 1, true) ~= nil, true)
end

T["frontmatter: what was written once stays the same"] = function()
  local files = listMarkdownFiles(helpers.FIXTURE_WORKSPACE, {})
  eq(#files >= #NODE_FILES, true)
  for _, path in ipairs(files) do
    local content = helpers.readFile(path)
    local once = assert(frontmatter.applyFrontMatter(content, function() end))
    eq(assert(frontmatter.applyFrontMatter(once, function() end)), once)
  end
end

T["frontmatter: text between rules is kept"] = function()
  local updated = assert(
    frontmatter.applyFrontMatter("---\njust text\n---\nBody", function(fm)
      fm.nodeTypeId = "node_x"
    end)
  )
  eq(updated, "---\nnodeTypeId: node_x\n---\n---\njust text\n---\nBody")
end

T["frontmatter: a first line with trailing spaces opens no block"] = function()
  local content = "---  \na: 1\n---\nBody"
  local updated = assert(frontmatter.applyFrontMatter(content, function(fm)
    fm.b = 2
  end))
  eq(updated, "---\nb: 2\n---\n" .. content)
end

T["processFrontMatter: only markdown files are changed"] = function()
  local result = frontmatter.processFrontMatter("Notes/image.png", function()
    error("called")
  end)
  eq(result.outcome, "unchanged")
end

T["frontmatter: adding a key leaves every other line alone"] = function()
  local content = helpers.readFile(helpers.FIXTURE_WORKSPACE .. EVIDENCE)
  local updated = assert(frontmatter.applyFrontMatter(content, function(fm)
    fm.nodeInstanceId = "019d7372-cb00-7000-8000-000000000042"
  end))
  eq(
    updated,
    "---\n"
      .. "nodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri\n"
      .. "nodeInstanceId: 019d7372-cb00-7000-8000-000000000042\n"
      .. "---\n"
  )
end

T["frontmatter: a change writes the whole block again"] = function()
  local content = helpers.readFile(helpers.FIXTURE_WORKSPACE .. QUESTION)
  local updated = assert(frontmatter.applyFrontMatter(content, function(fm)
    fm.status = "done"
    fm.tags = { "avian_biomechanics", "dg/question", "answered" }
    fm.lead = nil
    fm.publishedToGroups = { "group-1" }
  end))
  eq(
    updated,
    table.concat({
      "---",
      "nodeTypeId: node_fX2kQ9wLr7TzN0aVbY3cD",
      "project: PRJ - Swallow cargo capacity",
      'template: "[[Question]]"',
      "status: done",
      "tags:",
      "  - avian_biomechanics",
      "  - dg/question",
      "  - answered",
      "cssclasses:",
      "  - dg-que",
      "  - wide",
      "aliases:",
      "  - QUE - airspeed?",
      "nodeInstanceId: 019d7372-cabd-7711-9949-64e7118e47ba",
      'keywords: ""',
      "rating: 3",
      "publishedToGroups:",
      "  - group-1",
      "---",
      "",
      "# Background",
      "",
      "An African or a European swallow?",
      "",
    }, "\n")
  )
end

T["frontmatter: removing a legacy relation key keeps the rest"] = function()
  local content = helpers.readFile(helpers.FIXTURE_WORKSPACE .. CLAIM)
  local key = "relation_Ce9ZrK4tHg2VyNb7QhU1d"
  local updated = assert(frontmatter.applyFrontMatter(content, function(fm)
    eq(fm[key], { "[[QUE - What is the airspeed of an unladen swallow]]" })
    fm[key] = nil
  end))
  eq(updated:find(key, 1, true), nil)
  eq(
    updated:find("supports: also a user key\n---\nIt could", 1, true) ~= nil,
    true
  )
end

T["frontmatter: a file without a block gets one above its body"] = function()
  local updated = assert(frontmatter.applyFrontMatter("Body.\n", function(fm)
    fm.nodeTypeId = "node_x"
  end))
  eq(updated, "---\nnodeTypeId: node_x\n---\nBody.\n")
  local created = assert(frontmatter.applyFrontMatter("", function(fm)
    fm.nodeTypeId = "node_x"
  end))
  eq(created, "---\nnodeTypeId: node_x\n---\n")
end

T["frontmatter: a block left with no keys goes away"] = function()
  local updated = assert(
    frontmatter.applyFrontMatter("---\nonly: 1\n---\nBody.\n", function(fm)
      fm.only = nil
    end)
  )
  eq(updated, "Body.\n")
end

T["frontmatter: windows line endings stay around the block only"] = function()
  local content = helpers.readFile(helpers.FIXTURE_WORKSPACE .. WINDOWS_NOTE)
  local updated = assert(frontmatter.applyFrontMatter(content, function(fm)
    fm.nodeTypeId = "node_x"
    fm.tags = { "crlf", "more" }
  end))
  eq(
    updated,
    "---\r\ntitle: Windows note\ntags:\n  - crlf\n  - more\n"
      .. "nodeTypeId: node_x\n---\r\nBody line.\r\n"
  )
end

T["frontmatter: yaml it cannot read is refused, not rewritten"] = function()
  local content = "---\na: [unclosed\n---\nbody"
  local updated, err = frontmatter.applyFrontMatter(content, function(fm)
    fm.nodeTypeId = "node_x"
  end)
  eq(updated, nil)
  eq(err.code, "malformedFrontmatter")
end

T["frontmatter: the parser and the rewriter read the same values"] = function()
  for _, path in ipairs(listMarkdownFiles(helpers.FIXTURE_WORKSPACE, {})) do
    local content = helpers.readFile(path)
    local seen
    assert(frontmatter.applyFrontMatter(content, function(fm)
      seen = json.copy(fm)
    end))
    local parsed = frontmatter.parseFrontmatter(content).frontmatter
    eq(vim.deep_equal(seen, parsed), true)
  end
end

T["frontmatter: processFrontMatter writes the file on disk"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspacePath .. EVIDENCE
  local result = frontmatter.processFrontMatter(path, function(fm)
    fm.nodeInstanceId = "019d7372-cb00-7000-8000-000000000042"
  end)
  eq(result.outcome, "written")
  eq(result.target, "disk")
  eq(
    frontmatter.getFrontmatter(path).nodeInstanceId,
    "019d7372-cb00-7000-8000-000000000042"
  )
  eq(frontmatter.processFrontMatter(path, function() end).outcome, "unchanged")
end

T["frontmatter: getFrontmatter is nil without a block"] = function()
  local workspacePath = helpers.makeWorkspace()
  eq(frontmatter.getFrontmatter(workspacePath .. NO_FRONTMATTER), nil)
  local value, err = frontmatter.getFrontmatter(workspacePath .. "/missing.md")
  eq(value, nil)
  eq(err.code, "fileNotFound")
  local imported = frontmatter.getFrontmatter(workspacePath .. IMPORTED)
  eq(imported.authorId, 12)
  eq(imported.lastModified, 1775759000000)
  eq(
    imported.importedAssets["3f2a9c1b"],
    "import/Other Vault/attachments/figure.png"
  )
  eq(imported.publishedToGroups, { "7d1e2f3a-4b5c-4d6e-8f70-112233445566" })
end

T["frontmatter: an unsaved buffer is changed, not the disk"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspacePath .. EVIDENCE
  local onDisk = helpers.readFile(path)
  local bufnr = helpers.editFile(path)
  vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "Unsaved line." })

  local result = frontmatter.processFrontMatter(path, function(fm)
    fm.nodeInstanceId = "id-in-buffer"
  end)
  eq(result.outcome, "written")
  eq(result.target, "buffer")
  eq(helpers.readFile(path), onDisk)
  eq(vim.bo[bufnr].modified, true)
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
    "---",
    "nodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri",
    "nodeInstanceId: id-in-buffer",
    "---",
    "Unsaved line.",
  })
  eq(frontmatter.getFrontmatter(path).nodeInstanceId, "id-in-buffer")
end

T["frontmatter: a saved buffer is changed and written"] = function()
  local workspacePath = helpers.makeWorkspace()
  local path = workspacePath .. EVIDENCE
  local bufnr = helpers.editFile(path)

  local result = frontmatter.processFrontMatter(path, function(fm)
    fm.nodeInstanceId = "id-on-disk"
  end)
  eq(result.outcome, "written")
  eq(result.target, "disk")
  eq(vim.bo[bufnr].modified, false)
  eq(
    helpers.readFile(path),
    "---\nnodeTypeId: node_Zc5Lw_0yBnG7dTfAqE2Ri\n"
      .. "nodeInstanceId: id-on-disk\n---\n"
  )
end

T["processFrontMatter: an open CRLF note is changed"] = function()
  local path = helpers.makeWorkspace() .. "/Notes/Windows note.md"
  helpers.writeFile(path, "---\r\na: 1\r\n---\r\nBody\r\n")
  helpers.editFile(path)
  local result = frontmatter.processFrontMatter(path, function(fm)
    fm.b = 2
  end)
  eq(result.outcome, "written")
  eq(helpers.readFile(path), "---\r\na: 1\r\nb: 2\r\n---\r\nBody\r\n")
end

T["applyFrontMatter: a block after a byte order mark is kept"] = function()
  local content = "\239\187\191---\na: 1\n---\nBody\n"
  eq(
    frontmatter.applyFrontMatter(content, function(fm)
      fm.b = 2
    end),
    "\239\187\191---\na: 1\nb: 2\n---\nBody\n"
  )
end

T["applyFrontMatter: strings of blanks and newlines survive"] = function()
  local text = ("long text "):rep(5)
  for _, value in ipairs({ " \n", text .. "\n \nmore\n  " }) do
    local content = frontmatter.applyFrontMatter("", function(fm)
      fm.value = value
    end)
    eq(frontmatter.parseFrontmatter(content).frontmatter.value, value)
  end
end

return T
