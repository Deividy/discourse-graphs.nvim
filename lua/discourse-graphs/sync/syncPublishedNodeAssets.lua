local assetLimits = require("discourse-graphs.sync.assetLimits")
local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local date = require("discourse-graphs.lib.date")
local files = require("discourse-graphs.sync.files")
local getMimeTypeForPath =
  require("discourse-graphs.lib.mimeType").getMimeTypeForPath
local http = require("discourse-graphs.lib.http")
local jsString = require("discourse-graphs.lib.jsString")
local lists = require("discourse-graphs.lib.lists")
local maskNonProse = require("discourse-graphs.lib.maskNonProse").maskNonProse
local metadataCache = require("discourse-graphs.host.metadataCache")
local notice = require("discourse-graphs.lib.notice").notice
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local WIKILINK_EMBED_PATTERN = "!%[%[([^%]|]+)[^%]]*%]%]"
local MARKDOWN_EMBED_PATTERN = "!%[[^%]]*%]%(([^)%s]+)[^)]*%)"
local URL_SCHEME_PATTERN = "^%a[%w+.-]*://"

---@class EmbeddedAttachment
---@field link string
---@field file TFile

local decodeLink = function(link)
  return (
    link:gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
  )
end

local listEmbedLinks = function(file)
  local content, readError = workspace.read(file)
  if not content then
    error(readError, 0)
  end
  local lines = vim.split(content, "\n", { plain = true })
  local links = {}
  for _, line in ipairs(maskNonProse(lines)) do
    for link in line:gmatch(WIKILINK_EMBED_PATTERN) do
      table.insert(links, jsString.trim(link))
    end
    for link in line:gmatch(MARKDOWN_EMBED_PATTERN) do
      if not link:match(URL_SCHEME_PATTERN) then
        table.insert(links, decodeLink(link))
      end
    end
  end
  return links
end

local syncNodeAssets = function(params)
  local plugin, client = params.plugin, params.client
  local nodeId, spaceId = params.nodeId, params.spaceId
  local attachments = params.attachments
    or M.findEmbeddedAttachments(plugin, params.file)
  local referenceQuery =
    { space_id = "eq." .. spaceId, source_local_id = "eq." .. nodeId }

  local selectQuery = vim.tbl_extend("force", { select = "*" }, referenceQuery)
  local err, existingReferences =
    async.call(http.select, client, "my_file_references", selectQuery)
  if err then
    console.error("Could not get the file references:", err)
    return
  end
  local existingReferencesByPath =
    lists.indexBy(existingReferences or {}, "filepath")

  local existingFiles = {}
  for _, attachment in ipairs(attachments) do
    local link, attachmentFile = attachment.link, attachment.file
    local mimetype = getMimeTypeForPath(attachmentFile.path)
    local stats = workspace.stat(attachmentFile)
    local isText = vim.startswith(mimetype, "text/")
    local isTooLarge = stats ~= nil
      and not isText
      and assetLimits.isAssetTooLarge(stats.size)
    if isTooLarge then
      notice(
        string.format(
          "Asset file %s is larger than 6Mb and will not be uploaded",
          attachmentFile.path
        )
      )
    end
    if stats and not isText and not isTooLarge then
      table.insert(existingFiles, link)
      local existingRef = existingReferencesByPath[link]
      local isStale = not existingRef
        or existingRef.source_path ~= attachmentFile.path
        or date.toEpochMs(existingRef.last_modified) < stats.mtime
      if isStale then
        async.await(files.addFile, {
          client = client,
          spaceId = spaceId,
          sourceLocalId = nodeId,
          fname = link,
          sourcePath = attachmentFile.path,
          mimetype = mimetype,
          created = stats.ctime,
          lastModified = stats.mtime,
          filePath = attachmentFile.absolutePath,
        })
      end
    end
  end

  local cleanupQuery = vim.tbl_extend("force", {}, referenceQuery)
  if #existingFiles > 0 then
    cleanupQuery.filepath = "not." .. http.inList(existingFiles)
  end
  local cleanupError =
    async.call(http.delete, client, "FileReference", cleanupQuery)
  if cleanupError then
    console.error("Could not delete old file references:", cleanupError)
  end
end

---@param plugin DiscourseGraphPlugin
---@param nodes DiscourseNodeData[]
function M.syncPublishedNodesAssets(plugin, nodes)
  local context = supabaseContext.needContext(plugin, "Cannot get context")
  local client = supabaseContext.needClient(plugin, "Cannot get client")
  for _, node in ipairs(nodes) do
    local publishedToGroups = node.frontmatter.publishedToGroups
    local isPublished = type(publishedToGroups) == "table"
      and #publishedToGroups > 0
    local err = isPublished
      and async.catch(function()
        syncNodeAssets({
          plugin = plugin,
          client = client,
          nodeId = node.nodeInstanceId,
          spaceId = context.spaceId,
          file = node.file,
        })
      end)
    if err then
      console.error(
        string.format(
          "Failed to sync published node assets for %s:",
          node.file.path
        ),
        err
      )
    end
  end
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return EmbeddedAttachment[]
function M.findEmbeddedAttachments(plugin, file)
  local byLink = {}
  local attachments = {}
  for _, link in ipairs(listEmbedLinks(file)) do
    local resolved = not byLink[link]
      and metadataCache.getFirstLinkpathDest(plugin, link, file.path)
    if resolved and workspace.isStoredInWorkspace(plugin, resolved) then
      byLink[link] = true
      table.insert(attachments, { link = link, file = resolved })
    end
  end
  return attachments
end

---@param params { plugin: DiscourseGraphPlugin, client: DGSupabaseClient, nodeId: string, spaceId: integer, file: TFile, attachments?: EmbeddedAttachment[] }
---@param callback fun(err?: DgError)
function M.syncPublishedNodeAssets(params, callback)
  async.run(function()
    syncNodeAssets(params)
  end, callback)
end

return M
