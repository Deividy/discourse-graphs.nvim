local errors = require("discourse-graphs.utils.errors")

local M = {}

local SYNC_NOT_CONFIGURED_MESSAGE = "Set supabaseUrl and "
  .. "supabasePublishableKey in the discourse-graphs config to use sync"

local PICKERS =
  { "auto", "snacks", "telescope", "fzf-lua", "mini.pick", "select" }
local CONTEXT_VIEW_SIDES = { "left", "right" }
local NEW_LINK_FORMATS = { "shortest", "relative", "absolute" }
local SUPABASE_OPTIONS =
  { "supabaseUrl", "supabasePublishableKey", "nextApiRoot" }

---@alias PickerName
---| "auto"
---| "snacks"
---| "telescope"
---| "fzf-lua"
---| "mini.pick"
---| "select"

---@alias NewLinkFormat
---| "shortest"
---| "relative"
---| "absolute"

---@class DiscourseContextViewConfig
---@field side "left" | "right"
---@field width integer

---@class DiscourseGraphsConfig
---@field workspacePath? string
---@field picker PickerName
---@field attach boolean
---@field templatesFolder string
---@field newLinkFormat NewLinkFormat
---@field useMarkdownLinks boolean
---@field discourseContextView DiscourseContextViewConfig
---@field supabaseUrl? string
---@field supabasePublishableKey? string
---@field nextApiRoot? string

---@class SupabaseConfig
---@field supabaseUrl string
---@field supabasePublishableKey string
---@field nextApiRoot string

---@type DiscourseGraphsConfig
M.DEFAULT_CONFIG = {
  workspacePath = nil,
  picker = "auto",
  attach = true,
  templatesFolder = "templates",
  newLinkFormat = "shortest",
  useMarkdownLinks = false,
  discourseContextView = { side = "right", width = 40 },
  supabaseUrl = nil,
  supabasePublishableKey = nil,
  nextApiRoot = nil,
}

local KNOWN_OPTIONS = {
  "workspacePath",
  "picker",
  "attach",
  "templatesFolder",
  "newLinkFormat",
  "useMarkdownLinks",
  "discourseContextView",
  "supabaseUrl",
  "supabasePublishableKey",
  "nextApiRoot",
}

local setupOptions = {}

local fail = function(message)
  error(errors.new("invalidConfig", "discourse-graphs: " .. message), 0)
end

local checkKnownKeys = function(options, knownKeys, prefix)
  for key in pairs(options) do
    if not vim.list_contains(knownKeys, key) then
      fail(string.format("unknown option %s%s", prefix, tostring(key)))
    end
  end
end

local checkType = function(name, value, expected, isOptional)
  local ok, err = pcall(vim.validate, name, value, expected, isOptional)
  if not ok then
    fail(tostring(err))
  end
end

local checkOneOf = function(name, value, choices)
  if not vim.list_contains(choices, value) then
    fail(
      string.format(
        "%s must be one of %s, got %s",
        name,
        table.concat(choices, ", "),
        vim.inspect(value)
      )
    )
  end
end

local validate = function(options)
  checkType("options", options, "table")
  checkKnownKeys(options, KNOWN_OPTIONS, "")
  checkType("workspacePath", options.workspacePath, "string", true)
  checkType("attach", options.attach, "boolean")
  checkType("templatesFolder", options.templatesFolder, "string")
  checkOneOf("newLinkFormat", options.newLinkFormat, NEW_LINK_FORMATS)
  checkType("useMarkdownLinks", options.useMarkdownLinks, "boolean")
  checkOneOf("picker", options.picker, PICKERS)
  for _, name in ipairs(SUPABASE_OPTIONS) do
    checkType(name, options[name], "string", true)
  end

  local contextView = options.discourseContextView
  checkType("discourseContextView", contextView, "table")
  checkKnownKeys(contextView, { "side", "width" }, "discourseContextView.")
  checkOneOf("discourseContextView.side", contextView.side, CONTEXT_VIEW_SIDES)
  checkType("discourseContextView.width", contextView.width, "number")
end

local merge = function(...)
  return vim.tbl_deep_extend("force", {}, M.DEFAULT_CONFIG, ...)
end

---@param options? table
function M.setup(options)
  local candidate = options or {}
  checkType("options", candidate, "table")
  validate(merge(vim.g.discourse_graphs or {}, candidate))
  setupOptions = vim.deepcopy(candidate)
end

---@return DiscourseGraphsConfig
function M.get()
  local globalOptions = vim.g.discourse_graphs or {}
  checkType("vim.g.discourse_graphs", globalOptions, "table")
  local merged = merge(globalOptions, setupOptions)
  validate(merged)
  return merged
end

---@return DgError?
function M.getSyncConfigError()
  local options = M.get()
  local isConfigured = (options.supabaseUrl or "") ~= ""
    and (options.supabasePublishableKey or "") ~= ""
  if isConfigured then
    return nil
  end
  return errors.new("notConfigured", SYNC_NOT_CONFIGURED_MESSAGE)
end

---@return SupabaseConfig?
---@return DgError?
function M.getSupabaseConfig()
  local options = M.get()
  local supabaseConfig = {}
  for _, name in ipairs(SUPABASE_OPTIONS) do
    if not options[name] or options[name] == "" then
      return nil,
        errors.new(
          "notConfigured",
          string.format(
            "Set %s in the discourse-graphs config to use sync features",
            table.concat(SUPABASE_OPTIONS, ", ")
          )
        )
    end
    supabaseConfig[name] = options[name]
  end
  return supabaseConfig, nil
end

return M
