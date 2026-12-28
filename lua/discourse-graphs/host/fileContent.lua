local errors = require("discourse-graphs.lib.errors")

local uv = vim.uv

local M = {}

local M = {}
local DATA_FOLDER_NAME = ".discourse-graphs"
local MAX_WRITE_ATTEMPTS = 3
local DEFAULT_FILE_MODE = 420
local READ_MODE = 292
local LINE_ENDINGS = { unix = "\n", dos = "\r\n", mac = "\r" }

---@alias WriteOutcome "written" | "unchanged" | "unreadable"

---@class WriteResult
---@field outcome WriteOutcome
---@field content? string
---@field target? "disk" | "buffer"
---@field error? DgError
---@field data? unknown

---@class ProcessOptions
---@field create? boolean

---@param stats uv.fs_stat.result
---@return string
function M.makeToken(stats)
  return string.format(
    "%d:%d:%d",
    stats.mtime.sec,
    stats.mtime.nsec,
    stats.size
  )
end

local readToken = function(path)
  local stats = uv.fs_stat(path)
  if not stats then
    return "missing"
  end
  return M.makeToken(stats) .. ":" .. stats.ino
end

---@param path string
---@return string?
---@return DgError?
function M.readDisk(path)
  local fd, openError, openCode = uv.fs_open(path, "r", READ_MODE)
  if not fd then
    if openCode == "ENOENT" then
      return nil, nil
    end
    return nil, errors.new("unreadable", openError)
  end
  local stats = uv.fs_fstat(fd)
  local content, readError = uv.fs_read(fd, stats.size, 0)
  uv.fs_close(fd)
  if not content then
    return nil, errors.new("unreadable", readError)
  end
  return content, nil
end

local readDiskWithToken = function(path)
  local content, token
  for _ = 1, MAX_WRITE_ATTEMPTS do
    token = readToken(path)
    local err
    content, err = M.readDisk(path)
    if err then
      return nil, nil, err
    end
    if readToken(path) == token then
      break
    end
  end
  return content, token, nil
end

local isLinkedDataFile = function(path)
  local stats = uv.fs_lstat(path)
  return stats ~= nil
    and stats.type == "link"
    and vim.fs.basename(vim.fs.dirname(path)) == DATA_FOLDER_NAME
end

---@param path string
---@param content string
---@return DgError?
function M.writeInPlace(path, content)
  if isLinkedDataFile(path) then
    return errors.new("unreadable", path .. " is a link and is not written")
  end
  local fd, openError = uv.fs_open(path, "w", DEFAULT_FILE_MODE)
  if not fd then
    return errors.new("unreadable", openError)
  end
  local offset = 0
  local writeError = nil
  while offset < #content and not writeError do
    local written
    written, writeError = uv.fs_write(fd, content:sub(offset + 1), offset)
    offset = offset + (written or 0)
  end
  local _, syncError = uv.fs_fsync(fd)
  uv.fs_close(fd)
  local err = writeError or syncError
  return err and errors.new("unreadable", err) or nil
end

local writeIfUnchanged = function(path, content, token)
  if token and readToken(path) ~= token then
    return false, nil
  end
  local err = M.writeInPlace(path, content)
  return err == nil, err
end

local makeUnreadable = function(err)
  return { outcome = "unreadable", error = err }
end

local makeNotFound = function(path)
  return makeUnreadable(errors.new("fileNotFound", path .. " does not exist"))
end

local runTransform = function(fn, content)
  local updated, err = fn(content)
  if updated == nil and err then
    return nil, makeUnreadable(err)
  end
  if updated == nil or updated == content then
    return nil, { outcome = "unchanged", content = content }
  end
  return updated, nil
end

---@param path string
---@param fn fun(content: string?): string?, DgError?
---@param options ProcessOptions
---@return WriteResult
function M.processDisk(path, fn, options)
  local attempt = 0
  while true do
    attempt = attempt + 1
    local onDisk, token, readError = readDiskWithToken(path)
    if readError then
      return makeUnreadable(readError)
    end
    if onDisk == nil and not options.create then
      return makeNotFound(path)
    end

    local updated, earlyResult = runTransform(fn, onDisk)
    if earlyResult then
      return earlyResult
    end

    local expected = attempt < MAX_WRITE_ATTEMPTS and token or nil
    local wasWritten, writeError = writeIfUnchanged(path, updated, expected)
    if writeError then
      return makeUnreadable(writeError)
    end
    if wasWritten then
      return { outcome = "written", content = updated, target = "disk" }
    end
  end
