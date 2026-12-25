local config = require("discourse-graphs.config")
local console = require("discourse-graphs.utils.console")
local constants = require("discourse-graphs.constants")
local jsString = require("discourse-graphs.utils.jsString")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local mimeType = require("discourse-graphs.utils.mimeType")
local notice = require("discourse-graphs.utils.notice").notice
local picker = require("discourse-graphs.components.picker")

local M = {}

local MODAL_TITLE = "Discourse Graphs feedback"
local NOT_CONFIGURED_NOTICE_MS = 5000
local FAILURE_MESSAGES = {
  network = "Failed to submit feedback. Please check your connection.",
  http = "Failed to submit feedback. Please try again.",
}
local MAX_SCREENSHOT_SIZE_MB = 3
local MAX_SCREENSHOT_SIZE_BYTES = MAX_SCREENSHOT_SIZE_MB * 1024 * 1024
local EMAIL_PATTERN = "^[^%s@]+@[^%s@]+%.[^%s@]+$"
local PAYLOAD_KEYS = {
  "email",
  "title",
  "description",
  "type",
  "pluginVersion",
  "screenshot",
}
local SCREENSHOT_KEYS = { "data", "mimeType", "name" }
local DEFAULT_FEEDBACK_TYPE = "bugReport"

M.FEEDBACK_TYPES = { "feedback", "bugReport", "featureRequest" }

M.FEEDBACK_TYPE_LABELS = {
  feedback = "Feedback",
  bugReport = "Bug report",
  featureRequest = "Feature request",
}

---@alias FeedbackType "feedback" | "bugReport" | "featureRequest"

---@class FeedbackScreenshot
---@field data string
---@field mimeType string
---@field name string

---@class FeedbackFields
---@field email string
---@field title string
---@field description? string
---@field type FeedbackType
---@field screenshotPath? string

local toOptionalText = function(value)
  local trimmed = jsString.trim(value or "")
  return trimmed ~= "" and trimmed or nil
end

---@return string?
function M.getFeedbackEndpoint()
  local nextApiRoot = config.get().nextApiRoot
  if not nextApiRoot or nextApiRoot == "" then
    return nil
  end
  return string.format("%s/feedback", (nextApiRoot:gsub("/+$", "")))
end

---@param value string
---@return boolean
function M.isValidEmail(value)
  return value:match(EMAIL_PATTERN) ~= nil
end

---@param fields FeedbackFields
---@return boolean
function M.isSubmittable(fields)
  local email = jsString.trim(fields.email or "")
  return jsString.trim(fields.title or "") ~= ""
    and email ~= ""
    and M.isValidEmail(email)
    and vim.list_contains(M.FEEDBACK_TYPES, fields.type)
end

---@param path string
---@return string?
function M.getScreenshotError(path)
  local stats, err = vim.uv.fs_stat(path)
  if not stats then
    return err
  end
  if stats.size <= MAX_SCREENSHOT_SIZE_BYTES then
    return nil
  end
  return string.format(
    "Image is too large. Please use an image under %d MB.",
    MAX_SCREENSHOT_SIZE_MB
  )
end

---@param path string
---@return FeedbackScreenshot
function M.readScreenshot(path)
  local file = assert(io.open(path, "rb"))
  local content = file:read("*a")
  file:close()
  if not content or content == "" then
    error("Failed to read file as base64", 0)
  end
  local fileType = mimeType.getMimeTypeForPath(path)
  return json.object({
    data = vim.base64.encode(content),
    mimeType = fileType ~= mimeType.DEFAULT_MIME_TYPE and fileType or "",
    name = vim.fs.basename(path),
  }, SCREENSHOT_KEYS)
end

---@param fields FeedbackFields
---@param screenshot? FeedbackScreenshot
---@return table
function M.buildPayload(fields, screenshot)
  return json.object({
    email = toOptionalText(fields.email),
    title = jsString.trim(fields.title),
    description = toOptionalText(fields.description),
    type = fields.type,
    pluginVersion = string.format("neovim-%s", constants.PLUGIN_VERSION),
    screenshot = screenshot,
  }, PAYLOAD_KEYS)
end

