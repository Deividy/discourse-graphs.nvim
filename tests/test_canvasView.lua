local helpers = dofile("tests/helpers.lua")
local addToCanvas = require("discourse-graphs.canvas.actions.addToCanvas")
local assetStore = require("discourse-graphs.canvas.document.assetStore")
local canvasHtml = require("discourse-graphs.canvas.view.canvasHtml")
local canvasItemActions =
  require("discourse-graphs.canvas.actions.canvasItemActions")
local canvasOperations =
  require("discourse-graphs.canvas.document.canvasOperations")
local canvasRecords = require("discourse-graphs.canvas.document.canvasRecords")
local constants = require("discourse-graphs.constants")
local json = require("discourse-graphs.lib.json")
local openCanvases = require("discourse-graphs.canvas.view.openCanvases")
local RelationPanel = require("discourse-graphs.canvas.overlays.RelationPanel")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local tldraw = require("discourse-graphs.canvas.document.tldraw")
local TldrawView = require("discourse-graphs.canvas.view.TldrawView")
local workspace = require("discourse-graphs.host.workspace")

local eq = MiniTest.expect.equality

local SCENE_CANVAS_PATH = "Discourse Canvas/Scene canvas.md"
local SCENE_FIXTURE = helpers.ROOT .. "/tests/fixtures/canvas/Scene canvas.md"
local UPSTREAM_CANVAS_PATH = "Discourse Canvas/Upstream canvas.md"
local EMPTY_CANVAS_PATH = "Discourse Canvas/Canvas-2026-12-24-1030.md"
local UPSTREAM_FIXTURE = helpers.ROOT
  .. "/tests/fixtures/canvas/Upstream canvas.md"
local CLAIM_PATH = "DiscourseGraph/CLM - Swallows can carry coconuts.md"
local QUESTION_PATH =
  "DiscourseGraph/QUE - What is the airspeed of an unladen swallow.md"
local EVIDENCE_PATH =
  "DiscourseGraph/EVD - A five ounce bird cannot carry a one pound coconut.md"
local UPSTREAM_CLAIM_ID = "shape:Claim0000000000000001"
local UPSTREAM_QUESTION_ID = "shape:Question0000000000002"
local UPSTREAM_RELATION_ID = "shape:Relation0000000000003"
local SUPPORTS_ID = "relation_Av7QpX2mKe9TzLw4NcR0b"
local SYNC_TIMEOUT_MS = 5000
local VOID_TAGS = { meta = true }
local RAW_TEXT_TAGS = { script = true, style = true }
local HOSTILE_TITLE = [[</div></script><script>alert("x")</script> & 'co']]

local KEY_HINT_LINES = {
  "",
  "<CR> open · a add node · i new node · r add relation · o relations · d remove",
  "c convert to node or relation · m rename node · l edit link · p add link",
  "s outline/board · + - = zoom · v visual view · e edit Markdown · R refresh",
}

local OUTLINE_LINES = {
  "Upstream canvas",
  "2 nodes · 1 relation · 3 other shapes",
  "",
  "Page 1",
  "  Question (1)",
  "    QUE - What is the airspeed of an unladen swallow",
  "  Claim (1)",
  "    CLM - Swallows can carry coconuts",
  "  Relations (1)",
  "    CLM - Swallows can carry coconuts — informs → QUE - What is the airspeed of an unladen swallow",
  "  Other shapes (3)",
  "    note: African or European?",
  "    text: Is it a question of weight ratios?",
  "    draw × 1",
}

local BOARD_LINES = {
  "Upstream canvas",
  "2 nodes · 1 relation · 3 other shapes",
  "",
  "Page 1",
  "    Is it a question of weight",
  "    ratios?",
  "",
  "",
  "",
  "",
  "                                                                            ┌┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┐",
  "                                                                            ┆                  ┆",
  "╭──────────────────╮                                                        ┆                  ┆",
  "│CLM - Swallows can│                                                        ┆                  ┆",
  "│carry coconuts    │─informs──┐                                             ┆African or        ┆",
  "│                  │          │                                             ┆European?         ┆",
  "╰──────────────────╯          │                                             ┆                  ┆",
  "                              │                                             ┆                  ┆",
  "                              │                                             ┆                  ┆",
  "                              │                                             └┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┘",
  "                              │",
  "                              │",
  "                              │",
  "                              │",
  "                              │           ╭──────────────────────╮",
  "                              │           │QUE - What is the     │",
  "                              └──────────▶│airspeed of an unladen│",
  "                                          │swallow               │",
  "                                          │                      │",
  "                                          ╰──────────────────────╯",
  "",
  "  Relations (1)",
  "    CLM - Swallows can carry coconuts — informs → QUE - What is the airspeed of an unladen swallow",
  "  Other shapes (3)",
  "    note: African or European?",
  "    text: Is it a question of weight ratios?",
  "    draw × 1",
}

