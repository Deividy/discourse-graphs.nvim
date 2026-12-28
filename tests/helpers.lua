local M = {}

local uv = vim.uv

local FLUSH_TIMEOUT_MS = 1000

M.ROOT = vim.fn.getcwd()
M.FIXTURE_WORKSPACE = M.ROOT .. "/tests/fixtures/workspace"

M.TEMPORARY_ROOT =
  vim.fs.normalize(assert(uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))))

local MODULE_PREFIX = "discourse-graphs."
local GUARD_FLAG = "discourse_graphs_test_guard"

local temporaryFolders = {}
local replacedModules = {}
local stubbedFunctions = {}
local servers = {}
local uiSelect = vim.ui.select
local uiInput = vim.ui.input

---@param path string
---@return boolean
function M.isTemporaryPath(path)
  local real = uv.fs_realpath(path) or path
  return vim.startswith(vim.fs.normalize(real), M.TEMPORARY_ROOT .. "/")
end

---@param workspacePath string
function M.assertTemporaryWorkspace(workspacePath)
  if not M.isTemporaryPath(workspacePath) then
    error(
      string.format(
        "Tests only load workspaces under %s, not %s",
        M.TEMPORARY_ROOT,
        workspacePath
      ),
      0
    )
  end
end

local guardSettingsFiles = function()
  if vim.g[GUARD_FLAG] then
    return
  end
  vim.g[GUARD_FLAG] = true
  local pluginRegistry = require("discourse-graphs.plugin")
  for _, name in ipairs({ "loadSettings", "saveSettings" }) do
    local run = pluginRegistry[name]
    pluginRegistry[name] = function(plugin, ...)
      M.assertTemporaryWorkspace(plugin.workspacePath)
      return run(plugin, ...)
    end
  end
end

guardSettingsFiles()

local copyFolder
copyFolder = function(source, destination)
  vim.fn.mkdir(destination, "p")
  for name, kind in vim.fs.dir(source) do
    local from = vim.fs.joinpath(source, name)
    local to = vim.fs.joinpath(destination, name)
    if kind == "directory" then
      copyFolder(from, to)
    else
      assert(uv.fs_copyfile(from, to))
    end
  end
end

---@return string
function M.makeTemporaryFolder()
  local path = vim.fn.tempname() .. "-dg"
  vim.fn.mkdir(path, "p")
  local folder = vim.fs.normalize(assert(uv.fs_realpath(path)))
  table.insert(temporaryFolders, folder)
  return folder
end

---@return string
function M.makeWorkspace()
  local workspacePath = M.makeTemporaryFolder()
  copyFolder(M.FIXTURE_WORKSPACE, workspacePath)
  return workspacePath
end

---@return string
function M.makeEmptyWorkspace()
  local workspacePath = M.makeTemporaryFolder()
  vim.fn.mkdir(workspacePath .. "/.discourse-graphs", "p")
  return workspacePath
end

---@param workspacePath string
---@return DiscourseGraphPlugin
function M.getPlugin(workspacePath)
  M.assertTemporaryWorkspace(workspacePath)
  return assert(require("discourse-graphs.plugin").getPlugin(workspacePath))
end

---@param path string
---@return string
function M.readFile(path)
  local file = assert(io.open(path, "rb"))
  local content = file:read("*a")
  file:close()
  return content
end

---@param path string
---@param content string
function M.writeFile(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "wb"))
  file:write(content)
  file:close()
end

