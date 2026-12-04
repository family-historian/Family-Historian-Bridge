-- Standalone tests for mediaHelper.lua. Run: lua bridge/tests/mediaHelper.test.lua
-- Fakes: the shared in-memory FH tree (fakeFhTree.lua) and mediaFileSystem (the thin wrapper
-- over the project folder, fhFileUtils and md5, verified live).

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'

local t = require('testHelpers').new()
local check, contains = t.check, t.contains
local tree = require('fakeFhTree')
tree.install()

local PROJECT = "C:\\Proj"
local disk -- path (as stored lower-case) -> { size, modified }
package.loaded.mediaFileSystem = {
  dataFolder = function() return PROJECT end,
  fileExists = function(path) return disk[path:lower()] ~= nil end,
  md5 = function(path) local f = disk[path:lower()] if f and f.md5 then return f.md5 end return nil, f and f.md5Reason end,
  fileSize = function(path) local f = disk[path:lower()] return f and f.size end,
  -- Every file at or below folder as {path, size, modified}; capped like the real scan.
  listFiles = function(folder, cap)
    local prefix = folder:lower() .. "\\"
    local files, truncated = {}, false
    local paths = {}
    for path in pairs(disk) do paths[#paths + 1] = path end
    table.sort(paths)
    for _, path in ipairs(paths) do
      if path:sub(1, #prefix) == prefix then
        if #files >= cap then truncated = true break end
        files[#files + 1] = { path = disk[path].display or path, size = disk[path].size, modified = disk[path].modified }
      end
    end
    return { files = files, truncated = truncated, folderFound = true }
  end,
}

local familyHelper = require('familyHelper')
local mediaHelper = require('mediaHelper')

local function newMedia(file, title, extra)
  local obje = tree.newRecord("OBJE", title)
  local fileItem = tree.addText(obje, "FILE", file)
  tree.addText(fileItem, "TITL", title)
  return obje
end

local function link(owner, media)
  return tree.addLink(owner, "OBJE", media)
end

local function ids(result)
  local out = {}
  for _, m in ipairs(result.matches) do out[#out + 1] = m.qualifiedId end
  return table.concat(out, ",")
end

------------------------------------------------------------------
-- Slice 3: findMedia by filename/path/title, listing all, links, file status
------------------------------------------------------------------

tree.reset()
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
disk = { ["c:\\proj\\media\\o1_the_munros.jpg"] = {} }
local munro = tree.newRecord("INDI", "Ian MUNRO")
local birt = tree.addChild(munro, "BIRT", { display = "Birth" })
local photo = newMedia("Media\\O1_The_Munros.jpg", "The Munros")
local cert = newMedia("Media\\Certs\\Birth cert 1901.pdf", "Birth certificate")
local sour = tree.newRecord("SOUR", "Parish register")
local cit = tree.addLink(birt, "SOUR", sour)
link(munro, photo)
link(cit, cert)

check(ids(mediaHelper.findMedia()) == "O1,O2", "no query lists every media record")
check(ids(mediaHelper.findMedia("the-munros")) == "O1", "a filename matches with punctuation ignored")
check(ids(mediaHelper.findMedia("certs\\birth")) == "O2", "a path fragment matches")
check(ids(mediaHelper.findMedia("birth certificate")) == "O2", "a title matches")

local r = mediaHelper.findMedia("munros")
check(r.matches[1].files[1].path == "Media\\O1_The_Munros.jpg" and r.matches[1].title == "The Munros", "a match carries its files and title")
check(r.matches[1].linkedTo[1].owner.qualifiedId == "I1" and r.matches[1].linkedTo[1].via == "record", "a match lists what it is linked to")
local viaCit = mediaHelper.findMedia("certificate").matches[1].linkedTo[1]
check(viaCit.owner.qualifiedId == "I1" and viaCit.fact == "BIRT" and viaCit.via == "citation", "media on a citation names the person, fact and 'citation'")

check(r.matches[1].files[1].fileStatus == nil, "file status is only computed on request")
local checked = mediaHelper.findMedia(nil, { checkFiles = true })
check(checked.matches[1].files[1].fileStatus == "present" and checked.matches[2].files[1].fileStatus == "missing",
  "checkFiles reports present and missing, resolving relative paths against the project folder")

local web = newMedia("https://example.org/pic.jpg", "Web picture")
check(mediaHelper.findMedia("web picture", { checkFiles = true }).matches[1].files[1].fileStatus == "url",
  "a URL media file is reported as url, not missing")

local paged = mediaHelper.findMedia(nil, { limit = 1, offset = 1 })
check(#paged.matches == 1 and paged.totalMatches == 3 and paged.hasMore == true and paged.matches[1].qualifiedId == "O2", "limit and offset page the matches")
check(select(1, pcall(mediaHelper.findMedia, "ab")) == false, "a query under 3 characters is an error")

-- media linked only from hidden people is omitted and counted; unlinked media stays visible
local living = tree.newRecord("INDI", "Lily LIVING")
local flags = tree.addChild(living, "_FLGS")
tree.addChild(flags, "__LIVING")
local secret = newMedia("Media\\secret.jpg", "Secret picture")
link(living, secret)
local both = newMedia("Media\\both.jpg", "Shared picture")
link(living, both)
link(munro, both)
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "nameOnly" })
local hiddenView = mediaHelper.findMedia(nil)
check(not contains(ids(hiddenView), "O4") and contains(ids(hiddenView), "O5") and hiddenView.omitted == 1,
  "media linked only from a hidden person is omitted and counted")
check(#mediaHelper.findMedia("shared picture").matches[1].linkedTo == 1, "a link from a hidden person is not listed on shared media")
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })

------------------------------------------------------------------
-- Slice 4: linkMedia
------------------------------------------------------------------

local writes = {}
local created = {}
fhCreateItem = function(tag, parent)
  local node = tree.addChild(parent.node, tag)
  created[#created + 1] = node
  return tree.ptrFor(node)
end
fhSetValueAsLink = function(ptr, target)
  writes[#writes + 1] = ptr.node
  ptr.node.valueType, ptr.node.value = "link", target.node
  return true
end

local target = tree.newRecord("INDI", "Tess TARGET")
local factBirt = tree.addChild(target, "BIRT", { display = "Birth" })
local report = mediaHelper.linkMedia(tree.ptrFor(target), "O1")
check(report.linked == true and report.alreadyLinked == false and #created == 1 and created[1].tag == "OBJE" and created[1].value == photo,
  "linkMedia adds an OBJE link to the existing media record")
local again = mediaHelper.linkMedia(tree.ptrFor(target), "O1")
check(again.linked == false and again.alreadyLinked == true and #created == 1, "linking the same media again is a reported no-op")
check(mediaHelper.linkMedia(tree.ptrFor(factBirt), "O2").linked == true and created[2].parent == factBirt, "media can be linked to a fact")
check(select(1, pcall(mediaHelper.linkMedia, tree.ptrFor(target), "O99")) == false and #created == 2, "an unknown media id is refused and creates nothing")
check(select(1, pcall(mediaHelper.linkMedia, tree.ptrFor(target), "I1")) == false, "an id that is not a media record is refused")
check(select(1, pcall(mediaHelper.linkMedia, tree.ptrFor(target), 5)) == false, "a non-string media id is refused")
check(select(1, pcall(mediaHelper.linkMedia, "I1", "O1")) == false, "a target that is not an item pointer is refused")
local flagsT = tree.addChild(target, "_FLGS")
familyHelper.setPrivacySettings({ privateVisibility = "exclude", livingVisibility = "all" })
tree.addChild(flagsT, "__PRIVATE")
check(select(1, pcall(mediaHelper.linkMedia, tree.ptrFor(target), "O2")) == false and #created == 2, "an Excluded owner is refused")
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
check(mediaHelper.validateLinkMedia ~= nil and select(1, pcall(mediaHelper.validateLinkMedia, tree.ptrFor(target), "O99")) == false and #created == 2,
  "validateLinkMedia raises the same refusals without writing")

------------------------------------------------------------------
-- Slice 5: auditMedia -- missing records, unreferenced files, hints, cap, visibility
------------------------------------------------------------------

tree.reset()
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
disk = {
  ["c:\\proj\\media\\o1_the_munros.jpg"] = { size = 100, modified = "2020-01-01", display = "C:\\Proj\\Media\\O1_The_Munros.jpg" },
  ["c:\\proj\\media\\certs\\birth cert 1901.pdf"] = { size = 200, modified = "2020-02-02", display = "C:\\Proj\\Media\\Certs\\Birth cert 1901.pdf" },
  ["c:\\proj\\media\\stray photo.jpg"] = { size = 300, modified = "2021-03-03", display = "C:\\Proj\\Media\\Stray photo.jpg" },
  ["c:\\proj\\media\\thumbs.db"] = { size = 1 },
  ["c:\\proj\\media\\.hidden"] = { size = 1 },
  ["c:\\proj\\media\\renamed\\the munros.jpg"] = { size = 400, display = "C:\\Proj\\Media\\renamed\\The Munros.jpg" },
}
local p1 = tree.newRecord("INDI", "Ian MUNRO")
local mPhoto = newMedia("Media\\O1_The_Munros.jpg", "The Munros")                -- present
local mCert = newMedia("media\\certs\\BIRTH CERT 1901.PDF", "Birth certificate") -- present, different case
local mLost = newMedia("Media\\gone\\the_munros.jpg", "The Munros (lost)")      -- missing; a moved file exists
local mWeb = newMedia("https://example.org/a.jpg", "Web")                           -- url
link(p1, mLost)
local a = mediaHelper.auditMedia()

check(a.summary.mediaRecords == 4 and a.summary.missing == 1 and a.summary.unreferenced == 2 and a.summary.urlOrOther == 1,
  "the summary counts records, missing, unreferenced and non-local")
check(#a.missing.matches == 1 and a.missing.matches[1].qualifiedId == "O3" and a.missing.matches[1].files[1].path == "Media\\gone\\the_munros.jpg",
  "a record none of whose files exist is missing, and names its files")
check(a.missing.matches[1].linkedTo[1].owner.qualifiedId == "I1", "a missing record says what it is linked to")
check(a.missing.totalMatches == 1 and a.missing.hasMore == false, "the missing list is paged")
local names = {}
for _, f in ipairs(a.unreferenced.matches) do names[#names + 1] = f.name end
check(table.concat(names, "|") == "The Munros.jpg|Stray photo.jpg" or table.concat(names, "|") == "Stray photo.jpg|The Munros.jpg",
  "files under the media folder no record points at are unreferenced; case differences and ignored names do not count")
local byName = {}
for _, f in ipairs(a.unreferenced.matches) do byName[f.name] = f end
check(byName["Stray photo.jpg"].size == 300 and byName["Stray photo.jpg"].modified == "2021-03-03" and byName["Stray photo.jpg"].folder == "Media",
  "an unreferenced file gives folder, name, size and modified")
check(byName["The Munros.jpg"].looksLikeRecord == "O3" and byName["Stray photo.jpg"].looksLikeRecord == nil,
  "an unreferenced file whose name matches a missing record is hinted as that record's moved file")
check(a.summary.truncated == false, "a full scan is not truncated")

local capped = mediaHelper.auditMedia({ maxFiles = 2 })
check(capped.summary.truncated == true and capped.summary.scanned == 2, "the scan stops at the file cap and says so")
check(select(1, pcall(mediaHelper.auditMedia, { maxFiles = 0 })) == false, "a cap below 1 is an error")
check(select(1, pcall(mediaHelper.auditMedia, { maxFiles = 999999 })) == false, "a cap above 20000 is an error")

local pagedUnref = mediaHelper.auditMedia({ limit = 1 })
check(#pagedUnref.unreferenced.matches == 1 and pagedUnref.unreferenced.hasMore == true, "the unreferenced list is paged")

-- a record linked only from a hidden person is left out of missing and counted
local hiddenOwner = tree.newRecord("INDI", "Lily LIVING")
tree.addChild(tree.addChild(hiddenOwner, "_FLGS"), "__LIVING")
local mHidden = newMedia("Media\\hidden_gone.jpg", "Hidden gone")
link(hiddenOwner, mHidden)
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "nameOnly" })
local hiddenAudit = mediaHelper.auditMedia()
check(hiddenAudit.summary.missing == 1 and hiddenAudit.summary.omittedRecords == 1, "a hidden person's missing media is omitted and counted")
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })

-- a media record's file counts as referencing the disk file even when the owner is hidden
check(a.summary.unreferenced == 2, "hiding an owner never turns referenced files into unreferenced ones")

------------------------------------------------------------------
-- Slice 6: hashMediaFiles, findMediaByContent, and findMedia's file sizes
------------------------------------------------------------------

check(mediaHelper.findMedia("the munros", { checkFiles = true }).matches[1].files[1].size == 100, "checkFiles reports a present file's size")

tree.reset()
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
local MB = 1024 * 1024
disk = {
  ["c:\\proj\\media\\a.jpg"] = { size = 500, md5 = "aaa", display = "C:\\Proj\\Media\\a.jpg" },
  ["c:\\proj\\media\\copy of a.jpg"] = { size = 500, md5 = "aaa", display = "C:\\Proj\\Media\\copy of a.jpg" },
  ["c:\\proj\\media\\other.jpg"] = { size = 500, md5 = "bbb", display = "C:\\Proj\\Media\\other.jpg" },
  ["c:\\proj\\media\\small.jpg"] = { size = 10, md5 = "ccc", display = "C:\\Proj\\Media\\small.jpg" },
  ["c:\\proj\\media\\huge.mov"] = { size = 30 * MB, md5 = "ddd", display = "C:\\Proj\\Media\\huge.mov" },
}
local mA = newMedia("Media\\a.jpg", "A")
local mOther = newMedia("Media\\other.jpg", "Other")
local mHuge = newMedia("Media\\huge.mov", "Huge")
local person = tree.newRecord("INDI", "Pat PERSON")
link(person, mA)

local h = mediaHelper.hashMediaFiles({ "O1", "Media\\copy of a.jpg" })
check(#h.files == 2 and h.files[1].md5 == "aaa" and h.files[1].size == 500 and h.files[1].ref == "O1", "a media record id is hashed through its files")
check(h.files[2].md5 == "aaa" and h.files[2].path == "Media\\copy of a.jpg", "an unreferenced file is hashed by the path auditMedia gave")
local big = mediaHelper.hashMediaFiles({ "O3" })
check(big.files[1].skipped ~= nil and big.files[1].md5 == nil, "a file over 25 MB is skipped, not hashed")
local manyRefs = {}
for i = 1, 21 do manyRefs[i] = "O1" end
check(select(1, pcall(mediaHelper.hashMediaFiles, manyRefs)) == false, "more than 20 refs is refused")
check(select(1, pcall(mediaHelper.hashMediaFiles, {})) == false, "an empty ref list is refused")
check(select(1, pcall(mediaHelper.hashMediaFiles, { "Media\\..\\secret.txt" })) == false, "a path with .. is refused")
check(select(1, pcall(mediaHelper.hashMediaFiles, { "C:\\Windows\\win.ini" })) == false, "an absolute path is refused")
check(select(1, pcall(mediaHelper.hashMediaFiles, { "Other\\a.jpg" })) == false, "a path outside the Media folder is refused")
check(select(1, pcall(mediaHelper.hashMediaFiles, { "Media\\nothere.jpg" })) == false, "a path to no existing file is refused")
check(select(1, pcall(mediaHelper.hashMediaFiles, { "O99" })) == false, "an unknown media id is refused")

local content = mediaHelper.findMediaByContent("O1")
local found = {}
for _, m in ipairs(content.matches) do found[#found + 1] = m.path end
check(table.concat(found, "|") == "Media\\copy of a.jpg" and content.matches[1].kind == "unreferenced" and content.matches[1].record == nil,
  "findMediaByContent finds the unreferenced copy with identical content")
check(content.hashed == 2, "only same-size candidates are hashed (the file itself and one other file of the same size)")
local fromCopy = mediaHelper.findMediaByContent("Media\\copy of a.jpg")
check(fromCopy.matches[1].record == "O1" and fromCopy.matches[1].kind == "record", "a matching record file names its media record")

-- a record linked only from a hidden person cannot be hashed or matched
local hiddenP = tree.newRecord("INDI", "Lily LIVING")
tree.addChild(tree.addChild(hiddenP, "_FLGS"), "__LIVING")
local mSecret = newMedia("Media\\other.jpg", "Secret twin")
link(hiddenP, mSecret)
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "nameOnly" })
check(select(1, pcall(mediaHelper.hashMediaFiles, { "O4" })) == false, "hashing media linked only from a hidden person is refused as unknown")
for _, m in ipairs(mediaHelper.findMediaByContent("O1").matches) do check(m.record ~= "O4", "a hidden person's media is never matched") end
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })

------------------------------------------------------------------
-- Review fixes: disk reads stay inside the Media folder; hidden media is not reachable by
-- path; sizeless sources; linkMedia visibility and target checks; duplicates; empty paths
------------------------------------------------------------------

tree.reset()
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
disk = {
  ["c:\\proj\\media\\ok.jpg"] = { size = 500, md5 = "aaa", display = "C:\\Proj\\Media\\ok.jpg" },
  ["c:\\proj\\media\\twin.jpg"] = { size = 500, md5 = "aaa", display = "C:\\Proj\\Media\\twin.jpg" },
  ["c:\\proj\\media\\hidden.jpg"] = { size = 500, md5 = "aaa", display = "C:\\Proj\\Media\\hidden.jpg" },
  ["c:\\proj\\media\\nosize.jpg"] = { md5 = "zzz", display = "C:\\Proj\\Media\\nosize.jpg" },
  ["c:\\secret\\doc.txt"] = { size = 5, md5 = "sss" },
  ["c:\\proj\\media\\unreadable.jpg"] = { size = 7, md5Reason = "the md5 library is not available", display = "C:\\Proj\\Media\\unreadable.jpg" },
}
local okRec = newMedia("Media\\ok.jpg", "Ok")                    -- O1
local outside = newMedia("C:\\secret\\doc.txt", "Outside")      -- O2
local twinA = newMedia("Media\\twin.jpg", "Twin A")              -- O3
local twinB = newMedia("Media\\twin.jpg", "Twin B")              -- O4 (same file)
local hiddenRec = newMedia("Media\\hidden.jpg", "Hidden")        -- O5
local sizeless = newMedia("Media\\nosize.jpg", "No size")        -- O6
local emptyPath = newMedia("", "Empty")                           -- O7
local unreadable = newMedia("Media\\unreadable.jpg", "Unreadable") -- O8
local lily = tree.newRecord("INDI", "Lily LIVING")
tree.addChild(tree.addChild(lily, "_FLGS"), "__LIVING")
link(lily, hiddenRec)

local outsideHash = mediaHelper.hashMediaFiles({ "O2" })
check(outsideHash.files[1].skipped ~= nil and outsideHash.files[1].md5 == nil and contains(outsideHash.files[1].skipped, "Media folder"),
  "a record whose file lies outside the Media folder is not hashed")
check(mediaHelper.findMedia("outside", { checkFiles = true }).matches[1].files[1].size == nil, "no size is read for a file outside the Media folder")
check(select(1, pcall(mediaHelper.findMediaByContent, "O2")) == true and #mediaHelper.findMediaByContent("O2").matches == 0,
  "findMediaByContent on an outside-the-Media file matches nothing and does not raise")

familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "nameOnly" })
check(select(1, pcall(mediaHelper.hashMediaFiles, { "Media\\hidden.jpg" })) == false, "a path used only by a hidden person's media record cannot be hashed")
check(select(1, pcall(mediaHelper.findMediaByContent, "Media\\hidden.jpg")) == false, "...nor used as a findMediaByContent source")
check(select(1, pcall(mediaHelper.linkMedia, tree.ptrFor(tree.newRecord("INDI", "Target")), "O5")) == false, "linkMedia refuses media visible only through hidden people")
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })

