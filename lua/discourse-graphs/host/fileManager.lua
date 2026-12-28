local config = require("discourse-graphs.config")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local json = require("discourse-graphs.lib.json")
local pluginModule = require("discourse-graphs.plugin")
local jsString = require("discourse-graphs.lib.jsString")
local maskNonProse = require("discourse-graphs.lib.maskNonProse").maskNonProse
local metadataCache = require("discourse-graphs.host.metadataCache")
local notice = require("discourse-graphs.lib.notice").notice
local normalizeNfc = require("discourse-graphs.lib.unicode").normalizeNfc
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local MARKDOWN_EXTENSION = "md"
local WIKILINK = "()!?%[%[([^\n]-)%]%]()"
local WHOLE_WIKILINK = "^(!?%[%[)(.*)(%]%])$"
local MARKDOWN_LINK = "()!?%b[](%b())()"
local WHOLE_MARKDOWN_LINK = "^(!?%[)(.-)(%]%(%s*)(.-)(%s*%))$"
local URL_SCHEME = "^%a[%w+.-]*:"
local ENCODED_CHARS = "[\\%z\8\11\12\14-\31 ]"
local RESERVED_CHARS = ";/?:@&=+$,#"
local COMBINING_MARK = "[\204\205][\128-\191]"
local UPDATE_CHOICES = "&Always update\nJust &once\n&Do not update"
local ALWAYS_UPDATE = 1
local JUST_ONCE = 2
local NO_DEFAULT_CHOICE = 0

---@class LinkReference
---@field link string
---@field original string
---@field from? integer
---@field to? integer

---@class ResolvedReference
---@field sourceFile TFile
---@field reference LinkReference
---@field resolvedFile TFile
---@field resolvedPaths string[]

---@class LinkChange
---@field reference LinkReference
---@field text string

local makeContext = function(plugin)
  local options = config.get()
  return {
    index = metadataCache.makeLinkIndex(plugin),
    useMarkdownLinks = options.useMarkdownLinks,
    newLinkFormat = options.newLinkFormat,
    alwaysUpdateLinks = plugin.settings.alwaysUpdateLinks == true,
  }
end

local splitSubpath = function(link)
  local path, subpath = link:match("^([^#]*)(#.*)$")
  return path or link, subpath or ""
end