---@param path string
---@return integer
function M.editFile(path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  return vim.api.nvim_get_current_buf()
end

---@param run fun()
---@return string[]
function M.captureNotices(run)
  local messages = {}
  local notify = vim.notify
  vim.notify = function(message)
    table.insert(messages, message)
  end
  local ok, err = pcall(run)
  local isFlushed = false
  vim.schedule(function()
    isFlushed = true
  end)
  vim.wait(FLUSH_TIMEOUT_MS, function()
    return isFlushed
  end)
  vim.notify = notify
  assert(ok, err)
  return messages
end

---@param answers (integer|string|false)[]
---@return { prompt: string, labels: string[] }[]
function M.answerSelectWith(answers)
  local shown = {}
  vim.ui.select = function(items, options, onChoice)
    local labels = vim.tbl_map(options.format_item or tostring, items)
    table.insert(shown, { prompt = options.prompt, labels = labels })
    local answer = table.remove(answers, 1)
    local index = type(answer) == "string" and vim.fn.index(labels, answer) + 1
      or answer
    onChoice(index and items[index] or nil, index or nil)
  end
  return shown
end

---@param answers (string|boolean)[]
---@return { prompt: string, default?: string }[]
function M.answerInputWith(answers)
  local shown = {}
  vim.ui.input = function(options, onSubmit)
    table.insert(shown, { prompt = options.prompt, default = options.default })
    local answer = table.remove(answers, 1)
    if answer == true then
      answer = options.default
    end
    onSubmit(answer or nil)
  end
  return shown
end

---@param choice integer
function M.answerConfirmWith(choice)
  rawset(vim.fn, "confirm", function()
    return choice
  end)
end

---@param keys string
function M.press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end

---@param pattern string
---@return integer
function M.gotoLine(pattern)
  for index, line in ipairs(M.getLines()) do
    if line:find(pattern, 1, true) then
      vim.api.nvim_win_set_cursor(0, { index, 0 })
      return index
    end
  end
  error(string.format("No line contains %s", pattern))
end

---@return string[]
function M.getLines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

---@param text string
---@return boolean
function M.hasLine(text)
  for _, line in ipairs(M.getLines()) do
    if line:find(text, 1, true) then
      return true
    end
  end
  return false
end

local fillModule = function(module, content)
  for name in pairs(module) do
    module[name] = nil
  end
  for name, value in pairs(content) do
    module[name] = value
  end
end

---@param name string
---@param content table
function M.standIn(name, content)
  local module = require(MODULE_PREFIX .. name)
  replacedModules[module] = replacedModules[module]
    or vim.tbl_extend("force", {}, module)
  fillModule(module, content)
end

---@param name string
---@param functions table<string, function>
function M.stub(name, functions)
  local module = require(MODULE_PREFIX .. name)
  for functionName, fn in pairs(functions) do
    table.insert(
      stubbedFunctions,
      { module = module, name = functionName, fn = module[functionName] }
    )
    module[functionName] = fn
  end
end

---@param results TFile[]
---@return { query: string, nodeTypeId?: string }[]
function M.standInQueryEngine(results)
  local searches = {}
  M.standIn("search.QueryEngine", {
    new = function()
      return {
        searchDiscourseNodesByTitle = function(_, query, nodeTypeId)
          table.insert(searches, { query = query, nodeTypeId = nodeTypeId })
          return results
        end,
      }
    end,
  })
  return searches
end

local isComplete = function(received)
  local headerEnd = received:find("\r\n\r\n", 1, true)
  if not headerEnd then
    return false
  end
  local contentLength = tonumber(received:match("[Cc]ontent%-[Ll]ength: (%d+)"))
  return #received - headerEnd - 3 >= (contentLength or 0)
end

---@param status string
---@return { url: string, request?: string }
function M.startServer(status)
  local response = table.concat({
    "HTTP/1.1 " .. status,
    "Content-Type: application/json",
    "Content-Length: 2",
    "Connection: close",
    "",
    "{}",
  }, "\r\n")
  local server = assert(uv.new_tcp())
  assert(server:bind("127.0.0.1", 0))
  local capture = { url = "http://127.0.0.1:" .. server:getsockname().port }
  server:listen(4, function()
    local socket = assert(uv.new_tcp())
    server:accept(socket)
    local received = ""
    socket:read_start(function(_, chunk)
      received = received .. (chunk or "")
      if not isComplete(received) then
        return
      end
      capture.request = received
      socket:read_stop()
      socket:write(response, function()
        socket:close()
      end)
    end)
  end)
  table.insert(servers, server)
  return capture
end

local restoreUi = function()
  vim.ui.select = uiSelect
  vim.ui.input = uiInput
  rawset(vim.fn, "confirm", nil)
  for index = #stubbedFunctions, 1, -1 do
    local stubbed = stubbedFunctions[index]
    stubbed.module[stubbed.name] = stubbed.fn
  end
  stubbedFunctions = {}
  for module, content in pairs(replacedModules) do
    fillModule(module, content)
  end
  replacedModules = {}
  for _, server in ipairs(servers) do
    server:close()
  end
  servers = {}
end

local unloadWorkspaces = function()
  local discourseGraphs = require("discourse-graphs")
  for _, plugin in ipairs(discourseGraphs.getLoadedPlugins()) do
    discourseGraphs.onunload(plugin)
  end
end

function M.cleanup()
  unloadWorkspaces()
  restoreUi()
  vim.cmd("filetype off")
  vim.cmd("silent! %bwipeout!")
  for _, folder in ipairs(temporaryFolders) do
    vim.fn.delete(folder, "rf")
  end
  temporaryFolders = {}
  vim.g.discourse_graphs = nil
  require("discourse-graphs.config").setup({})
  require("discourse-graphs.plugin").unload()
end

return M
