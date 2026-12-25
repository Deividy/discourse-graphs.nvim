local errors = require("discourse-graphs.utils.errors")
local picker = require("discourse-graphs.components.picker")

local M = {}

local JSON_EXTENSION = ".json"

local hasJsonExtension = function(path)
  return vim.endswith(path:lower(), JSON_EXTENSION)
end

local toAbsolutePath = function(path)
  return vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(path), ":p"))
end

local isFolder = function(path)
  local stats = vim.uv.fs_stat(path)
  return stats ~= nil and stats.type == "directory"
end

---@param path string
---@return string?
---@return DgError?
function M.readFile(path)
  local file, openError = io.open(path, "rb")
  if not file then
    return nil, errors.new("fileNotFound", tostring(openError))
  end
  local content = file:read("*a")
  file:close()
  return content, nil
end

---@param path string
---@param content string
---@return boolean?
---@return DgError?
function M.writeFile(path, content)
  local file, openError = io.open(path, "wb")
  if not file then
    return nil, errors.new("unreadable", tostring(openError))
  end
  local isWritten, writeError = file:write(content)
  local isClosed, closeError = file:close()
  if not isWritten or not isClosed then
    return nil, errors.new("unreadable", tostring(writeError or closeError))
  end
  return true, nil
end

local confirmReplace = function(title, filePath, onConfirm, onCancel)
  if not vim.uv.fs_stat(filePath) then
    onConfirm()
    return
  end
  picker.confirm({
    title = title,
    message = string.format("%s already exists. Replace it?", filePath),
    confirmLabel = "Replace",
  }, onConfirm, onCancel)
end

---@param params { title: string, fileName: string, content: string }
---@param callback fun(err: DgError?, filePath: string?)
function M.saveJsonToUserLocation(params, callback)
  picker.input({
    prompt = string.format("%s: ", params.title),
    default = vim.fs.joinpath(vim.fn.getcwd(), params.fileName),
    completion = "file",
  }, function(text)
    if not text or vim.trim(text) == "" then
      callback(nil, nil)
      return
    end

    local filePath = toAbsolutePath(vim.trim(text))
    if isFolder(filePath) then
      filePath = vim.fs.joinpath(filePath, params.fileName)
    end
    if not hasJsonExtension(filePath) then
      filePath = filePath .. JSON_EXTENSION
    end
    confirmReplace(params.title, filePath, function()
      local _, writeError = M.writeFile(filePath, params.content)
      callback(writeError, not writeError and filePath or nil)
    end, function()
      callback(nil, nil)
    end)
  end)
end

---@param params { title: string }
---@param callback fun(err: DgError?, file: { content: string, sourcePath: string }?)
function M.openJsonFromUserLocation(params, callback)
  picker.input({
    prompt = string.format("%s: ", params.title),
    completion = "file",
  }, function(text)
    if not text or vim.trim(text) == "" then
      callback(nil, nil)
      return
    end

    local sourcePath = toAbsolutePath(vim.trim(text))
    if not hasJsonExtension(sourcePath) then
      callback(
        errors.new(
          "fileNotFound",
          string.format("%s is not a JSON file", sourcePath)
        ),
        nil
      )
      return
    end
    local content, readError = M.readFile(sourcePath)
    if not content then
      callback(readError, nil)
      return
    end
    callback(nil, { content = content, sourcePath = sourcePath })
  end)
end

return M
