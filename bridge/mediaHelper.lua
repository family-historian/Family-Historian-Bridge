-- fhBridge.findMedia, linkMedia, auditMedia, hashMediaFiles and findMediaByContent: finding
-- existing media records and checking their files, so media is reused, not duplicated.
-- The file system is only reached through mediaFileSystem, never by a caller-supplied path.

local util = require('discoveryUtil')
local familyHelper = require('familyHelper')
local mediaFileSystem = require('mediaFileSystem')

local M = {}

local function isUrl(path) return path:match("^%a[%w+.-]*://") ~= nil end
local function isAbsolute(path) return path:match("^%a:[\\/]") ~= nil or path:match("^[\\/][\\/]") ~= nil end

local MAX_SCAN_FILES = 20000
local IGNORED_FILE_NAMES = { ["thumbs.db"] = true, ["desktop.ini"] = true }

-- The path as FH stores it made absolute: relative paths are relative to the project data folder.
local function fullPath(path)
  return isAbsolute(path) and path or (mediaFileSystem.dataFolder() .. "\\" .. path)
end

-- Case-insensitive, one slash style: the key two spellings of one file share.
local function pathKey(path)
  return (path:lower():gsub("/", "\\"))
end

-- Whether the file lies inside <data folder>\\Media with no .. segment. Only such files are
-- sized or hashed; any other stored path is only ever tested for existence.
local function underMedia(full)
  local base = pathKey(mediaFileSystem.dataFolder()) .. "\\media\\"
  local key = pathKey(full)
  return key:sub(1, #base) == base and not ("\\" .. key .. "\\"):find("\\..\\", 1, true)
end

-- "url" for web addresses, "none" for an empty path, else "present"/"missing" for the file
-- as FH stores it.
local function fileStatus(path)
  if path == "" then return "none" end
  if isUrl(path) then return "url" end
  return mediaFileSystem.fileExists(fullPath(path)) and "present" or "missing"
end

-- A media record's FILE items, each {path, title}.
local function filesOf(obje)
  local files = {}
  local child = fhNewItemPtr()
  child:MoveToFirstChildItem(obje)
  while child:IsNotNull() do
    if fhGetTag(child) == "FILE" then
      files[#files + 1] = { path = fhGetValueAsText(child), title = util.childText(child, "TITL") }
    end
    child:MoveNext()
  end
  return files
end

-- What links to obje: {owner, fact, via} per link, via being record/fact/citation/source.
-- Links owned by hidden records are not listed; their number is returned second.
local function linksTo(obje)
  local links, hidden = {}, 0
  for _, linkItem in ipairs(fhGetRecordLinks(obje)) do
    if fhGetTag(linkItem) == "OBJE" then
      local owner = fhNewItemPtr()
      owner:MoveToRecordItem(linkItem)
      if not familyHelper.recordVisible(owner) then
        hidden = hidden + 1
      else
        local ancestors = util.ancestorTags(linkItem, owner)
        local via = "record"
        if fhGetTag(owner) == "SOUR" and #ancestors == 0 then via = "source"
        else
          for _, tag in ipairs(ancestors) do if tag == "SOUR" then via = "citation" end end
          if via == "record" and #ancestors > 0 then via = "fact" end
        end
        links[#links + 1] = {
          owner = { tag = fhGetTag(owner), qualifiedId = fhGetQualifiedRecordId(owner), text = fhGetDisplayText(owner) },
          fact = ancestors[#ancestors],
          via = via,
        }
      end
    end
  end
  return links, hidden
end

-- findMedia(query, options)
-- query: nil lists every media record; else a literal phrase (>= 3 characters) matched
-- case-insensitively, and with letters and digits only, against each file's path and title and
-- the record's title.
-- options: {limit = 30 (1..100), offset = 0, checkFiles = false}; checkFiles adds fileStatus
-- ("present", "missing" or "url") to every file, and size in bytes to a present one.
-- Returns {matches, totalMatches, offset, hasMore, omitted}; each match is {qualifiedId, title,
-- files = {{path, title, fileStatus?}}, linkedTo = {{owner, fact, via}}}. A record linked only
-- from hidden people is left out and counted in omitted.
function M.findMedia(query, options)
  options = util.requireOptionsTable("findMedia", options, "{limit = 30, offset = 0, checkFiles = true}", { "limit", "offset", "checkFiles" })
  local limit = util.integerOption("findMedia", options, "limit", util.DEFAULT_LIMIT, 1, util.MAX_LIMIT)
  local offset = util.integerOption("findMedia", options, "offset", 0, 0)
  local matches = query ~= nil and util.matcherFor(util.validatedQuery("findMedia", query)) or nil

  local hits, omitted = {}, 0
  util.eachRecord("OBJE", function(obje)
    local title = fhGetDisplayText(obje)
    local files = filesOf(obje)
    if matches then
      local found = matches(title)
      for _, file in ipairs(files) do
        if matches(file.path) or (file.title and matches(file.title)) then found = true end
      end
      if not found then return end
    end
    local linkedTo, hidden = linksTo(obje)
    if hidden > 0 and #linkedTo == 0 then
      omitted = omitted + 1
      return
    end
    if options.checkFiles then
      for _, file in ipairs(files) do
        file.fileStatus = fileStatus(file.path)
        if file.fileStatus == "present" and underMedia(fullPath(file.path)) then
          file.size = mediaFileSystem.fileSize(fullPath(file.path))
        end
      end
    end
    hits[#hits + 1] = { qualifiedId = fhGetQualifiedRecordId(obje), title = title, files = files, linkedTo = linkedTo }
  end)
  local result = util.page(hits, limit, offset)
  result.omitted = omitted
  return result
end

-- Target and media checks shared by validateLinkMedia and linkMedia: returns the media
-- pointer and the item to link from, raising before anything is written.
local function checkedLinkArguments(callerName, ptrTarget, mediaId)
  local problem = familyHelper.pointerProblem(ptrTarget)
  if problem then
    error(callerName .. ": ptrTarget must point to a person, family, source, fact or citation" .. problem, 0)
  end
  if type(mediaId) ~= "string" then
    error(callerName .. ": mediaId must be a qualified media id such as \"O12\"", 0)
  end
  local ok, media = pcall(familyHelper.resolvePointer, mediaId)
  if not ok then error(callerName .. ": " .. tostring(media), 0) end
  if fhGetTag(media) ~= "OBJE" then
    error(callerName .. ": " .. mediaId .. " is not a media record", 0)
  end
  local owner = fhNewItemPtr()
  owner:MoveToRecordItem(ptrTarget)
  local ownerTag = fhGetTag(owner)
  if ownerTag ~= "INDI" and ownerTag ~= "FAM" and ownerTag ~= "SOUR" then
    error(callerName .. ": ptrTarget must be, or sit inside, an Individual, Family or Source record", 0)
  end
  if not familyHelper.recordVisible(owner) then
    error(callerName .. ": that record is hidden by the Session's Visibility settings.", 0)
  end
  local linkedTo, hidden = linksTo(media)
  if hidden > 0 and #linkedTo == 0 then error(callerName .. ": no media record " .. mediaId, 0) end
  return media
end

local function alreadyLinked(ptrTarget, media)
  local child = fhNewItemPtr()
  child:MoveToFirstChildItem(ptrTarget)
  while child:IsNotNull() do
    if fhGetTag(child) == "OBJE" then
      local linked = fhGetValueAsLink(child)
      if linked and linked:IsNotNull() and linked:IsSame(media) then return true end
    end
    child:MoveNext()
  end
  return false
end

-- The validation half of linkMedia, untracked: every refusal happens here, before a write.
function M.validateLinkMedia(ptrTarget, mediaId)
  checkedLinkArguments("linkMedia", ptrTarget, mediaId)
end

-- linkMedia(ptrTarget, mediaId)
-- Links an existing media record to a person, family, source, fact or citation. Never creates
-- a media record or touches a file; an existing link is a reported no-op.
-- Returns {linked, alreadyLinked, media = qualified id}.
function M.linkMedia(ptrTarget, mediaId)
  local media = checkedLinkArguments("linkMedia", ptrTarget, mediaId)
  if alreadyLinked(ptrTarget, media) then
    return { linked = false, alreadyLinked = true, media = mediaId }
  end
  local item = fhCreateItem("OBJE", ptrTarget)
  familyHelper.checkCreated(item, "linkMedia: FH would not create the media link")
  familyHelper.checkWrite(fhSetValueAsLink(item, media), "linkMedia: FH would not set the media link")
  return { linked = true, alreadyLinked = false, media = mediaId }
end

local function stemOf(name) return (name:gsub("%.[^.\\/]*$", "")) end
local function baseName(path) return path:match("([^\\/]*)$") end

-- auditMedia(options)
-- options: {limit = 30 (1..100), offset = 0, maxFiles = 20000 (1..20000)}; limit and offset
-- page both lists.
-- Returns {summary, missing, unreferenced}. missing is a findMedia-style page of visible
-- media records none of whose local files exist. unreferenced is a page of {path, folder,
-- name, size, modified, looksLikeRecord} for files under <data folder>\\Media that no
-- media record points at (case and slash style ignored; Thumbs.db, desktop.ini and dot-files
-- ignored); looksLikeRecord names a missing record with the same file name or title stem.
-- summary: {mediaRecords, missing, unreferenced, urlOrOther, omittedRecords, scanned,
-- truncated, mediaFolderFound}. Media with URL or no local path is counted in urlOrOther,
-- never missing; a missing record linked only from hidden people is left out and counted in
-- omittedRecords.
function M.auditMedia(options)
  options = util.requireOptionsTable("auditMedia", options, "{limit = 30, offset = 0, maxFiles = 20000}", { "limit", "offset", "maxFiles" })
  local limit = util.integerOption("auditMedia", options, "limit", util.DEFAULT_LIMIT, 1, util.MAX_LIMIT)
  local offset = util.integerOption("auditMedia", options, "offset", 0, 0)
  local maxFiles = util.integerOption("auditMedia", options, "maxFiles", MAX_SCAN_FILES, 1, MAX_SCAN_FILES)

  local referenced = {}
  local missing, summary = {}, { mediaRecords = 0, urlOrOther = 0, omittedRecords = 0 }
  util.eachRecord("OBJE", function(obje)
    summary.mediaRecords = summary.mediaRecords + 1
    local files = filesOf(obje)
    local localFiles, anyPresent = {}, false
    for _, file in ipairs(files) do
      if not isUrl(file.path) and file.path ~= "" then
        localFiles[#localFiles + 1] = file
        referenced[pathKey(fullPath(file.path))] = true
        if mediaFileSystem.fileExists(fullPath(file.path)) then anyPresent = true end
      end
    end
    if #localFiles == 0 then
      summary.urlOrOther = summary.urlOrOther + 1
    elseif not anyPresent then
      local linkedTo, hidden = linksTo(obje)
      if hidden > 0 and #linkedTo == 0 then
        summary.omittedRecords = summary.omittedRecords + 1
      else
        missing[#missing + 1] = { qualifiedId = fhGetQualifiedRecordId(obje), title = fhGetDisplayText(obje), files = files, linkedTo = linkedTo }
      end
    end
  end)
  summary.missing = #missing

  local dataFolder = mediaFileSystem.dataFolder()
  local scan = mediaFileSystem.listFiles(dataFolder .. "\\Media", maxFiles)
  summary.scanned, summary.truncated, summary.mediaFolderFound = #scan.files, scan.truncated, scan.folderFound

  local hintsByStem = {}
  for _, record in ipairs(missing) do
    hintsByStem[util.normalised(stemOf(baseName(record.files[1] and record.files[1].path or "")))] = record.qualifiedId
    for _, file in ipairs(record.files) do hintsByStem[util.normalised(stemOf(baseName(file.path)))] = record.qualifiedId end
  end
  local unreferenced = {}
  for _, file in ipairs(scan.files) do
    local name = baseName(file.path)
    if not IGNORED_FILE_NAMES[name:lower()] and name:sub(1, 1) ~= "." and not referenced[pathKey(file.path)] then
      local relative = file.path
      if pathKey(relative):sub(1, #dataFolder + 1) == pathKey(dataFolder) .. "\\" then
        relative = relative:sub(#dataFolder + 2)
      end
      local stemKey = util.normalised(stemOf(name))
      unreferenced[#unreferenced + 1] = {
        path = relative,
        folder = relative:match("^(.*)[\\/][^\\/]*$") or "",
        name = name,
        size = file.size,
        modified = file.modified,
        looksLikeRecord = stemKey ~= "" and hintsByStem[stemKey] or nil,
      }
    end
  end
  summary.unreferenced = #unreferenced

  return { summary = summary, missing = util.page(missing, limit, offset), unreferenced = util.page(unreferenced, limit, offset) }
end

local MAX_HASH_BYTES = 25 * 1024 * 1024
local MAX_HASH_FILES = 20
local MAX_CANDIDATE_HASHES = 50

-- True when media records use the file and every one of them is linked only from hidden people.
local function referencedOnlyByHiddenMedia(full)
  local key, referenced, visible = pathKey(full), false, false
  util.eachRecord("OBJE", function(obje)
    for _, file in ipairs(filesOf(obje)) do
      if file.path ~= "" and not isUrl(file.path) and pathKey(fullPath(file.path)) == key then
        referenced = true
        local linkedTo, hidden = linksTo(obje)
        if not (hidden > 0 and #linkedTo == 0) then visible = true end
      end
    end
  end)
  return referenced and not visible
end

-- The files a ref names, each {path, full, record}: a media record id (its local files, for
-- a record visible to this Session) or a path under <data folder>\\Media exactly as
-- auditMedia returned it. Anything else, including any path with .. or an absolute path, raises.
local function resolveRef(callerName, ref)
  if type(ref) ~= "string" or ref == "" then
    error(callerName .. ": each ref must be a media id such as \"O12\" or a Media\\... path from auditMedia", 0)
  end
  if ref:match("^O%d+$") then
    local obje = fhNewItemPtr()
    obje:MoveToRecordById("OBJE", tonumber(ref:sub(2)))
    if obje:IsNull() then error(callerName .. ": no media record " .. ref, 0) end
    local linkedTo, hidden = linksTo(obje)
    if hidden > 0 and #linkedTo == 0 then error(callerName .. ": no media record " .. ref, 0) end
    local files = {}
    for _, file in ipairs(filesOf(obje)) do
      if not isUrl(file.path) and file.path ~= "" then
        files[#files + 1] = { path = file.path, full = fullPath(file.path), record = ref }
      end
    end
    return files
  end
  local normalisedRef = ref:gsub("/", "\\")
  if isAbsolute(normalisedRef) or ("\\" .. normalisedRef .. "\\"):find("\\..\\", 1, true) or normalisedRef:lower():sub(1, 6) ~= "media\\" then
    error(callerName .. ": '" .. ref .. "' is not a path under the project's Media folder as auditMedia returns it", 0)
  end
  local full = mediaFileSystem.dataFolder() .. "\\" .. normalisedRef
  if not mediaFileSystem.fileExists(full) then error(callerName .. ": no file at " .. ref, 0) end
  if referencedOnlyByHiddenMedia(full) then error(callerName .. ": no file at " .. ref, 0) end
  return { { path = normalisedRef, full = full } }
end

-- {path, size, md5} for one resolved file, or {path, skipped = reason} when it lies outside
-- the Media folder, is too big, or cannot be read.
local function hashed(file)
  if not underMedia(file.full) then return { path = file.path, skipped = "file is outside the Media folder" } end
  if not mediaFileSystem.fileExists(file.full) then return { path = file.path, skipped = "file is missing" } end
  local size = mediaFileSystem.fileSize(file.full)
  if not size then return { path = file.path, skipped = "file size could not be read" } end
  if size > MAX_HASH_BYTES then return { path = file.path, size = size, skipped = "over 25 MB" } end
  local digest, reason = mediaFileSystem.md5(file.full)
  if not digest then return { path = file.path, size = size, skipped = reason or "file could not be read" } end
  return { path = file.path, size = size, md5 = digest }
end

-- hashMediaFiles(refs)
-- refs: up to 20 media record ids ("O12") or Media\... paths as auditMedia returned them; never
-- a free-form path. Returns {files = {{ref, path, size, md5} | {ref, path, size, skipped}}};
-- a file over 25 MB or unreadable is skipped, not an error.
function M.hashMediaFiles(refs)
  if type(refs) ~= "table" or #refs == 0 or #refs > MAX_HASH_FILES then
    error("hashMediaFiles: refs must be a list of 1 to " .. MAX_HASH_FILES .. " media ids or Media paths", 0)
  end
  local results = {}
  for _, ref in ipairs(refs) do
    for _, file in ipairs(resolveRef("hashMediaFiles", ref)) do
      if #results >= MAX_HASH_FILES then error("hashMediaFiles: the refs name more than " .. MAX_HASH_FILES .. " files", 0) end
      local result = hashed(file)
      result.ref = ref
      results[#results + 1] = result
    end
  end
  return { files = results }
end

-- findMediaByContent(ref)
-- ref: a media id or Media\... path (as hashMediaFiles). Finds every other file in the project
-- with identical content: files of visible media records and unreferenced files under the
-- Media folder. Only candidates of the same size are hashed, at most 50.
-- Returns {source = {{path, size, md5|skipped}}, matches = {{path, md5, kind = "record" |
-- "unreferenced", record}}, hashed, candidatesSkipped, truncated, mediaFolderFound}; truncated
-- = the Media folder scan hit maxFiles, so unreferenced duplicates past it were not checked.
function M.findMediaByContent(ref, options)
  options = util.requireOptionsTable("findMediaByContent", options, "{maxFiles = 20000}", { "maxFiles" })
  local maxFiles = util.integerOption("findMediaByContent", options, "maxFiles", MAX_SCAN_FILES, 1, MAX_SCAN_FILES)
  local sources = {}
  local digests, sourceKeys, sizes = {}, {}, {}
  for _, file in ipairs(resolveRef("findMediaByContent", ref)) do
    local result = hashed(file)
    sources[#sources + 1] = result
    sourceKeys[pathKey(file.full)] = true
    if result.md5 then digests[result.md5] = true; sizes[result.size] = true end
  end
  local response = { source = sources, matches = {}, hashed = 0, candidatesSkipped = 0, truncated = false, mediaFolderFound = true }
  if next(digests) == nil then return response end

  local candidates, referenced = {}, {}
  util.eachRecord("OBJE", function(obje)
    local linkedTo, hidden = linksTo(obje)
    local visible = not (hidden > 0 and #linkedTo == 0)
    for _, file in ipairs(filesOf(obje)) do
      if not isUrl(file.path) and file.path ~= "" then
        local full = fullPath(file.path)
        referenced[pathKey(full)] = true
        if visible and mediaFileSystem.fileExists(full) then
          candidates[#candidates + 1] = { path = file.path, full = full, record = fhGetQualifiedRecordId(obje), kind = "record" }
        end
      end
    end
  end)
  local scan = mediaFileSystem.listFiles(mediaFileSystem.dataFolder() .. "\\Media", maxFiles)
  response.truncated, response.mediaFolderFound = scan.truncated, scan.folderFound
  local dataFolder = mediaFileSystem.dataFolder()
  for _, file in ipairs(scan.files) do
    if not referenced[pathKey(file.path)] then
      local relative = file.path
      if pathKey(relative):sub(1, #dataFolder + 1) == pathKey(dataFolder) .. "\\" then relative = relative:sub(#dataFolder + 2) end
      candidates[#candidates + 1] = { path = relative, full = file.path, kind = "unreferenced" }
    end
  end

  local seenCandidates = {}
  for _, candidate in ipairs(candidates) do
    local key = pathKey(candidate.full)
    local size = not sourceKeys[key] and not seenCandidates[key] and underMedia(candidate.full) and mediaFileSystem.fileSize(candidate.full)
    seenCandidates[key] = true
    if size and sizes[size] then
      if response.hashed >= MAX_CANDIDATE_HASHES then
        response.candidatesSkipped = response.candidatesSkipped + 1
      else
        response.hashed = response.hashed + 1
        local digest = mediaFileSystem.md5(candidate.full)
        if digest and digests[digest] then
          response.matches[#response.matches + 1] = { path = candidate.path, md5 = digest, kind = candidate.kind, record = candidate.record }
        end
      end
    end
  end
  return response
end

return M