end

---@param bufnr integer
---@return string
function M.readBufferText(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  if #lines == 1 and lines[1] == "" then
    return ""
  end
  local lineEnding = LINE_ENDINGS[vim.bo[bufnr].fileformat]
  local text = table.concat(lines, lineEnding)
  if vim.bo[bufnr].endofline then
    return text .. lineEnding
  end
  return text
end

local countSharedLines = function(oldLines, newLines, readOffset)
  local limit = math.min(#oldLines, #newLines)
  local count = 0
  while count < limit do
    local oldLine = oldLines[readOffset(#oldLines, count)]
    local newLine = newLines[readOffset(#newLines, count)]
    if oldLine ~= newLine then
      break
    end
    count = count + 1
  end
  return count
end

local fromStart = function(_, count)
  return count + 1
end

local fromEnd = function(length, count)
  return length - count
end

local writeBufferText = function(bufnr, text)
  local lineEnding = LINE_ENDINGS[vim.bo[bufnr].fileformat]
  if text:sub(-#lineEnding) == lineEnding then
    text = text:sub(1, -#lineEnding - 1)
  end
  local newLines =
    vim.split((text:gsub(lineEnding, "\n")), "\n", { plain = true })
  local oldLines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  local prefix = countSharedLines(oldLines, newLines, fromStart)
  local remainingOld = vim.list_slice(oldLines, prefix + 1)
  local remainingNew = vim.list_slice(newLines, prefix + 1)
  local suffix = countSharedLines(remainingOld, remainingNew, fromEnd)

  vim.api.nvim_buf_set_lines(
    bufnr,
    prefix,
    #oldLines - suffix,
    false,
    vim.list_slice(newLines, prefix + 1, #newLines - suffix)
  )
end

local saveBuffer = function(bufnr)
  local backupcopy = vim.bo[bufnr].backupcopy
  vim.bo[bufnr].backupcopy = "yes"
  local ok, err = pcall(vim.api.nvim_buf_call, bufnr, function()
    vim.cmd("silent write")
  end)
  vim.bo[bufnr].backupcopy = backupcopy
  if ok then
    return nil
  end
  return errors.new("unreadable", tostring(err))
end

---@param bufnr? integer
function M.reloadCleanBuffer(bufnr)
  if not bufnr or vim.bo[bufnr].modified then
    return
  end
  vim.api.nvim_buf_call(bufnr, function()
    vim.cmd("silent edit!")
  end)
end

local syncCleanBuffer = function(bufnr, onDisk)
  local hasAutoread = vim.bo[bufnr].autoread
  vim.bo[bufnr].autoread = true
  vim.cmd(string.format("silent! checktime %d", bufnr))
  vim.bo[bufnr].autoread = hasAutoread
  if onDisk ~= M.readBufferText(bufnr) then
    M.reloadCleanBuffer(bufnr)
  end
end

---@param bufnr integer
---@param path string
---@param fn fun(content: string?): string?, DgError?
---@return WriteResult
function M.processBuffer(bufnr, path, fn)
  local hasUnsavedChanges = vim.bo[bufnr].modified
  local onDisk = M.readDisk(path)
  if not hasUnsavedChanges and onDisk ~= nil then
    syncCleanBuffer(bufnr, onDisk)
  end

  local updated, earlyResult = runTransform(fn, M.readBufferText(bufnr))
  if earlyResult then
    return earlyResult
  end

  writeBufferText(bufnr, updated)
  if hasUnsavedChanges or onDisk == nil then
    return { outcome = "written", content = updated, target = "buffer" }
  end
  local saveError = saveBuffer(bufnr)
  if saveError then
    return {
      outcome = "written",
      content = updated,
      target = "buffer",
      error = saveError,
    }
  end
  return { outcome = "written", content = updated, target = "disk" }
end

return M
