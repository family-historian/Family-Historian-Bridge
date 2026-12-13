-- Standalone tests for sourceDiscoveryHelper.lua. Run: lua bridge/tests/sourceDiscoveryHelper.test.lua
-- Fakes: the shared in-memory FH tree (fakeFhTree.lua) and sourceHelper's two template-field
-- readers, which have their own tests.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'

local t = require('testHelpers').new()
local check, contains = t.check, t.contains
local tree = require('fakeFhTree')
tree.install()

-- Template fields are stored on the fake node as templateFields = {code = value}.
package.loaded.sourceHelper = {
  getPopulatedTemplateFields = function(sourPtr) return sourPtr.node.templateFields or {} end,
  getCitationTemplateFields = function(citPtr) return citPtr.node.templateFields or {} end,
  hasCitationTemplateFields = function(sourPtr) return sourPtr.node.noCitationFields ~= true end,
}

local familyHelper = require('familyHelper')
local helper = require('sourceDiscoveryHelper')

local function newSource(title, templateFields)
  local sour = tree.newRecord("SOUR", title)
  sour.templateFields = templateFields
  tree.addText(sour, "TITL", title)
  return sour
end

-- A citation of source on owner (an INDI/FAM record or one of its facts).
local function cite(owner, source, page, templateFields)
  local cit = tree.addLink(owner, "SOUR", source)
  cit.templateFields = templateFields
  if page then tree.addText(cit, "PAGE", page) end
  return cit
end

------------------------------------------------------------------
-- Slice 1: title search, with where the source is cited
------------------------------------------------------------------

tree.reset()
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
local anne = tree.newRecord("INDI", "Anne ADAMS")
local birt = tree.addChild(anne, "BIRT", { display = "Birth" })
local census = newSource("1881 Census, Bristol")
local parish = newSource("Clifton parish register")
cite(birt, census, "folio 12")
cite(anne, parish)

local r = helper.findExistingSources("census")
check(r.totalMatches == 1 and #r.matches == 1, "a title phrase finds the one source, case-insensitively")
check(r.matches[1].qualifiedId == "S1" and r.matches[1].title == "1881 Census, Bristol", "the match names the source")
check(r.matches[1].matchedOn[1].field == "title", "the match says which field matched")
check(#r.matches[1].citations == 1 and r.matches[1].citations[1].owner.qualifiedId == "I1"
  and r.matches[1].citations[1].page == "folio 12", "the match lists each citation with its owner and page")
check(r.matches[1].citations[1].fact == "BIRT", "a citation on a fact names the fact tag")
check(helper.findExistingSources("zzzz").totalMatches == 0, "no match returns an empty result, not an error")

------------------------------------------------------------------
-- Slice 2: identifiers (template fields on source and citation, URL), repository,
-- normalisation, citedBy, hidden owners
------------------------------------------------------------------

tree.reset()
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
local ben = tree.newRecord("INDI", "Ben BAKER")
local cara = tree.newRecord("INDI", "Cara CLARK")
local repo = tree.newRecord("REPO", "Bristol Archives")
tree.addText(repo, "NAME", "Bristol Archives")
local deed = newSource("Marriage settlement", { ["Archive Ref"] = "BRO 12/3a", URL = "https://www.example.org/records/99/" })
tree.addLink(deed, "REPO", repo)
local ledger = newSource("Ledger", {})
cite(ben, deed, nil, { ["Piece"] = "RG11/2345" })
cite(cara, ledger)

local function ids(result)
  local out = {}
  for _, m in ipairs(result.matches) do out[#out + 1] = m.qualifiedId end
  return table.concat(out, ",")
end

local byRef = helper.findExistingSources("bro 12-3A")
check(ids(byRef) == "S1", "an archive reference matches however its punctuation and case differ")
check(byRef.matches[1].matchedOn[1].field == "Archive Ref" and byRef.matches[1].matchedOn[1].value == "BRO 12/3a",
  "the match names the template field and its stored value")
check(ids(helper.findExistingSources("example.org/records/99")) == "S1", "a URL matches without scheme, www or trailing slash")
check(ids(helper.findExistingSources("rg11 2345")) == "S1", "a citation's template field matches too")
check(helper.findExistingSources("rg11 2345").matches[1].matchedOn[1].field == "citation Piece", "a citation-level match is labelled as such")
check(ids(helper.findExistingSources("bristol archives")) == "S1", "the repository name matches")
check(deed.templateFields and helper.findExistingSources("bristol").matches[1].repository == "Bristol Archives", "the match reports its repository")
check(helper.findExistingSources("ledger").matches[1].repository == nil, "a source with no repository reports none")

local viaBen = helper.findExistingSources(nil, { citedBy = "I1" })
check(ids(viaBen) == "S1", "citedBy alone lists the sources a person's record and facts cite")
check(ids(helper.findExistingSources("ledger", { citedBy = "I1" })) == "", "citedBy and a query must both match")
check(ids(helper.findExistingSources(nil, { citedBy = "I2" })) == "S2", "citedBy accepts any person or family id")
local okBad, errBad = pcall(helper.findExistingSources, nil, { citedBy = "I999" })
check(okBad == false and contains(errBad, "I999"), "citedBy naming no record is an error")
local okNone, errNone = pcall(helper.findExistingSources)
check(okNone == false and contains(errNone, "query"), "neither a query nor citedBy is an error")
local okShort, errShort = pcall(helper.findExistingSources, "ab")
check(okShort == false and contains(errShort, "3"), "a query under 3 characters is an error")

-- hidden owners: the source stays findable, its citations from hidden people are dropped and counted
local dan = tree.newRecord("INDI", "Dan DAVIES")
local flags = tree.addChild(dan, "_FLGS")
tree.addChild(flags, "__LIVING")
cite(dan, ledger)
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "nameOnly" })
local hiddenResult = helper.findExistingSources("ledger")
check(#hiddenResult.matches[1].citations == 1 and hiddenResult.matches[1].omittedCitations == 1,
  "a citation owned by a hidden person is omitted and counted")