local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local makeWorkspace = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.writeFile(
    workspacePath .. "/" .. UPSTREAM_CANVAS_PATH,
    helpers.readFile(UPSTREAM_FIXTURE)
  )
  helpers.writeFile(
    workspacePath .. "/" .. SCENE_CANVAS_PATH,
    helpers.readFile(SCENE_FIXTURE)
  )
  return helpers.getPlugin(workspacePath)
end

local getFile = function(plugin, path)
  return assert(workspace.getFileByPath(plugin, path))
end

local withKeyHints = function(lines)
  return vim.list_extend(vim.list_slice(lines), KEY_HINT_LINES)
end

local readLines = function()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

local openPreview = function(plugin, path)
  local file = getFile(plugin, path)
  TldrawView.setViewState({
    plugin = plugin,
    file = file,
    type = constants.VIEW_TYPE_TLDRAW_DG_PREVIEW,
  })
  return file
end

local findLine = function(text)
  for number, line in ipairs(readLines()) do
    if line:find(text, 1, true) then
      return number
    end
  end
  error("No line holds " .. text)
end

local readModel = function(file)
  local content = helpers.readFile(file.absolutePath)
  local state = assert(tldraw.parseCanvasFileState(content))
  return canvasRecords.makeModel(state.data)
end

local readRelations = function(plugin)
  local path = workspace.getRelationsFilePath(plugin.workspacePath)
  return assert(json.decode(helpers.readFile(path))).relations
end

local getNodeInstanceId = function(plugin, path)
  return relationsStore.getNodeInstanceIdForFile(plugin, getFile(plugin, path))
end