local toRelativePath = function(path, sourcePath)
  local folder = workspace.getParentPath(sourcePath)
  local climb = ""
  while folder ~= "" and not vim.startswith(path, folder .. "/") do
    climb = "../" .. climb
    folder = workspace.getParentPath(folder)
  end
  return climb .. (folder == "" and path or path:sub(#folder + 2))
end

local toLinktext = function(context, file, sourcePath, omitMdExtension)
  local isShortened = omitMdExtension and file.extension == MARKDOWN_EXTENSION
  local path = isShortened and file.path:sub(1, -#MARKDOWN_EXTENSION - 2)
    or file.path
  if context.newLinkFormat == "absolute" then
    return path
  end
  if context.newLinkFormat == "relative" or not omitMdExtension then
    return toRelativePath(path, sourcePath)
  end
  local name = isShortened and file.basename or file.name
  local destinations = metadataCache.getLinkpathDest(
    context.index,
    (splitSubpath(name)),
    sourcePath
  )
  local isUnique = #destinations == 1 and destinations[1].path == file.path
  return isUnique and name or path
end

local encodeLinkDestination = function(path)
  return (
    path:gsub(ENCODED_CHARS, function(char)
      return string.format("%%%02X", char:byte())
    end)
  )
end

local decodeLinkDestination = function(destination)
  return (
    destination:gsub("%%(%x%x)", function(hex)
      local char = string.char(tonumber(hex, 16))
      return not RESERVED_CHARS:find(char, 1, true) and char or nil
    end)
  )
end

local toLinkHref = function(link)
  local spaced = link:gsub("\194\160", " "):gsub("\226\128\175", " ")
  return normalizeNfc(jsString.trim(spaced))
end

local readWikilink = function(inner)
  local target = jsString.trim(inner:match("^([^|]+)|") or inner)
  return toLinkHref((target:gsub("\\$", "")))
end

local readMarkdownDestination = function(inner)
  local angled = inner:match("^%s*<([^>]*)>")
  local destination = angled or inner:match('^%s*([^%s"]+)')
  if not destination or destination:match(URL_SCHEME) then
    return nil
  end
  return toLinkHref(decodeLinkDestination(destination))
end

---@param content string
---@return LinkReference[]
local listBodyReferences = function(content)
  local lines = vim.split(content, "\n", { plain = true })
  local prose = table.concat(maskNonProse(lines), "\n")
  local references = {}
  local add = function(from, to, link)
    if link and link ~= "" then
      table.insert(references, {
        link = link,
        original = content:sub(from, to - 1),
        from = from,
        to = to - 1,
      })
    end
  end

  for from, inner, to in prose:gmatch(WIKILINK) do
    add(from, to, readWikilink(inner))
  end
  local withoutWikilinks = prose:gsub("%[%[[^\n]-%]%]", function(link)
    return string.rep(" ", #link)
  end)
  for from, inner, to in withoutWikilinks:gmatch(MARKDOWN_LINK) do
    add(from, to, readMarkdownDestination(inner:sub(2, -2)))
  end
  return references
end

local readWholeReference = function(value)
  if type(value) ~= "string" then
    return nil
  end
  local link
  if value:match("^%[%[.*%]%]$") then
    link = readWikilink(value:sub(3, -3))
  elseif value:match("^%[.-%]%(.*%)$") then
    local _, _, _, inner = value:match(WHOLE_MARKDOWN_LINK)
    link = inner and readMarkdownDestination(inner)
  end
  if not link or link == "" then
    return nil
  end
  return { link = link, original = value }
end

local eachFrontmatterString
eachFrontmatterString = function(value, visit)
  local keys = json.isObject(value) and json.keys(value) or vim.tbl_keys(value)
  for _, key in ipairs(keys) do
    if type(value[key]) == "table" then
      eachFrontmatterString(value[key], visit)
    else
      visit(value, key)
    end
  end
end

---@param content string
---@return LinkReference[]
local listFrontmatterReferences = function(content)
  local frontmatter = frontmatterUtils.readFrontmatter(content)
  local references = {}
  eachFrontmatterString(frontmatter or {}, function(owner, key)
    table.insert(references, readWholeReference(owner[key]))
  end)
  return references
end

local makeMentionTest = function(names)
  local needles = vim.tbl_map(jsString.toLowerCase, names)
  return function(content)
    local decoded = decodeLinkDestination(content)
    local text = jsString.toLowerCase(
      decoded:find(COMBINING_MARK) and normalizeNfc(decoded) or decoded
    )
    for _, needle in ipairs(needles) do
      if text:find(needle, 1, true) then
        return true
      end
    end
    return false
  end
end

---@param context table
---@param file TFile
---@param renamed TFile
---@return ResolvedReference[]
local collectResolvedReferences = function(context, file, renamed)
  local mentionsEither = makeMentionTest({ file.basename, renamed.basename })
  local collected = {}
  for _, sourceFile in pairs(context.index.filesByPath) do
    local content = sourceFile.extension == MARKDOWN_EXTENSION
      and workspace.read(sourceFile)
    local mayChange = content
      and (sourceFile.path == file.path or mentionsEither(content))
    local references = mayChange
        and vim.list_extend(
          listFrontmatterReferences(content),
          listBodyReferences(content)
        )
      or {}
    for _, reference in ipairs(references) do
      local linkpath = splitSubpath(reference.link)
      local destinations = linkpath ~= ""
          and metadataCache.getLinkpathDest(
            context.index,
            linkpath,
            sourceFile.path
          )
        or {}
      if #destinations > 0 then
        table.insert(collected, {
          sourceFile = sourceFile,
          reference = reference,
          resolvedFile = destinations[1],
          resolvedPaths = vim.tbl_map(function(destination)
            return destination.path
          end, destinations),
        })
      end
    end
  end
  return collected
end

local getName = function(path)
  return path:match("[^/]*$")
end

local dropMarkdownExtension = function(path)
  local isMarkdown = path:lower():match("[^/]%." .. MARKDOWN_EXTENSION .. "$")
  return isMarkdown and path:sub(1, -#MARKDOWN_EXTENSION - 2) or path
end

local dropExtension = function(path)
  local name = getName(path)
  return name:match("^(.+)%.[^.]+$") or name
end

local rewriteWikilink = function(reference, newLink)
  local opening, inner, closing = reference.original:match(WHOLE_WIKILINK)
  local target, alias = inner:match("^(.-)|(.*)$")
  if not alias or alias == "" then
    return opening .. newLink .. closing
  end
  local newPath = splitSubpath(newLink)
  local isPathName = target:find("/", 1, true)
    and newPath ~= ""
    and dropExtension(target) == jsString.trim(alias)
  local separator = reference.original:find("\\|", 1, true) and "\\|" or "|"
  return opening
    .. newLink
    .. separator
    .. (isPathName and dropExtension(newPath) or alias)
    .. closing
end

local rewriteLabel = function(label, oldPath, newPath)
  local text = jsString.trim((label:gsub("\194\160", " ")))
  if newPath == "" then
    return label
  end
  if text == dropMarkdownExtension(getName(oldPath)) then
    return dropMarkdownExtension(getName(newPath))
  end
  if text:find("/", 1, true) and text == dropMarkdownExtension(oldPath) then
    return dropMarkdownExtension(newPath)
  end
  return label
end

local rewriteMarkdownLink = function(reference, newLink)
  local opening, label, middle, inner, closing =
    reference.original:match(WHOLE_MARKDOWN_LINK)
  local isAngled = vim.startswith(inner, "<")
  local title = inner:match(isAngled and "^<[^>]*>(.*)$" or '^[^%s"]+(.*)$')
  local destination = isAngled and "<" .. newLink .. ">"
    or encodeLinkDestination(newLink)
  local newLabel =
    rewriteLabel(label, (splitSubpath(reference.link)), (splitSubpath(newLink)))
  return opening .. newLabel .. middle .. destination .. title .. closing
end

---@param context table
---@param resolved ResolvedReference
---@param sourceFile TFile
---@param resolvedFile TFile
---@return LinkChange?
local makeLinkChange = function(context, resolved, sourceFile, resolvedFile)
  local reference = resolved.reference
  local linkpath, subpath = splitSubpath(reference.link)
  local destinations =
    metadataCache.getLinkpathDest(context.index, linkpath, sourceFile.path)
  local paths = vim.tbl_map(function(destination)
    return destination.path
  end, destinations)
  if #paths > 0 and vim.deep_equal(paths, resolved.resolvedPaths) then
    return nil
  end

  local isWikilink = reference.original:match(WHOLE_WIKILINK) ~= nil
  local newLink = toLinktext(context, resolvedFile, sourceFile.path, isWikilink)
    .. subpath
  if newLink == reference.link then
    return nil
  end
  local rewrite = isWikilink and rewriteWikilink or rewriteMarkdownLink
  return { reference = reference, text = rewrite(reference, newLink) }
end

local applyBodyChanges = function(content, changes)
  local inBody = vim.tbl_filter(function(change)
    return change.reference.from ~= nil
  end, changes)
  table.sort(inBody, function(left, right)
    return left.reference.from > right.reference.from
  end)
  for _, change in ipairs(inBody) do
    local reference = change.reference
    if content:sub(reference.from, reference.to) == reference.original then
      content = content:sub(1, reference.from - 1)
        .. change.text
        .. content:sub(reference.to + 1)
    end
  end
  return content
end

local applyFrontmatterChanges = function(content, changes)
  local textByOriginal = {}
  for _, change in ipairs(changes) do
    if not change.reference.from then
      textByOriginal[change.reference.original] = change.text
    end
  end
  if next(textByOriginal) == nil then
    return content
  end
  return frontmatterUtils.applyFrontMatter(content, function(frontmatter)
    eachFrontmatterString(frontmatter, function(owner, key)
      owner[key] = textByOriginal[owner[key]] or owner[key]
    end)
  end)
end

local countWith = function(count, noun)
  return string.format("%d %s%s", count, noun, count == 1 and "" or "s")
end

local askToUpdateLinks = function(plugin, affected)
  local choice = vim.fn.confirm(
    table.concat({
      "Update links",
      "Do you want to update internal links that link to this file?",
      string.format("This will affect %s.", affected),
    }, "\n"),
    UPDATE_CHOICES,
    NO_DEFAULT_CHOICE
  )
  if choice == ALWAYS_UPDATE then
    pluginModule.saveSettings(plugin, function(settings)
      settings.alwaysUpdateLinks = true
    end)
  end
  return choice == ALWAYS_UPDATE or choice == JUST_ONCE
end

local updateLinks = function(plugin, resolvedReferences, file, renamed)
  local context = makeContext(plugin)
  local followRename = function(one)
    return one.path == file.path and renamed or one
  end
  local updates, linkCount = {}, 0
  for _, resolved in ipairs(resolvedReferences) do
    local sourceFile = followRename(resolved.sourceFile)
    local resolvedFile = followRename(resolved.resolvedFile)
    local change = makeLinkChange(context, resolved, sourceFile, resolvedFile)
    if change then
      local path = sourceFile.path
      updates[path] = updates[path] or { file = sourceFile, changes = {} }
      table.insert(updates[path].changes, change)
      linkCount = linkCount + 1
    end
  end
  if linkCount == 0 then
    return nil
  end

  local links = countWith(linkCount, "link")
  local files = countWith(vim.tbl_count(updates), "file")
  local affected = string.format("%s in %s", links, files)
  if
    not context.alwaysUpdateLinks and not askToUpdateLinks(plugin, affected)
  then
    return nil
  end

  local firstError = nil
  for _, update in pairs(updates) do
    local result = workspace.process(update.file, function(content)
      return applyFrontmatterChanges(
        applyBodyChanges(content, update.changes),
        update.changes
      )
    end)
    firstError = firstError or result.error
  end
  notice(
    firstError
        and string.format(
          "Could not update every link: %s",
          errors.message(firstError)
        )
      or string.format("Updated %s.", affected)
  )
  return firstError
end

local makeMarkdownLink = function(context, file, sourcePath, options)
  local subpath = options and options.subpath or ""
  local alias = options and options.alias or ""
  local isWikilink = not context.useMarkdownLinks
  local link = toLinktext(context, file, sourcePath, isWikilink) .. subpath
  if file.path == sourcePath and subpath ~= "" then
    link = subpath
  end

  if not isWikilink then
    local isMarkdown = file.extension == MARKDOWN_EXTENSION
    local label = alias == "" and isMarkdown and file.basename or alias
    return string.format("[%s](%s)", label, encodeLinkDestination(link))
  end
  if alias == "" then
    return string.format("[[%s]]", link)
  end
  if jsString.toLowerCase(alias) == jsString.toLowerCase(link) then
    return string.format("[[%s]]", alias)
  end
  return string.format("[[%s|%s]]", link, alias)
end

---@class LinkOptions
---@field subpath? string
---@field alias? string

---@class LinkMaker
---@field useMarkdownLinks boolean
---@field fileToLinktext fun(file: TFile, sourcePath: string): string
---@field generateMarkdownLink fun(file: TFile, sourcePath: string, options?: LinkOptions): string

---@param plugin DiscourseGraphPlugin
---@return LinkMaker
function M.makeLinkMaker(plugin)
  local context = makeContext(plugin)
  return {
    useMarkdownLinks = context.useMarkdownLinks,
    fileToLinktext = function(file, sourcePath)
      return toLinktext(context, file, sourcePath, true)
    end,
    generateMarkdownLink = function(...)
      return makeMarkdownLink(context, ...)
    end,
  }
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@param sourcePath string
---@return string
function M.fileToLinktext(plugin, file, sourcePath)
  return M.makeLinkMaker(plugin).fileToLinktext(file, sourcePath)
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@param sourcePath string
---@param options? LinkOptions
---@return string
function M.generateMarkdownLink(plugin, file, sourcePath, options)
  local linkMaker = M.makeLinkMaker(plugin)
  return linkMaker.generateMarkdownLink(file, sourcePath, options)
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@param newPath string
---@return TFile?
---@return DgError?
function M.renameFile(plugin, file, newPath)
  local renamed = workspace.makeFile(plugin, newPath)
  local resolvedReferences = renamed
      and collectResolvedReferences(makeContext(plugin), file, renamed)
    or {}

  local newFile, renameError = workspace.rename(plugin, file, newPath)
  if not newFile then
    return nil, renameError
  end
  return newFile, updateLinks(plugin, resolvedReferences, file, newFile)
end

return M
