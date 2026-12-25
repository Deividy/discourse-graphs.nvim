local helpers = dofile("tests/helpers.lua")
local discourseGraphs = require("discourse-graphs")
local workspace = require("discourse-graphs.utils.workspace")

local eq = MiniTest.expect.equality

local EXTENSION_MODULE =
  "discourse-graphs.utils.discourseContextOverlayExtension"
local BROKEN_MODULE = "discourse-graphs.utils.fileChangeListener"
local PLAIN_NOTE = "/Notes/Plain note.md"
local QUESTION = "/DiscourseGraph/"
  .. "QUE - What is the airspeed of an unladen swallow.md"

local replacedFunctions = {}

local replaceFunction = function(moduleName, functionName, replacement)
  local module = require(moduleName)
  table.insert(replacedFunctions, {
    module = module,
    functionName = functionName,
    original = module[functionName],
  })
  module[functionName] = replacement
  return replacedFunctions[#replacedFunctions].original
end

local restoreFunctions = function()
  for _, replaced in ipairs(replacedFunctions) do
    replaced.module[replaced.functionName] = replaced.original
  end
  replacedFunctions = {}
  helpers.cleanup()
end

local T = MiniTest.new_set({ hooks = { post_case = restoreFunctions } })

local recordExtension = function()
  local calls = {}
  for _, functionName in ipairs({ "initialize", "attach", "unload" }) do
    local original
    original = replaceFunction(
      EXTENSION_MODULE,
      functionName,
      function(plugin, bufnr)
        table.insert(calls, { functionName, plugin.workspacePath, bufnr })
        return original(plugin, bufnr)
      end
    )
  end
  return calls
end

T["init: a markdown file in a workspace loads the workspace once"] = function()
  local calls = recordExtension()
  local workspacePath = helpers.makeWorkspace()
  vim.cmd("filetype on")
  local first = helpers.editFile(workspacePath .. PLAIN_NOTE)
  local second = helpers.editFile(workspacePath .. "/Notes/No frontmatter.md")
  eq(calls, {
    { "initialize", workspacePath },
    { "attach", workspacePath, first },
    { "attach", workspacePath, second },
  })

  discourseGraphs.onunload(helpers.getPlugin(workspacePath))
  eq(calls[4], { "unload", workspacePath })
end

T["init: an error while a note opens is shown, not thrown"] = function()
  local notice = require("discourse-graphs.utils.notice").notice
  local autocmd = vim.api.nvim_create_autocmd("BufReadPost", {
    callback = function()
      notice("Refused", nil, vim.log.levels.ERROR)
    end,
  })
  local path = helpers.makeTemporaryFolder() .. "/note.md"
  helpers.writeFile(path, "# Note\n")
  local notices = helpers.captureNotices(function()
    helpers.editFile(path)
  end)
  vim.api.nvim_del_autocmd(autocmd)
  eq(notices, { "Refused" })
end

T["init: files outside a workspace are left alone"] = function()
  local calls = recordExtension()
  local folder = helpers.makeTemporaryFolder()
  helpers.writeFile(folder .. "/note.md", "# Note\n")
  vim.cmd("filetype on")
  local notices = helpers.captureNotices(function()
    helpers.editFile(folder .. "/note.md")
  end)
  eq(calls, {})
  eq(notices, {})
end

T["init: a new folder is loaded by a command"] = function()
  local calls = recordExtension()
  local workspacePath = helpers.makeTemporaryFolder()
  helpers.writeFile(workspacePath .. "/note.md", "# Note\n")
  vim.cmd("filetype on")
  local bufnr = helpers.editFile(workspacePath .. "/note.md")
  local dataFilePath = workspace.getDataFilePath(workspacePath)
  eq(calls, {})
  eq(vim.uv.fs_stat(dataFilePath), nil)

  vim.cmd("DG toggle-discourse-context")
  vim.cmd("DG toggle-discourse-context")
  eq(
    calls,
    { { "initialize", workspacePath }, { "attach", workspacePath, bufnr } }
  )
  eq(vim.uv.fs_stat(dataFilePath) ~= nil, true)
end

T["init: a workspace named in the config loads without the folder"] = function()
  local calls = recordExtension()
  local workspacePath = helpers.makeEmptyWorkspace()
  helpers.writeFile(workspacePath .. "/note.md", "# Note\n")
  discourseGraphs.setup({ workspacePath = workspacePath })
  vim.cmd("filetype on")
  helpers.editFile(workspacePath .. "/note.md")
  eq(calls[1], { "initialize", workspacePath })
end

T["init: a start inside a folder loads it before any note opens"] = function()
  local calls = recordExtension()
  local workspacePath = helpers.makeWorkspace()
  local folder = vim.fn.getcwd()
  vim.cmd.cd(workspacePath)
  local ok, err = pcall(discourseGraphs.onVimEnter)
  vim.cmd.cd(folder)
  assert(ok, err)
  eq(calls, { { "initialize", workspacePath } })
end

T["init: leaving Neovim unloads every workspace"] = function()
  local calls = recordExtension()
  local workspacePath = helpers.makeWorkspace()
  discourseGraphs.onload(helpers.getPlugin(workspacePath))
  vim.api.nvim_exec_autocmds("VimLeavePre", { group = "DiscourseGraphs" })
  eq(calls, { { "initialize", workspacePath }, { "unload", workspacePath } })
  eq(discourseGraphs.getLoadedPlugins(), {})
end

T["init: attach can be turned off"] = function()
  local calls = recordExtension()
  discourseGraphs.setup({ attach = false })
  vim.cmd("filetype on")
  helpers.editFile(helpers.makeWorkspace() .. PLAIN_NOTE)
  eq(calls, {})
end

T["init: one broken extension does not stop the others"] = function()
  replaceFunction(BROKEN_MODULE, "initialize", function()
    error("boom")
  end)
  local calls = recordExtension()
  local workspacePath = helpers.makeWorkspace()
  vim.cmd("filetype on")
  local logged = {}
  replaceFunction("discourse-graphs.utils.console", "error", function(...)
    table.insert(logged, { ... })
  end)
  local notices = helpers.captureNotices(function()
    helpers.editFile(workspacePath .. PLAIN_NOTE)
  end)
  eq(notices, {})
  eq(#logged, 1)
  eq(logged[1][1], "Failed to initialize FileChangeListener:")
  eq(logged[1][2]:find("boom", 1, true) ~= nil, true)
  eq(calls[1], { "initialize", workspacePath })
  eq(calls[2][1], "attach")
end

T["init: getPlugin gives the settings of the workspace of a file"] = function()
  local workspacePath = helpers.makeWorkspace()
  local plugin = assert(discourseGraphs.getPlugin(workspacePath .. PLAIN_NOTE))
  eq(plugin.workspacePath, workspacePath)
  eq(plugin.settings.nodesFolderPath, "DiscourseGraph")
  eq(workspace.getActiveFile(plugin), nil)
end

T["init: a node file opens with the default setup and no error"] = function()
  local workspacePath = helpers.makeWorkspace()
  vim.cmd("filetype on")
  local notices = helpers.captureNotices(function()
    helpers.editFile(workspacePath .. QUESTION)
  end)
  eq(notices, {})
  eq(#discourseGraphs.getLoadedPlugins(), 1)
  eq(discourseGraphs.getLoadedPlugins()[1].workspacePath, workspacePath)
  eq(vim.v.errmsg, "")
end

T["init: the statusline creates nothing"] = function()
  local folder = helpers.makeTemporaryFolder()
  helpers.writeFile(folder .. "/main.lua", "return 1\n")
  helpers.editFile(folder .. "/main.lua")
  eq(require("discourse-graphs.utils.helpMenu").statusline(), "")
  eq(require("discourse-graphs.utils.syncDgNodesToSupabase").statusline(), "")
  eq(workspace.exists(folder .. "/.discourse-graphs"), false)
end

T["init: settings changed by another program are read"] = function()
  local workspacePath = helpers.makeWorkspace()
  helpers.editFile(workspacePath .. PLAIN_NOTE)
  local plugin = helpers.getPlugin(workspacePath)
  discourseGraphs.onload(plugin)
  vim.wait(400)
  local path = workspace.getDataFilePath(workspacePath)
  local changed = helpers.readFile(path):gsub('"Claim"', '"Assertion"', 1)
  helpers.writeFile(path, changed)
  local isRead = vim.wait(8000, function()
    return plugin.settings.nodeTypes[2].name == "Assertion"
  end, 50)
  discourseGraphs.onunload(plugin)
  eq(isRead, true)
  eq(helpers.readFile(path), changed)
end

return T