check(ids(helper.findExistingSources(nil, { citedBy = "I3" })) == "", "citedBy a hidden person returns nothing")
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })

for i = 1, 5 do newSource("Paging source " .. i) end
local paged = helper.findExistingSources("paging", { limit = 2, offset = 1 })
check(#paged.matches == 2 and paged.totalMatches == 3 and paged.hasMore == true and paged.offset == 1, "limit and offset page the matches, stopping once the page is full")
local cursorPaged, pages, pageResult = {}, 0, nil
local pageOptions = { limit = 2 }
repeat
  pages = pages + 1
  pageResult = helper.findExistingSources("paging", pageOptions)
  for _, match in ipairs(pageResult.matches) do cursorPaged[#cursorPaged + 1] = match.title end
  pageOptions = { limit = 2, cursor = pageResult.nextCursor }
until pageResult.complete or pages > 10
check(#cursorPaged == 5 and cursorPaged[1] == "Paging source 1" and cursorPaged[5] == "Paging source 5",
  "following nextCursor pages every match exactly once")
local okOffset, errOffset = pcall(helper.findExistingSources, "paging", { offset = 1, cursor = paged.nextCursor })
check(not okOffset and tostring(errOffset):find("offset 0", 1, true) ~= nil, "offset with a cursor is an error")
check(select(1, pcall(helper.findExistingSources, "paging", { limit = 0 })) == false, "limit below 1 is an error")

do
  local ok, err = pcall(helper.findExistingSources, "paging", { limt = 3 })
  check(not ok and contains(tostring(err), "unknown option 'limt'") and contains(tostring(err), "limit, offset, citedBy"),
    "findExistingSources: an unknown option key errors, naming it and listing the valid ones")
end

-- Citation lists are fetched only when needed: not for a source whose template has no
-- citation-specific fields (unless citedBy asks), and for a hit only when it is on the page.
do
  tree.reset()
  familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
  local owner = tree.newRecord("INDI", "Dora DALE")
  for n = 1, 6 do
    local source = newSource("Lazy register " .. n)
    source.noCitationFields = true
    cite(owner, source, "page " .. n)
  end
  local realLinks, calls = fhGetRecordLinks, 0
  fhGetRecordLinks = function(ptr) calls = calls + 1; return realLinks(ptr) end

  calls = 0
  check(helper.findExistingSources("nomatchhere").totalMatches == 0 and calls == 0,
    "a miss on sources without citation fields lists no citations")
  calls = 0
  local page = helper.findExistingSources("lazy register", { limit = 2, offset = 1 })
  check(calls == 2 and #page.matches == 2 and page.totalMatches == 3, "citations are listed only for the returned page")
  check(#page.matches[1].citations == 1 and page.matches[1].citations[1].page == "page 2", "a page hit still reports its citations")
  calls = 0
  local cited = helper.findExistingSources(nil, { citedBy = "I1" })
  check(calls == 6 and cited.totalMatches == 6, "citedBy lists every source's citations")
  fhGetRecordLinks = realLinks
end

-- Batching: a fake clock that advances one second per reading makes a call stop after about
-- SEARCH_SECONDS sources; nextCursor resumes where it stopped.
do
  local watchdog = require('watchdog')
  local realNow = watchdog.now
  local clock = 0
  watchdog.now = function() clock = clock + 1; return clock end
  tree.reset()
  familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
  local owner = tree.newRecord("INDI", "Cora CLARK")
  local expected = {}
  for n = 1, 40 do
    local source = newSource("Batch register " .. n)
    cite(owner, source, "page " .. n)
    expected[#expected + 1] = source.id
  end
  newSource("Unrelated ledger")

  local seen, batches, last = {}, 0, nil
  local options = { limit = 100 }
  repeat
    batches = batches + 1
    last = helper.findExistingSources("batch register", options)
    for _, match in ipairs(last.matches) do seen[#seen + 1] = match.qualifiedId end
    options = { limit = 100, cursor = last.nextCursor }
  until last.complete or batches > 20
  check(batches > 1 and last.complete == true and last.nextCursor == nil, "a large search finishes in several batches, the last one complete")
  check(#seen == 40, "every matching source is found exactly once across the batches")
  local unique, sameOrder = {}, true
  for i, id in ipairs(seen) do
    unique[id] = true
    if id ~= "S" .. expected[i] then sameOrder = false end
  end
  check(sameOrder, "no source is skipped or repeated at a batch boundary, and they come in id order")

  clock = 0
  local first = helper.findExistingSources("batch register")
  check(first.complete == false and first.nextCursor and first.nextCursor.tag == "SOUR" and type(first.nextCursor.id) == "number",
    "an interrupted search reports complete = false and a {tag, id} nextCursor")
  check(first.hasMore == true and first.totalMatches < 40, "hasMore stays true while a cursor is pending; totalMatches counts only that call")

  -- A source deleted between two batches does not break the resume.
  local cursorId = first.nextCursor.id
  tree.deleteRecord("SOUR", cursorId)
  clock = 0
  local resumed = helper.findExistingSources("batch register", { cursor = first.nextCursor })
  check(#resumed.matches > 0 and tonumber(resumed.matches[1].qualifiedId:sub(2)) > cursorId,
    "resuming at a deleted source continues from the next one")

  check(not pcall(helper.findExistingSources, "batch register", { cursor = "x" }), "a non-table cursor is rejected")
  local okTag, errTag = pcall(helper.findExistingSources, "batch register", { cursor = { tag = "INDI", id = 1 } })
  check(not okTag and contains(tostring(errTag), "cursor"), "a cursor for another record type is rejected, naming the option")

  watchdog.now = function() return 1 end
  local done = helper.findExistingSources("batch register", { limit = 100 })
  check(done.complete == true and done.nextCursor == nil, "a search that finishes in time is complete with no nextCursor")
  watchdog.now = realNow
end

t.report()
