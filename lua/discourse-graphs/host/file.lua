local errors = require("discourse-graphs.lib.errors")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local MS_PER_SECOND = 1000
local HALF_MS = 0.5

---@param plugin DiscourseGraphPlugin
---@param folderpath string
---@return boolean?
---@return DgError?
function M.checkAndCreateFolder(plugin, folderpath)
  if not folderpath or folderpath == "" then
    return true, nil
  end
  local normalizedPath = workspace.normalizePath(folderpath)
  if
    workspace.exists(vim.fs.joinpath(plugin.workspacePath, normalizedPath))
  then
    return true, nil
  end
  return workspace.createFolder(plugin, normalizedPath)
end

---@class UniqueFilepathParams
---@field plugin DiscourseGraphPlugin
---@field filename string
---@field folderpath string

---@param params UniqueFilepathParams
---@return string
function M.getNewUniqueFilepath(params)
  local plugin, filename, folderpath =
    params.plugin, params.filename, params.folderpath
  local extension = filename:match("([^.]*)$")
  local base = filename:gsub("%.[^/.]+$", "")
  local toPath = function(name)
    return workspace.normalizePath(string.format("%s/%s", folderpath, name))
  end

  local fname = toPath(filename)
  local num = 1
  while workspace.exists(vim.fs.joinpath(plugin.workspacePath, fname)) do
    fname = toPath(string.format("%s %d.%s", base, num, extension))
    num = num + 1
  end
  return fname
end

---@param filePath string
---@return string?
---@return DgError?
function M.readBinary(filePath)
  local file, openError = io.open(filePath, "rb")
  if not file then
    return nil, errors.new("unreadable", tostring(openError))
  end
  local content = file:read("*a")
  file:close()
  return content, nil
end

---@param filePath string
---@param times { ctime?: number, mtime?: number }
function M.setFileTimes(filePath, times)
  for _, time in ipairs({ times.ctime or 0, times.mtime or 0 }) do
    if time > 0 then
      local seconds = (time + HALF_MS) / MS_PER_SECOND
      vim.uv.fs_utime(filePath, seconds, seconds)
    end
  end
end

---@param path string
---@return boolean
function M.isFolder(path)
  local stats = vim.uv.fs_stat(path)
  return stats ~= nil and stats.type == "directory"
end

return M
