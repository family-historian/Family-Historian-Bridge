-- The only door from the discovery helpers to the disk: the project folder, existence, size,
-- a capped recursive listing and an MD5. The listing cap limits results, not work:
-- getFolderContents builds the whole recursive listing first. Read-only; every path it is given comes from a media
-- record or the project's own Media folder, never from a caller. Not exposed to scripts.

local M = {}

local function fileUtils() return require('fhFileUtils') end

-- The open project's data folder (<name>.fh_data), which holds Media: a media record's
-- relative file path is relative to it.
function M.dataFolder()
  return fhGetContextInfo("CI_PROJECT_DATA_FOLDER")
end

function M.fileExists(path)
  local ok, exists = pcall(function() return fileUtils().fileExists(path) end)
  return ok and exists == true
end

-- Size in bytes, or nil when it cannot be read.
function M.fileSize(path)
  local ok, details = pcall(function() return fileUtils().getFileFolderDetails(path, true) end)
  return ok and type(details) == "table" and tonumber(details.size) or nil
end

-- Whether item is a folder. FH's own attributes text is not relied on: lfs reports a mode
-- when it is available (extended UTF-8 names may defeat it), else fhFileUtils.folderExists.
local function isFolder(item, fhfu)
  local hasLfs, lfs = pcall(require, 'lfs')
  if hasLfs and type(lfs) == "table" then
    local ok, mode = pcall(lfs.attributes, item.path, "mode")
    if ok and mode then return mode == "directory" end
  end
  return fhfu.folderExists(item.path) == true
end

-- Every file at or below folder as {path, size, modified}, at most cap of them.
-- Returns {files, truncated, folderFound}.
function M.listFiles(folder, cap)
  local fhfu = fileUtils()
  if not fhfu.folderExists(folder) then return { files = {}, truncated = false, folderFound = false } end
  local items = fhfu.getFolderContents(folder, true, true)
  local files, truncated = {}, false
  for _, item in ipairs(items or {}) do
    if not isFolder(item, fhfu) then
      if #files >= cap then truncated = true break end
      files[#files + 1] = { path = item.path, size = tonumber(item.size), modified = item.modified }
    end
  end
  return { files = files, truncated = truncated, folderFound = true }
end

-- Hex MD5 of the file's bytes, or nil and a reason when the md5 library is unavailable or
-- the file cannot be read.
function M.md5(path)
  local hasMd5, md5 = pcall(require, 'md5')
  if not hasMd5 or type(md5) ~= "table" then return nil, "the md5 library is not available" end
  local ok, digest = pcall(function()
    local handle = assert(io.open(path, "rb"))
    local data = handle:read("*a")
    handle:close()
    return md5.sumhexa(data)
  end)
  if not ok then return nil, "file could not be read" end
  return digest
end

return M
