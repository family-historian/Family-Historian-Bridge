-- Standalone tests for mediaFileSystem.lua. Run: lua bridge/tests/mediaFileSystem.test.lua
-- Fakes fhFileUtils, md5 and fhGetContextInfo; real-disk behaviour is verified live.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'

local t = require('testHelpers').new()
local check = t.check

fhGetContextInfo = function(key)
  assert(key == "CI_PROJECT_DATA_FOLDER")
  return "C:\\Users\\x\\Family Historian Projects\\Sample\\Sample.fh_data"
end

local existing = { ["c:\\p\\a.jpg"] = true }
local folderItems
package.loaded.fhFileUtils = {
  fileExists = function(path) return existing[path:lower()] == true end,
  folderExists = function(path) return path == "C:\\p\\Media" or path == "C:\\p\\Media\\sub" end,
  getFolderContents = function(path, recurse, extend)
    assert(recurse == true and extend == true)
    return folderItems
  end,
  getFileFolderDetails = function(path) return { path = path, size = "1234" } end,
}
package.loaded.md5 = { sumhexa = function(data) return "md5:" .. #data end }

local fs = require('mediaFileSystem')

check(fs.dataFolder() == "C:\\Users\\x\\Family Historian Projects\\Sample\\Sample.fh_data", "the media base is the project data folder")
check(fs.fileExists("C:\\P\\A.JPG") == true and fs.fileExists("C:\\p\\b.jpg") == false, "fileExists defers to fhFileUtils")
check(fs.fileSize("C:\\p\\a.jpg") == 1234, "fileSize returns a number")

folderItems = {
  { path = "C:\\p\\Media\\sub", size = 999, attributes = "whatever FH says" },
  { path = "C:\\p\\Media\\one.jpg", size = 5, modified = "2020-01-01", attributes = "A" },
  { path = "C:\\p\\Media\\sub\\two.jpg", size = 6, modified = "2020-01-02", attributes = "A" },
  { path = "C:\\p\\Media\\three.jpg", size = 7, modified = "2020-01-03", attributes = "A" },
}
local listing = fs.listFiles("C:\\p\\Media", 10)
check(#listing.files == 3 and listing.folderFound == true and listing.truncated == false, "listFiles returns files only, not folders")
check(listing.files[1].path == "C:\\p\\Media\\one.jpg" and listing.files[1].size == 5 and listing.files[1].modified == "2020-01-01", "a file carries path, size and modified")
local capped = fs.listFiles("C:\\p\\Media", 2)
check(#capped.files == 2 and capped.truncated == true, "listFiles stops at the cap and reports truncation")
local gone = fs.listFiles("C:\\nowhere", 5)
check(#gone.files == 0 and gone.folderFound == false, "a missing folder is reported, not an error")

-- with lfs available, its mode decides, ahead of any guess about FH's attributes text
package.loaded.lfs = { attributes = function(path, name)
  assert(name == "mode")
  return path == "C:\\p\\Media\\sub" and "directory" or "file"
end }
local withLfs = fs.listFiles("C:\\p\\Media", 10)
check(#withLfs.files == 3 and withLfs.files[1].path == "C:\\p\\Media\\one.jpg", "lfs.attributes mode identifies folders when lfs is available")
package.loaded.lfs = nil

local tmp = os.tmpname()
local handle = io.open(tmp, "wb") handle:write("hello") handle:close()
check(fs.md5(tmp) == "md5:5", "md5 reads the file's bytes and hashes them with the md5 library")
local noDigest, why = fs.md5("/no/such/file")
check(noDigest == nil and why == "file could not be read", "an unreadable file gives nil and a reason, not an error")
local realMd5 = package.loaded.md5
package.loaded.md5 = nil
package.preload.md5 = function() error("module 'md5' not found") end
local noLib, noLibWhy = fs.md5(tmp)
check(noLib == nil and noLibWhy == "the md5 library is not available", "a missing md5 library is reported as that")
package.preload.md5 = nil
package.loaded.md5 = realMd5

os.remove(tmp)

t.report()