local refuseWithoutEndpoint = function()
  notice(
    "Set nextApiRoot in the discourse-graphs config to send feedback",
    NOT_CONFIGURED_NOTICE_MS,
    vim.log.levels.WARN
  )
end

local getFailureMessage = function(err)
  local status = type(err.cause) == "table" and err.cause.status or nil
  if status then
    return FAILURE_MESSAGES.http
  end
  return FAILURE_MESSAGES.network
end

local reportFailure = function(err, message)
  console.error("[FeedbackModal] request failed:", err)
  notice(message)
end

---@param fields FeedbackFields
---@param callback? fun(isSubmitted: boolean)
function M.submit(fields, callback)
  local onDone = callback or function() end
  local endpoint = M.getFeedbackEndpoint()
  if not endpoint then
    refuseWithoutEndpoint()
    onDone(false)
    return
  end
  if not M.isSubmittable(fields) then
    onDone(false)
    return
  end

  local screenshot
  if fields.screenshotPath then
    local isRead, result = pcall(M.readScreenshot, fields.screenshotPath)
    if not isRead then
      reportFailure(result, FAILURE_MESSAGES.network)
      onDone(false)
      return
    end
    screenshot = result
  end

  local http = lazyRequire.need("utils.http", "Send feedback")
  http.request({
    method = "POST",
    url = endpoint,
    headers = { ["Content-Type"] = "application/json" },
    body = json.encode(M.buildPayload(fields, screenshot)),
  }, function(err)
    if err then
      reportFailure(err, getFailureMessage(err))
      onDone(false)
      return
    end
    notice("Feedback submitted — thank you!")
    onDone(true)
  end)
end

local askFeedbackType = function(fields)
  local feedbackTypes = { DEFAULT_FEEDBACK_TYPE }
  for _, feedbackType in ipairs(M.FEEDBACK_TYPES) do
    if feedbackType ~= DEFAULT_FEEDBACK_TYPE then
      table.insert(feedbackTypes, feedbackType)
    end
  end
  picker.select(feedbackTypes, {
    prompt = MODAL_TITLE,
    formatItem = function(feedbackType)
      return M.FEEDBACK_TYPE_LABELS[feedbackType]
    end,
  }, function(feedbackType)
    if feedbackType then
      fields.type = feedbackType
      M.submit(fields)
    end
  end)
end

local askDescription = function(fields)
  picker.input({
    prompt = "Description (optional) (Add a description): ",
  }, function(description)
    if description == nil then
      return
    end
    fields.description = description
    askFeedbackType(fields)
  end)
end

local askTitle
askTitle = function(fields)
  picker.input({ prompt = "Title * (Add a title): " }, function(title)
    if title == nil then
      return
    end
    if jsString.trim(title) == "" then
      askTitle(fields)
      return
    end
    fields.title = title
    askDescription(fields)
  end)
end

local askEmail
askEmail = function(fields, draft)
  picker.input({
    prompt = "Email * (your@email.com): ",
    default = draft,
  }, function(email)
    if email == nil then
      return
    end
    local trimmed = jsString.trim(email)
    if M.isValidEmail(trimmed) then
      fields.email = email
      askTitle(fields)
      return
    end
    if trimmed ~= "" then
      notice("Please enter a valid email address.")
    end
    askEmail(fields, email)
  end)
end

local askScreenshot
askScreenshot = function(fields, draft)
  picker.input({
    prompt = "Take screenshot (image path, empty for none): ",
    default = draft,
    completion = "file",
  }, function(path)
    if path == nil then
      return
    end
    if jsString.trim(path) == "" then
      askEmail(fields)
      return
    end
    local screenshotPath = vim.fs.normalize(path)
    local screenshotError = M.getScreenshotError(screenshotPath)
    if screenshotError then
      notice(screenshotError)
      askScreenshot(fields, path)
      return
    end
    fields.screenshotPath = screenshotPath
    askEmail(fields)
  end)
end

---@param _ DiscourseGraphPlugin
function M.open(_)
  if not M.getFeedbackEndpoint() then
    refuseWithoutEndpoint()
    return
  end
  askScreenshot({})
end

return M
