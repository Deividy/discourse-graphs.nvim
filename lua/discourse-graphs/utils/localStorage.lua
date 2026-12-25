local M = {}

local FOLDER_NAME = "discourse-graphs"
local PRIVATE_FOLDER_MODE = tonumber("700", 8)
local PRIVATE_FILE_MODE = tonumber("600", 8)

local toPath = function(key)
  local fileName = key:gsub("[^%w%-_.]", function(character)
    return string.format("%%%02X", character:byte())
  end)
  return vim.fs.joinpath(M.getFolder(), fileName)
end

local writePrivateFile = function(path, content)
  local fd, openError = vim.uv.fs_open(path, "wx", PRIVATE_FILE_MODE)
  if not fd then
    return nil, openError
  end
  local written, writeError = vim.uv.fs_write(fd, content, 0)
  vim.uv.fs_close(fd)
  return written == #content, writeError
end

---@return string
function M.getFolder()
  local stateFolder = vim.fs.dirname(vim.fn.stdpath("state"))
  return vim.fs.joinpath(stateFolder, FOLDER_NAME)
end

---@param key string
---@return string?
function M.getItem(key)
  local file = io.open(toPath(key), "rb")
  if not file then
    return nil
  end
  local content = file:read("*a")
  file:close()
  return content
end

---@param key string
---@param value string
function M.setItem(key, value)
  local path = toPath(key)
  local temporaryPath = string.format("%s.%d", path, vim.uv.os_getpid())
  vim.fn.mkdir(vim.fs.dirname(M.getFolder()), "p")
  vim.uv.fs_mkdir(M.getFolder(), PRIVATE_FOLDER_MODE)
  vim.uv.fs_unlink(temporaryPath)
  local isWritten, err = writePrivateFile(temporaryPath, value)
  if isWritten then
    isWritten, err = vim.uv.fs_rename(temporaryPath, path)
  end
  if not isWritten then
    vim.uv.fs_unlink(temporaryPath)
    error(string.format("Cannot save %s: %s", key, tostring(err)), 0)
  end
end

---@param key string
function M.removeItem(key)
  vim.uv.fs_unlink(toPath(key))
end

return M