local sizelessResult = mediaHelper.findMediaByContent("O6")
check(sizelessResult.source[1].skipped ~= nil and #sizelessResult.matches == 0, "a source whose size cannot be read is skipped, not an error")
local unreadableResult = mediaHelper.hashMediaFiles({ "O8" })
check(contains(unreadableResult.files[1].skipped, "md5 library"), "a missing md5 library is reported as that, not as an unreadable file")

local dup = mediaHelper.findMediaByContent("O1")
local seen, twins = {}, 0
for _, m in ipairs(dup.matches) do if m.path == "Media\\twin.jpg" then twins = twins + 1 end end
check(twins == 1, "one file used by two media records is matched once")

check(mediaHelper.findMedia("empty", { checkFiles = true }).matches[1].files[1].fileStatus == "none", "a media record with an empty file path reports status none, not present")

-- linkMedia targets and owners
local spouse = tree.newRecord("INDI", "Ex EXCLUDED")
tree.addChild(tree.addChild(spouse, "_FLGS"), "__PRIVATE")
local fam = tree.newRecord("FAM", "Family")
tree.addLink(fam, "HUSB", spouse)
familyHelper.setPrivacySettings({ privateVisibility = "exclude", livingVisibility = "all" })
check(select(1, pcall(mediaHelper.linkMedia, tree.ptrFor(fam), "O1")) == false, "linkMedia refuses a family with an Excluded spouse")
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
check(select(1, pcall(mediaHelper.linkMedia, tree.ptrFor(okRec), "O1")) == false, "linkMedia refuses a media record as the target")
local note = tree.newRecord("NOTE", "A note")
check(select(1, pcall(mediaHelper.linkMedia, tree.ptrFor(note), "O1")) == false, "linkMedia refuses a record type that takes no media links")

-- findMediaByContent says when its scan of the Media folder was cut short
disk = {
  ["c:\\proj\\media\\a.jpg"] = { size = 5, md5 = "aaa", display = "C:\\Proj\\Media\\a.jpg" },
  ["c:\\proj\\media\\b.jpg"] = { size = 5, md5 = "aaa", display = "C:\\Proj\\Media\\b.jpg" },
  ["c:\\proj\\media\\c.jpg"] = { size = 5, md5 = "aaa", display = "C:\\Proj\\Media\\c.jpg" },
}
tree.reset()
local scanRec = newMedia("Media\\a.jpg", "A")
local fullScan = mediaHelper.findMediaByContent("O1")
check(fullScan.truncated == false and fullScan.mediaFolderFound == true and #fullScan.matches == 2, "a complete scan reports truncated = false")
local cutScan = mediaHelper.findMediaByContent("O1", { maxFiles = 2 })
check(cutScan.truncated == true, "a scan cut short by maxFiles reports truncated = true")
check(select(1, pcall(mediaHelper.findMediaByContent, "O1", { maxFiles = 0 })) == false, "maxFiles below 1 is an error")

-- a file name containing two dots is not a path traversal
disk = { ["c:\\proj\\media\\smith..1900.jpg"] = { size = 9, md5 = "ddd", display = "C:\\Proj\\Media\\Smith..1900.jpg" } }
tree.reset()
newMedia("Media\\Smith..1900.jpg", "Dots")
check(mediaHelper.hashMediaFiles({ "O1" }).files[1].md5 == "ddd", "a file name containing .. is hashed, not treated as outside the Media folder")
check(select(1, pcall(mediaHelper.hashMediaFiles, { "Media\\sub\\..\\Smith..1900.jpg" })) == false, "a real .. path segment is still refused")

do
  local ok, err = pcall(mediaHelper.findMedia, nil, { limt = 3 })
  check(not ok and contains(tostring(err), "unknown option 'limt'") and contains(tostring(err), "limit, offset, checkFiles"),
    "findMedia: an unknown option key errors, naming it and listing the valid ones")
end
do
  local ok, err = pcall(mediaHelper.auditMedia, { limt = 3 })
  check(not ok and contains(tostring(err), "unknown option 'limt'") and contains(tostring(err), "limit, offset, maxFiles"),
    "auditMedia: an unknown option key errors, naming it and listing the valid ones")
end
do
  local ok, err = pcall(mediaHelper.findMediaByContent, "O1", { maxFile = 3 })
  check(not ok and contains(tostring(err), "unknown option 'maxFile'") and contains(tostring(err), "maxFiles"),
    "findMediaByContent: an unknown option key errors, naming it and listing the valid ones")
end

t.report()