local findUnbalancedTag = function(html)
  local open = {}
  local position = 1
  while true do
    local first, last, closing, name, attributes =
      html:find("<(/?)([%a][%w]*)([^<>]*)>", position)
    if not first then
      return open[#open]
    end
    position = last + 1
    local isSelfClosed = vim.endswith(attributes, "/") or VOID_TAGS[name]
    if closing == "/" then
      if table.remove(open) ~= name then
        return name
      end
    elseif RAW_TEXT_TAGS[name] then
      local _, rawLast = html:find("</" .. name .. ">", position, true)
      position = assert(rawLast) + 1
    elseif not isSelfClosed then
      table.insert(open, name)
    end
  end
end

local renderHtml = function(plugin, file)
  local content = helpers.readFile(file.absolutePath)
  return canvasHtml.render({
    title = file.basename,
    description = assert(canvasOperations.describeCanvas({
      plugin = plugin,
      file = file,
      content = content,
    })),
  })
end

T["canvas view: the preview is an outline of the canvas"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)

  eq(readLines(), withKeyHints(OUTLINE_LINES))
  eq(vim.bo.buftype, "nofile")
  eq(vim.bo.modifiable, false)
  eq(vim.bo.filetype, "discourse-graph-canvas")
  eq(
    vim.api.nvim_buf_get_name(0),
    "discourse-graph-canvas://" .. file.absolutePath
  )
  eq(helpers.readFile(file.absolutePath), helpers.readFile(UPSTREAM_FIXTURE))
end

T["canvas view: an empty canvas says so"] = function()
  local plugin = makeWorkspace()
  openPreview(plugin, EMPTY_CANVAS_PATH)
  eq(
    readLines(),
    withKeyHints({
      "Canvas-2026-12-24-1030",
      "0 nodes · 0 relations · 0 other shapes",
      "",
      "Page 1",
      "  No shapes on this page",
    })
  )
end

T["canvas view: the board draws boxes and arrows in place"] = function()
  local plugin = makeWorkspace()
  openPreview(plugin, UPSTREAM_CANVAS_PATH)
  helpers.press("s")
  eq(readLines(), withKeyHints(BOARD_LINES))
  helpers.press("s")
  eq(readLines(), withKeyHints(OUTLINE_LINES))
end

T["canvas view: zooming out shrinks the board, fit follows"] = function()
  local plugin = makeWorkspace()
  openPreview(plugin, UPSTREAM_CANVAS_PATH)
  helpers.press("s")
  local toWidest = function()
    local widest = 0
    for _, line in ipairs(readLines()) do
      local width = line:find("┆", 1, true) and vim.fn.strdisplaywidth(line)
      widest = math.max(widest, width or 0)
    end
    return widest
  end
  local defaultWidth = toWidest()
  helpers.press("-")
  local zoomedOutWidth = toWidest()
  helpers.press("+")
  eq(zoomedOutWidth < defaultWidth, true)
  eq(toWidest() > zoomedOutWidth, true)
  helpers.press("=")
  eq(toWidest() <= vim.api.nvim_win_get_width(0), true)
end

T["canvas view: node boxes carry the node type color"] = function()
  local plugin = makeWorkspace()
  openPreview(plugin, UPSTREAM_CANVAS_PATH)
  helpers.press("s")
  local namespace = vim.api.nvim_get_namespaces()["discourse-graphs-canvas"]
  local claimLine = findLine(
    "╭──────────────────╮"
  ) - 1
  local marks = vim.api.nvim_buf_get_extmarks(
    0,
    namespace,
    { claimLine, 0 },
    { claimLine, -1 },
    { details = true }
  )
  eq(marks[1][4].hl_group, "DgCanvasColor7DA13E")
  eq(
    vim.api.nvim_get_hl(0, { name = "DgCanvasColor7DA13E" }).fg,
    tonumber("7DA13E", 16)
  )
end

T["canvas view: Enter on a node opens its file"] = function()
  local plugin = makeWorkspace()
  openPreview(plugin, UPSTREAM_CANVAS_PATH)
  vim.api.nvim_win_set_cursor(0, { findLine("    CLM - Swallows"), 0 })
  helpers.press("<CR>")
  eq(vim.api.nvim_buf_get_name(0), getFile(plugin, CLAIM_PATH).absolutePath)
end

T["canvas view: Enter on a box of the board opens its file"] = function()
  local plugin = makeWorkspace()
  openPreview(plugin, UPSTREAM_CANVAS_PATH)
  helpers.press("s")
  vim.api.nvim_win_set_cursor(0, { findLine("│QUE - What is the"), 0 })
  helpers.press("fQ")
  helpers.press("<CR>")
  eq(vim.api.nvim_buf_get_name(0), getFile(plugin, QUESTION_PATH).absolutePath)
end

T["canvas view: the preview follows a change made on disk"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)
  local content = helpers.readFile(file.absolutePath)
  local fromOutside = content:gsub("African or European%?", "Laden or not?")
  helpers.writeFile(file.absolutePath, fromOutside)

  local hasChanged = vim.wait(SYNC_TIMEOUT_MS, function()
    return vim.tbl_contains(readLines(), "    note: Laden or not?")
  end)
  eq(hasChanged, true)
  eq(
    openCanvases.getView(vim.api.nvim_get_current_buf()).lastKnown,
    fromOutside
  )
end

T["canvas view: an edit on a stale preview keeps the disk change"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)
  local view = openCanvases.getView(vim.api.nvim_get_current_buf())
  local content = helpers.readFile(file.absolutePath)
  local fromOutside = content:gsub("African or European%?", "Laden or not?")
  helpers.writeFile(file.absolutePath, fromOutside)
  eq(view.lastKnown, content)

  local result
  local notices = helpers.captureNotices(function()
    result = addToCanvas.addNodeToCanvas({
      plugin = plugin,
      canvasFile = file,
      nodeFile = getFile(plugin, EVIDENCE_PATH),
    })
  end)
  local written = helpers.readFile(file.absolutePath)

  eq(result.outcome, "written")
  eq(notices, {})
  eq(written:find("Laden or not?", 1, true) ~= nil, true)
  eq(written:find(result.shapeId, 1, true) ~= nil, true)
  eq(view.lastKnown, written)
  eq(vim.tbl_contains(readLines(), "  Evidence (1)"), true)
end

T["canvas view: a half written file is shown as invalid and kept"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local broken =
    helpers.readFile(file.absolutePath):gsub('"raw": {', '"raw": ', 1)
  helpers.writeFile(file.absolutePath, broken)
  openPreview(plugin, UPSTREAM_CANVAS_PATH)

  eq(readLines()[1], "Upstream canvas")
  eq(
    readLines()[2],
    "Canvas file contains invalid data; your latest changes were not saved."
  )
  eq(helpers.readFile(file.absolutePath), broken)
end

T["canvas view: switching to edit shows the Markdown again"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, UPSTREAM_CANVAS_PATH)
  helpers.editFile(file.absolutePath)
  vim.cmd("DiscourseGraphs switch-to-tldraw-preview")
  eq(readLines()[1], "Upstream canvas")
  local previewBufnr = vim.api.nvim_get_current_buf()

  helpers.press("e")
  eq(vim.api.nvim_buf_get_name(0), file.absolutePath)
  eq(readLines()[2], "tldr-dg: true")
  eq(vim.api.nvim_buf_is_valid(previewBufnr), false)
  eq(openCanvases.getView(previewBufnr), nil)
end

T["canvas view: a note that is not a canvas stays as it is"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, "Notes/Plain note.md")
  helpers.editFile(file.absolutePath)
  local before = helpers.readFile(file.absolutePath)
  local notices = helpers.captureNotices(function()
    vim.cmd("DiscourseGraphs switch-to-tldraw-preview")
  end)
  eq(notices, { "This file is not a Discourse Graph canvas" })
  eq(vim.api.nvim_buf_get_name(0), file.absolutePath)
  eq(helpers.readFile(file.absolutePath), before)
end

T["canvas view: only a canvas view switches to Markdown edit"] = function()
  local plugin = makeWorkspace()
  local note = getFile(plugin, "Notes/Plain note.md")
  helpers.editFile(note.absolutePath)
  TldrawView.setViewState({
    plugin = plugin,
    file = getFile(plugin, SCENE_CANVAS_PATH),
    type = constants.VIEW_TYPE_MARKDOWN,
  })
  eq(vim.api.nvim_buf_get_name(0), note.absolutePath)
end

local isInCanvasView = function()
  return vim.bo.filetype == "discourse-graph-canvas"
end

local settle = function()
  vim.wait(50)
end

T["canvas view: opening a canvas file shows the canvas"] = function()
  local plugin = makeWorkspace()
  local canvasFile = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local noteFile = getFile(plugin, "Notes/Plain note.md")
  local open = function(file)
    vim.cmd.edit(vim.fn.fnameescape(file.absolutePath))
    settle()
  end
  TldrawView.attach(plugin, vim.fn.bufadd(canvasFile.absolutePath))
  TldrawView.attach(plugin, vim.fn.bufadd(noteFile.absolutePath))

  open(noteFile)
  eq(isInCanvasView(), false)
  open(canvasFile)
  eq(isInCanvasView(), true)
  helpers.press("e")
  settle()
  eq(vim.api.nvim_buf_get_name(0), canvasFile.absolutePath)
  open(noteFile)
  open(canvasFile)
  eq(isInCanvasView(), true)
end

T["canvas view: a canvas buffer offers View as canvas"] = function()
  local plugin = makeWorkspace()
  local canvasBufnr =
    helpers.editFile(getFile(plugin, UPSTREAM_CANVAS_PATH).absolutePath)
  TldrawView.attach(plugin, canvasBufnr)
  eq(vim.api.nvim_buf_get_commands(canvasBufnr, {}).ViewAsCanvas ~= nil, true)
  vim.cmd("ViewAsCanvas")
  eq(readLines()[1], "Upstream canvas")

  local noteBufnr =
    helpers.editFile(getFile(plugin, "Notes/Plain note.md").absolutePath)
  TldrawView.attach(plugin, noteBufnr)
  eq(vim.api.nvim_buf_get_commands(noteBufnr, {}).ViewAsCanvas, nil)
end

T["canvas view: the add node command lists the missing nodes"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, UPSTREAM_CANVAS_PATH)
  helpers.editFile(file.absolutePath)
  local shown = helpers.answerSelectWith({
    "EVD - A five ounce bird cannot carry a one pound coconut",
  })
  helpers.captureNotices(function()
    vim.cmd("DiscourseGraphs add-discourse-node-to-canvas")
  end)

  eq(shown[1].prompt, "Add discourse node to canvas")
  table.sort(shown[1].labels)
  eq(shown[1].labels, {
    "@python1975Grail",
    "CLM - Imported claim",
    "EVD - A five ounce bird cannot carry a one pound coconut",
  })
  local titles = {}
  for _, shape in ipairs(readModel(file).childrenByParentId["page:page"]) do
    table.insert(titles, shape.props.title)
  end
  eq(
    vim.tbl_contains(
      titles,
      "EVD - A five ounce bird cannot carry a one pound coconut"
    ),
    true
  )
end

T["canvas view: a link under the cursor goes to a chosen canvas"] = function()
  local plugin = makeWorkspace()
  local noteBufnr =
    helpers.editFile(getFile(plugin, "Notes/Plain note.md").absolutePath)
  local lines = vim.api.nvim_buf_get_lines(noteBufnr, 0, -1, false)
  local linkLine, linkColumn
  for number, line in ipairs(lines) do
    local first = line:find("[[CLM - Swallows", 1, true)
    if first then
      linkLine, linkColumn = number, first + 3
    end
  end
  vim.api.nvim_win_set_cursor(0, { linkLine, linkColumn })

  local shown = helpers.answerSelectWith({ "Canvas-2026-12-24-1030" })
  local notices = helpers.captureNotices(function()
    vim.cmd("DiscourseGraphs add-discourse-node-to-canvas")
  end)
  local emptyCanvas = getFile(plugin, EMPTY_CANVAS_PATH)
  local shapes = readModel(emptyCanvas).childrenByParentId["page:page"]

  eq(shown[1].prompt, "Add CLM - Swallows can carry coconuts to canvas")
  table.sort(shown[1].labels)
  eq(shown[1].labels, {
    "Canvas-2026-12-24-1030",
    "Scene canvas",
    "Upstream canvas",
  })
  eq(notices, {})
  eq(#shapes, 1)
  eq(shapes[1].props.title, "CLM - Swallows can carry coconuts")
end

T["canvas view: a relation is stored in relations.json and drawn"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)
  local evidence
  helpers.captureNotices(function()
    evidence = addToCanvas.addNodeToCanvas({
      plugin = plugin,
      canvasFile = file,
      nodeFile = getFile(plugin, EVIDENCE_PATH),
    })
  end)

  vim.api.nvim_win_set_cursor(0, { findLine("    EVD - A five ounce"), 0 })
  local shown = helpers.answerSelectWith({ 1, 1 })
  local notices = helpers.captureNotices(function()
    helpers.press("r")
  end)
  local model = readModel(file)
  local arrows = vim.tbl_filter(function(shape)
    return shape.type == "discourse-relation"
      and shape.id ~= UPSTREAM_RELATION_ID
  end, model.childrenByParentId["page:page"])

  eq(
    shown[1].prompt,
    "Relation from EVD - A five ounce bird cannot carry a one pound coconut to"
  )
  eq(shown[1].labels, {
    "CLM - Swallows can carry coconuts",
    "QUE - What is the airspeed of an unladen swallow",
  })
  eq(shown[2], {
    prompt = "Relation type",
    labels = { "supports", "opposes", "Add existing…", "Create new" },
  })
  local relationIds = json.keys(readRelations(plugin))
  local persisted = readRelations(plugin)[relationIds[#relationIds]]
  eq(persisted.type, SUPPORTS_ID)
  eq(persisted.source, getNodeInstanceId(plugin, EVIDENCE_PATH))
  eq(persisted.destination, getNodeInstanceId(plugin, CLAIM_PATH))
  eq(notices, {
    "Relation Created: Added supports relation between EVD - A five ounce bird cannot carry a one pound coconut and CLM - Swallows can carry coconuts",
  })
  eq(#arrows, 1)
  eq(arrows[1].meta.relationInstanceId, persisted.id)
  eq(model.bindingsByFromId[arrows[1].id][1].toId, evidence.shapeId)
  eq(model.bindingsByFromId[arrows[1].id][2].toId, UPSTREAM_CLAIM_ID)
  eq(
    vim.tbl_contains(
      readLines(),
      "    EVD - A five ounce bird cannot carry a one pound coconut — supports → CLM - Swallows can carry coconuts"
    ),
    true
  )
end

T["canvas view: removing a node removes its arrows"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)
  local notices = helpers.captureNotices(function()
    canvasItemActions.removeShapeFromCanvas({
      plugin = plugin,
      canvasFile = file,
      shapeId = UPSTREAM_QUESTION_ID,
    })
  end)
  eq(notices, {})
  eq(readLines()[2], "1 node · 0 relations · 3 other shapes")
  eq(readModel(file).recordsById[UPSTREAM_RELATION_ID], nil)
end

T["canvas view: the visual view is one well formed local page"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local path =
    assert(openCanvases.writeVisualView({ plugin = plugin, file = file }))
  local html = helpers.readFile(path)

  eq(vim.startswith(html, '<!DOCTYPE html>\n<html lang="en">'), true)
  eq(findUnbalancedTag(html), nil)
  eq(path:match("%.html$") ~= nil, true)
  eq(vim.startswith(path, plugin.workspacePath), false)
  eq(html, renderHtml(plugin, file))
  eq(html:find("https?://[^w]") == nil, true)
  eq(html:find("default-src 'none'", 1, true) ~= nil, true)
  eq(select(2, html:gsub("<script", "")), 1)
  eq(select(2, html:gsub('<g class="node"', "")), 2)
  eq(select(2, html:gsub('<g class="arrow"', "")), 1)
  for _, title in ipairs({
    "CLM - Swallows can carry coconuts",
    "QUE - What is the airspeed of an unladen swallow",
    "African or European?",
    "Is it a question of weight ratios?",
    ">informs<",
  }) do
    eq(html:find(title, 1, true) ~= nil, true)
  end
  eq(html:find('fill="#7da13e"', 1, true) ~= nil, true)
  eq(openCanvases.writeVisualView({ plugin = plugin, file = file }), path)
end

T["canvas view: workspace titles are escaped in the visual view"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local content = helpers.readFile(file.absolutePath)
  local hostile = content
    :gsub(
      '"title": "QUE %- What is the airspeed of an unladen swallow"',
      function()
        return '"title": ' .. vim.json.encode(HOSTILE_TITLE)
      end
    )
    :gsub("22222222%-2222%-4222%-8222%-222222222222\n", "missing\n")
    :gsub("African or European%?", "<img src=x onerror=alert(1)>")
    :gsub('"text": "informs"', '"text": "<b>informs</b>"')
  helpers.writeFile(file.absolutePath, hostile)
  local html = renderHtml(plugin, file)

  eq(findUnbalancedTag(html), nil)
  eq(select(2, html:gsub("<script", "")), 1)
  eq(html:find("<img", 1, true), nil)
  eq(html:find("<b>", 1, true), nil)
  eq(html:find("<script>alert", 1, true), nil)
  eq(html:find("&lt;img src=x onerror=alert(1)&gt;", 1, true) ~= nil, true)
  eq(html:find("&lt;b&gt;informs&lt;/b&gt;", 1, true) ~= nil, true)
  eq(
    html:find(
      "&lt;/div&gt;&lt;/script&gt;&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; &#39;co&#39;",
      1,
      true
    ) ~= nil,
    true
  )
end

local pressOn = function(text, keys)
  vim.api.nvim_win_set_cursor(0, { findLine(text), 0 })
  return helpers.captureNotices(function()
    helpers.press(keys)
  end)
end

local pressOnShape = function(shapeId, keys)
  local rendering =
    openCanvases.getView(vim.api.nvim_get_current_buf()).rendering
  for line, item in pairs(rendering.itemsByLine) do
    if item.id == shapeId then
      vim.api.nvim_win_set_cursor(0, { line, 0 })
      return helpers.captureNotices(function()
        helpers.press(keys)
      end)
    end
  end
  error("No line holds " .. shapeId)
end

local answerNodeForm = function(submitted)
  local opened = {}
  helpers.standIn("nodes.ModifyNodeModal", {
    open = function(params)
      table.insert(opened, params)
      params.onSubmit(vim.tbl_extend("keep", submitted, {
        nodeType = params.initialNodeType,
        title = params.initialTitle,
        initialFile = params.initialFile,
      }))
    end,
  })
  return opened
end

local listShapes = function(file, shapeType)
  return vim.tbl_filter(function(record)
    return record.typeName == "shape" and record.type == shapeType
  end, vim.tbl_values(readModel(file).recordsById))
end

local addUrl = function(plugin, file, url)
  local result
  local notices = helpers.captureNotices(function()
    result = addToCanvas.addUrlToCanvas({
      plugin = plugin,
      canvasFile = file,
      url = url,
    })
  end)
  return notices, result
end

T["canvas view: only a discourse node of this folder is dropped"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)
  local before = helpers.readFile(file.absolutePath)

  local messageByUrl = {}
  messageByUrl["file:///etc/hosts"] = "This link cannot be added to the canvas."
  messageByUrl["nonsense"] = "This link cannot be added to the canvas."
  for url, message in pairs(messageByUrl) do
    eq(addUrl(plugin, file, url), { message })
  end
  eq(helpers.readFile(file.absolutePath), before)
  helpers.captureNotices(function()
    eq(
      addToCanvas.addNodeToCanvas({
        plugin = plugin,
        canvasFile = file,
        nodeFile = getFile(plugin, "Notes/Plain note.md"),
      }),
      nil
    )
  end)
  eq(helpers.readFile(file.absolutePath), before)
end

T["canvas view: a Markdown link under the cursor is that node"] = function()
  local plugin = makeWorkspace()
  local note = vim.fs.joinpath(plugin.workspacePath, "Plain.md")
  local path = CLAIM_PATH:gsub(" ", "%%20")
  helpers.writeFile(note, string.format("[claim](%s)\n", path))
  helpers.editFile(note)
  local shown = helpers.answerSelectWith({ 1 })
  helpers.captureNotices(function()
    vim.cmd("DiscourseGraphs add-discourse-node-to-canvas")
  end)
  eq(shown[1].prompt, "Add CLM - Swallows can carry coconuts to canvas")
end

T["canvas view: a web link becomes tldraw's bookmark"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)
  local url = "https://example.com/path?q=1"
  local _, result = addUrl(plugin, file, url)
  local model = readModel(file)
  local shape = model.recordsById[result.shapeId]
  local asset = model.recordsById["asset:-1127251732"]
  eq(
    json.encode(shape.props),
    string.format(
      '{"url":"%s","w":300,"h":46,"assetId":"asset:-1127251732"}',
      url
    )
  )
  eq(
    json.encode(asset.props),
    string.format(
      '{"src":"%s","description":"","image":"","favicon":"","title":""}',
      url
    )
  )
end

T["canvas view: a node created on the canvas has a file"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, SCENE_CANVAS_PATH)
  local opened =
    answerNodeForm({ nodeType = plugin.settings.nodeTypes[2], title = "New" })
  helpers.captureNotices(function()
    helpers.press("i")
  end)
  eq(opened[1].currentFile.path, file.path)

  local created = vim.iter(listShapes(file, "discourse-node")):find(function(s)
    return s.props.title == "CLM - New"
  end)
  eq(created.props.nodeTypeId, plugin.settings.nodeTypes[2].id)
  eq(created.props.fontFamily, "draw")
  eq(vim.api.nvim_get_current_line():match("CLM %- New") ~= nil, true)
end

T["canvas view: a note shape is converted to a node in its place"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, SCENE_CANVAS_PATH)
  local note = readModel(file).recordsById["shape:note"]
  local opened = answerNodeForm({
    nodeType = plugin.settings.nodeTypes[2],
    selectedExistingNode = getFile(plugin, CLAIM_PATH),
  })
  local notices = pressOnShape("shape:note", "c")
  eq(opened[1].initialTitle, "A note\nin two lines")
  eq(notices, { "Shape Converted: Converted shape to Claim" })

  local model = readModel(file)
  eq(model.recordsById["shape:note"], nil)
  local converted = vim
    .iter(listShapes(file, "discourse-node"))
    :find(function(shape)
      return shape.x == note.x and shape.y == note.y
    end)
  eq(converted.props.title, "CLM - Swallows can carry coconuts")
  eq(converted.parentId, note.parentId)
end

T["canvas view: an arrow is converted to a stored relation"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, SCENE_CANVAS_PATH)
  local arrow = readModel(file).recordsById["shape:arrow1"]
  local shown = helpers.answerSelectWith({ "supports" })
  local notices = pressOnShape("shape:arrow1", "c")
  eq(shown[1].labels, { "supports", "opposes" })
  eq(notices, {
    "Relation Created: Added is supported by relation between EVD - A five ounce bird cannot carry a one pound coconut and CLM - Swallows can carry coconuts",
  })

  local model = readModel(file)
  local relation = listShapes(file, "discourse-relation")[1]
  local persisted = readRelations(plugin)[relation.meta.relationInstanceId]
  eq(model.recordsById["shape:arrow1"], nil)
  eq({ relation.x, relation.y }, { arrow.x, arrow.y })
  eq(relation.props.text, "is supported by")
  eq(relation.props.labelColor, relation.props.color)
  eq(persisted.source, getNodeInstanceId(plugin, EVIDENCE_PATH))
  eq(persisted.destination, getNodeInstanceId(plugin, CLAIM_PATH))
  eq(canvasRecords.findBinding(model, relation, "start").toId, "shape:claim")
end

T["canvas view: an unbound arrow says what it needs"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, SCENE_CANVAS_PATH)
  eq(pressOnShape("shape:arrow4", "c"), {
    "Relation: Arrow must connect two discourse nodes",
  })
  eq(listShapes(file, "discourse-relation"), {})
end

T["canvas view: the relations panel adds and removes a relation"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, SCENE_CANVAS_PATH)
  local relationsBefore = #json.keys(readRelations(plugin))
  helpers.answerSelectWith({ "supports" })
  pressOnShape("shape:arrow1", "c")
  eq(#json.keys(readRelations(plugin)), relationsBefore + 1)

  local entry = " supports: CLM - Swallows can carry coconuts (%s)"
  local remove = "→" .. entry:format("Remove this relation from canvas")
  local add = "→" .. entry:format("Add this relation to canvas")
  local shown = helpers.answerSelectWith({ remove, add })
  pressOnShape("shape:evidence", "o")
  eq(vim.list_contains(shown[1].labels, remove), true)
  eq(listShapes(file, "discourse-relation"), {})
  eq(#json.keys(readRelations(plugin)), relationsBefore + 1)

  pressOnShape("shape:evidence", "o")
  local relation = listShapes(file, "discourse-relation")[1]
  local model = readModel(file)
  local evidence = model.recordsById["shape:evidence"]
  eq(relation.props.text, "supports")
  eq(
    { relation.x, relation.y },
    { evidence.x + evidence.props.w, evidence.y + evidence.props.h / 2 }
  )
  eq(canvasRecords.findBinding(model, relation, "end").toId, "shape:claim")
end

T["canvas view: a new relation type is stored for the pair"] = function()
  local plugin = makeWorkspace()
  local settings = plugin.settings
  local dropdown =
    require("discourse-graphs.canvas.overlays.RelationTypeDropdown")
  local sourceId = settings.nodeTypes[2].id
  local typesBefore = #settings.relationTypes
  helpers.answerSelectWith({ "Create new", 1, 1, "refutes" })
  helpers.answerInputWith({ "", "x", " refutes ", "is refuted by" })
  local selected
  local notices = helpers.captureNotices(function()
    dropdown.open({
      plugin = plugin,
      sourceNodeTypeId = sourceId,
      targetNodeTypeId = sourceId,
      onSelect = function(relationTypeId)
        selected = relationTypeId
      end,
    })
  end)

  local added = settings.relationTypes[#settings.relationTypes]
  local stored = assert(
    json.decode(
      helpers.readFile(workspace.getDataFilePath(plugin.workspacePath))
    )
  )
  local link = stored.discourseRelations[#stored.discourseRelations]
  eq(notices, {
    "Label is required",
    "Relation type created",
    "Discourse relation added: refutes relation added for Claim and Claim",
  })
  eq(#settings.relationTypes, typesBefore + 1)
  eq({ added.label, added.complement }, { "refutes", "is refuted by" })
  eq(selected, added.id)
  eq(
    { link.sourceId, link.destinationId, link.relationshipTypeId },
    { sourceId, sourceId, added.id }
  )
end

T["canvas view: an existing relation type is added to the pair"] = function()
  local plugin = makeWorkspace()
  local settings = plugin.settings
  local dropdown =
    require("discourse-graphs.canvas.overlays.RelationTypeDropdown")
  local claim = settings.nodeTypes[2]
  local relationType = settings.relationTypes[1]
  local shown = helpers.answerSelectWith({ "Add existing…", 1, 1 })
  local selected
  local notices = helpers.captureNotices(function()
    dropdown.open({
      plugin = plugin,
      sourceNodeTypeId = claim.id,
      targetNodeTypeId = claim.id,
      onSelect = function(relationTypeId)
        selected = relationTypeId
      end,
    })
  end)
  eq(
    shown[2].labels[1],
    string.format("%s / %s", relationType.label, relationType.complement)
  )
  eq(notices, {
    string.format(
      "Discourse relation added: %s relation added for Claim and Claim",
      relationType.label
    ),
  })
  eq(selected, relationType.id)
end

T["canvas view: a renamed node keeps its shape"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, SCENE_CANVAS_PATH)
  local opened = answerNodeForm({ title = " CLM - Renamed " })
  helpers.answerConfirmWith(1)
  pressOn("    CLM - Swallows", "m")
  eq(opened[1].initialNodeType.name, "Claim")
  eq(workspace.getFileByPath(plugin, CLAIM_PATH), nil)
  eq(
    workspace.getFileByPath(plugin, "DiscourseGraph/CLM - Renamed.md") ~= nil,
    true
  )
  eq(readModel(file).recordsById["shape:claim"].props.title, "CLM - Renamed")
end

T["canvas view: a text shape takes a checked link"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)
  local text = listShapes(file, "text")[1]
  local shown = helpers.answerInputWith({ "a b", "https://http://x.test/a" })
  eq(pressOnShape(text.id, "l"), { "Invalid URL" })
  eq(shown[1].default, "")
  eq(pressOnShape(text.id, "l"), {})
  eq(readModel(file).recordsById[text.id].meta.url, "http://x.test/a")
end

T["canvas view: the link of a locked shape says it is locked"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, UPSTREAM_CANVAS_PATH)
  local text = listShapes(file, "text")[1]
  tldraw.updateCanvasFile({
    file = file,
    update = function(data)
      canvasRecords.makeModel(data).recordsById[text.id].isLocked = true
    end,
  })
  helpers.answerInputWith({ "https://x.test/a" })
  eq(pressOnShape(text.id, "l"), { "The shape is locked" })
end

T["canvas view: a relation drawn backwards is stored forwards"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local model = readModel(file)
  local toItem = function(id)
    local shape = model.recordsById[id]
    return { id = id, shape = shape, nodeTypeId = shape.props.nodeTypeId }
  end
  local idsBefore = readRelations(plugin)
  for _, id in ipairs(json.keys(idsBefore)) do
    relationsStore.removeRelationById(plugin, id)
  end
  helpers.captureNotices(function()
    addToCanvas.addRelationToCanvas({
      plugin = plugin,
      canvasFile = file,
      source = toItem("shape:Question0000000000002"),
      target = toItem("shape:Claim0000000000000001"),
      relationTypeId = "relation_Ce9ZrK4tHg2VyNb7QhU1d",
    })
  end)
  local relations = readRelations(plugin)
  local relation = relations[json.keys(relations)[1]]
  eq(relation.source, getNodeInstanceId(plugin, CLAIM_PATH))
end

T["canvas view: a relation that cannot be drawn is not stored"] = function()
  local plugin = makeWorkspace()
  local file = openPreview(plugin, SCENE_CANVAS_PATH)
  local model = readModel(file)
  local before = readRelations(plugin)
  local notices = helpers.captureNotices(function()
    addToCanvas.addRelationToCanvas({
      plugin = plugin,
      canvasFile = file,
      source = {
        id = "shape:evidence",
        shape = model.recordsById["shape:evidence"],
      },
      target = {
        id = "shape:gone",
        shape = model.recordsById["shape:claim"],
      },
      relationTypeId = SUPPORTS_ID,
    })
  end)
  eq(notices, { canvasOperations.NODE_NOT_ON_CANVAS_MESSAGE })
  eq(readRelations(plugin), before)
end

T["canvas view: the panel never stores a relation again"] = function()
  local plugin = makeWorkspace()
  local file = getFile(plugin, UPSTREAM_CANVAS_PATH)
  local model = readModel(file)
  local question = model.recordsById["shape:Question0000000000002"]
  local before = readRelations(plugin)
  local current = assetStore.resolveLinkedFileFromSrc({
    plugin = plugin,
    canvasFile = file,
    src = question.props.src,
  })
  local params =
    { plugin = plugin, canvasFile = file, model = model, nodeShape = question }
  for _, group in ipairs(RelationPanel.computeRelations(plugin, current)) do
    for _, target in ipairs(group.linkedFiles) do
      RelationPanel.handleCreateRelationTo(params, target, group)
    end
  end
  eq(#listShapes(file, "discourse-relation") > 1, true)
  eq(readRelations(plugin), before)
end

return T
