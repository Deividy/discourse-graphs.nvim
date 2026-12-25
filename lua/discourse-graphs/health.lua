local M = {}

local MINIMUM_NVIM_VERSION = "0.11"

local OPTIONAL_PICKERS = {
  { name = "snacks.picker", module = "snacks" },
  { name = "telescope.nvim", module = "telescope" },
  { name = "fzf-lua", module = "fzf-lua" },
  { name = "mini.pick", module = "mini.pick" },
}

local checkNeovim = function()
  if vim.fn.has("nvim-" .. MINIMUM_NVIM_VERSION) == 1 then
    vim.health.ok(string.format("Neovim %s", tostring(vim.version())))
    return
  end
  vim.health.error(
    string.format("Neovim %s or newer is required", MINIMUM_NVIM_VERSION)
  )
end

local checkConfig = function()
  local ok, err = pcall(require("discourse-graphs.config").get)
  if ok then
    vim.health.ok("Configuration is valid")
    return true
  end
  vim.health.error(tostring(err))
  return false
end

local findWorkspace = function()
  local workspace = require("discourse-graphs.utils.workspace")
  local previousBuffer = vim.fn.bufnr("#")
  local hasPreviousBuffer = previousBuffer > 0
    and vim.api.nvim_buf_is_valid(previousBuffer)
  local bufnr = hasPreviousBuffer and previousBuffer or 0
  local workspacePath = workspace.getWorkspacePath(bufnr)
  vim.health.ok(string.format("Notes folder: %s", workspacePath))
  return workspacePath
end

local describeSettings = function(settings)
  return string.format(
    "%d node types, %d relation types, %d discourse relations, "
      .. "sync mode %s",
    #settings.nodeTypes,
    #settings.relationTypes,
    #settings.discourseRelations,
    settings.syncModeEnabled == true and "on" or "off"
  )
end

local checkDataFile = function(workspacePath)
  local workspace = require("discourse-graphs.utils.workspace")
  local path = workspace.getDataFilePath(workspacePath)
  if not workspace.exists(path) then
    vim.health.info("data.json does not exist yet: run :DG to start")
    return
  end

  local _, readError = workspace.readJson(path)
  if readError then
    vim.health.error(string.format("data.json: %s", readError.message))
    return
  end

  local plugin, err =
    require("discourse-graphs.plugin").getPlugin(workspacePath)
  if not plugin then
    vim.health.error(string.format("data.json: %s", err.message))
    return
  end
  vim.health.ok(
    string.format("data.json parses: %s", describeSettings(plugin.settings))
  )
end

local isRelationsFile = function(data)
  local json = require("discourse-graphs.utils.json")
  return json.isObject(data)
    and type(data.version) == "number"
    and type(data.lastModified) == "number"
    and json.isObject(data.relations)
end

local checkRelationsFile = function(workspacePath)
  local workspace = require("discourse-graphs.utils.workspace")
  local path = workspace.getRelationsFilePath(workspacePath)
  if not workspace.exists(path) then
    vim.health.ok("relations.json does not exist yet (no relations)")
    return
  end

  local data, err = workspace.readJson(path)
  if err then
    vim.health.error(string.format("relations.json: %s", err.message))
    return
  end
  if not isRelationsFile(data) then
    vim.health.error(
      "relations.json does not have version, lastModified and relations"
    )
    return
  end
  vim.health.ok(
    string.format(
      "relations.json parses: version %d, %d relations",
      data.version,
      #vim.tbl_keys(data.relations)
    )
  )
end

local checkPickers = function()
  local found = {}
  for _, picker in ipairs(OPTIONAL_PICKERS) do
    if pcall(require, picker.module) then
      table.insert(found, picker.name)
    end
  end
  if #found == 0 then
    vim.health.info("No optional picker found, vim.ui.select is used")
    return
  end
  vim.health.ok(
    string.format("Optional pickers found: %s", table.concat(found, ", "))
  )
end

local checkSupabase = function()
  local supabaseConfig = require("discourse-graphs.config").getSupabaseConfig()
  if supabaseConfig then
    vim.health.ok("Sync backend is configured")
    return
  end
  vim.health.info(
    "Sync backend is not configured: sync, publish and import are off"
  )
end

function M.check()
  vim.health.start("discourse-graphs")
  checkNeovim()
  if not checkConfig() then
    return
  end

  local workspacePath = findWorkspace()
  checkDataFile(workspacePath)
  checkRelationsFile(workspacePath)
  checkPickers()
  checkSupabase()
end

return M
