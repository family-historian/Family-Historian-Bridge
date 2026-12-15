-- The AI Connector's "Check for updates..." button: fetch the site's
-- version check, download the published Bridge (.fh_lua) and Claude Desktop extension
-- (.mcpb), verify both against the published sha256, replace this plugin's own file, then
-- hand the .mcpb to Claude Desktop, which shows its own install dialog.
--
-- run(deps) holds the whole flow with every side effect injected, so it is testable
-- standalone; bridgeSession.lua supplies the real FH/Windows deps.
--
-- Gotchas:
--   * Claude's MSIX package registers no .mcpb file type, so fhShellExecute(file) fails
--     with error 5. Opening via the claude-desktop.exe execution alias works.
--   * Download is curl.exe (ships with Windows 10/11) via os.execute: WinHTTP over luacom
--     can't pass the response bytes through, and FH's Lua has no HTTPS. The site's links
--     are Download Monitor redirects, hence -L.
--   * cmd.exe expands %VAR% even inside quotes, so curlCommand refuses % and ".

local sha256 = require("sha256")
local jsonDecode = require("jsonDecode")

local M = {}

M.VERSION_CHECK_URL = "https://www.family-historian.co.uk/wp-json/fh-ai-connector/v1/latest"
M.PAGE_URL = "https://www.family-historian.co.uk/ai-connector"
M.CLAUDE_DOWNLOAD_URL = "https://claude.ai/download"

local SHA256_PATTERN = "^" .. string.rep("%x", 64) .. "$"

local function parseVersion(v)
  local a, b, c = tostring(v):match("^(%d+)%.(%d+)%.(%d+)$")
  if not a then return nil end
  return { tonumber(a), tonumber(b), tonumber(c) }
end

-- -1, 0 or 1 as a is older than, equal to or newer than b ("x.y.z" each); nil if either
-- doesn't parse.
function M.compareVersions(a, b)
  local pa, pb = parseVersion(a), parseVersion(b)
  if not pa or not pb then return nil end
  for i = 1, 3 do
    if pa[i] ~= pb[i] then return pa[i] < pb[i] and -1 or 1 end
  end
  return 0
end

local function validDownload(d, version)
  if type(d) ~= "table" or type(d.url) ~= "string" or type(d.sha256) ~= "string" then return nil end
  if not d.url:match('^https://[^%s"%%]+$') or not d.sha256:match(SHA256_PATTERN) then return nil end
  if d.version ~= nil and d.version ~= version then return nil end
  return { url = d.url, sha256 = d.sha256:lower() }
end

-- The version check's body as { version, bridge = {url, sha256}, mcpb = {url, sha256} },
-- or nil and a reason. The site reports version null while its two downloads disagree.
function M.parseLatest(text)
  local body, reason = jsonDecode.decode(text)
  if type(body) ~= "table" then return nil, "unreadable response (" .. tostring(reason or "not an object") .. ")" end
  if not parseVersion(body.version) then return nil, "no version is published right now" end
  local downloads = type(body.downloads) == "table" and body.downloads or {}
  local bridge = validDownload(downloads.bridge, body.version)
  local mcpb = validDownload(downloads.mcpb, body.version)
  if not bridge or not mcpb then return nil, "the published downloads are incomplete" end
  return { version = body.version, bridge = bridge, mcpb = mcpb }
end

-- Full path of the running plugin's own file. CI_PLUGIN_NAME is the file name without
-- .fh_lua.
function M.ownPluginPath(appDataFolder, pluginName)
  return appDataFolder .. "\\Plugins\\" .. pluginName .. ".fh_lua"
end

-- Claude Desktop's execution alias, the one openMcpb runs. Only fhFileUtils.fileExists (or
-- lfs) sees it: it is a zero-byte reparse point that io.open can't open.
function M.claudeAliasPath(localAppData)
  return localAppData .. "\\Microsoft\\WindowsApps\\claude-desktop.exe"
end

M.CLAUDE_MISSING = "Claude Desktop not found."

-- The curl.exe command line that downloads url to outPath, or nil and a reason.
function M.curlCommand(url, outPath)
  for _, s in ipairs({ url, outPath }) do
    if s:find('["%%]') then return nil, "the path or address contains \" or %" end
  end
  return 'curl.exe -sSL --fail --max-time 300 -o "' .. outPath .. '" "' .. url .. '"'
end

-- Replaces dest with src's bytes: writes dest.new, swaps the old file to dest.bak, renames
-- dest.new into place, then drops dest.bak. Puts the old file back if the swap fails.
-- Returns true, or nil and a reason with dest unchanged.
function M.replaceFile(src, dest)
  local input, err = io.open(src, "rb")
  if not input then return nil, "can't read the download: " .. tostring(err) end
  local data = input:read("a")
  input:close()

  local newPath, bakPath = dest .. ".new", dest .. ".bak"
  local output
  output, err = io.open(newPath, "wb")
  if not output then return nil, tostring(err) end
  local wrote
  wrote, err = output:write(data)
  output:close()
  if not wrote then os.remove(newPath) return nil, tostring(err) end

  os.remove(bakPath)
  local ok
  ok, err = os.rename(dest, bakPath)
  if not ok then os.remove(newPath) return nil, tostring(err) end
  ok, err = os.rename(newPath, dest)
  if not ok then
    os.rename(bakPath, dest)
    os.remove(newPath)
    return nil, tostring(err)
  end
  os.remove(bakPath)
  return true
end

-- Word-wraps text at width characters for IUP message boxes, which otherwise size to the
-- longest line. Keeps existing line breaks; never splits a word (a long URL stays whole).
function M.wrap(text, width)
  width = width or 60
  local out = {}
  for paragraph in (text .. "\n"):gmatch("(.-)\n") do
    local line = ""
    for word in paragraph:gmatch("%S+") do
      if line == "" then
        line = word
      elseif #line + 1 + #word <= width then
        line = line .. " " .. word
      else
        out[#out + 1] = line
        line = word
      end
    end
    out[#out + 1] = line
  end
  return table.concat(out, "\n")
end

local function fail(message, openUrl)
  return { ok = false, message = message, openUrl = openUrl }
end

local INSTEAD = " You can download it from the AI Connector page instead."

-- Runs the whole update. deps:
--   ownVersion, pluginPath   this plugin's version and file
--   workPath(name)           a path in the plugin's data folder
--   isWine                   true under Wine/CrossOver: no automatic install there
--   claudeDesktopFound       false stops before any download; nil (unknown) carries on
--   download(url, path)      true, or nil and a reason
--   readFile(path)           text or nil
--   confirm(message)         true to go ahead
--   openMcpb(path)           true, or nil and a reason
--   status(text)             progress, shown in the dialog
--   hashFile, replaceFile, removeFile   default to sha256.file, M.replaceFile, os.remove
-- Returns { ok, message, openUrl (nil, or a page to open after showing message),
-- bridgeReplaced (the caller then closes the plugin: the running code is out of date) }.
function M.run(deps)
  local hashFile = deps.hashFile or sha256.file
  local replaceFile = deps.replaceFile or M.replaceFile
  local removeFile = deps.removeFile or os.remove

  if deps.isWine then
    return fail("Automatic installation needs Family Historian running on Windows. Download both parts from the AI Connector page instead.", M.PAGE_URL)
  end

  if deps.claudeDesktopFound == false then
    return fail("Claude Desktop isn't installed, so the connection can't be installed. Install it from " .. M.CLAUDE_DOWNLOAD_URL .. ", then click this button again.", M.CLAUDE_DOWNLOAD_URL)
  end

  deps.status("Checking for the latest version...")
  local checkPath = deps.workPath("latest.json")
  local ok, reason = deps.download(M.VERSION_CHECK_URL, checkPath)
  local latest
  if ok then latest, reason = M.parseLatest(deps.readFile(checkPath)) end
  removeFile(checkPath)
  if not latest then
    return fail("Couldn't check for the latest version: " .. tostring(reason) .. "." .. INSTEAD, M.PAGE_URL)
  end

  local order = M.compareVersions(latest.version, deps.ownVersion)
  if order == nil then
    return fail("Couldn't compare this AI Connector's version (" .. tostring(deps.ownVersion) .. ") with the published one (" .. latest.version .. ").", M.PAGE_URL)
  end
  if order < 0 then
    return fail("This AI Connector (v" .. deps.ownVersion .. ") is newer than the published version (v" .. latest.version .. "), so there is nothing to install.")
  end
  local replaceBridge = order > 0

  local question = replaceBridge
    and ("Update to AI Connector " .. latest.version .. "?\n\nThis downloads version " .. latest.version ..
      " of the AI Connector and of its Claude Desktop connection, replaces this plugin, and opens the connection in Claude Desktop, which asks you to confirm the install or update.\n\nAfterwards, close and reopen the AI Connector.")
    or ("Install the Claude Desktop connection (version " .. latest.version ..
      ")?\n\nThis AI Connector is up to date. This downloads the matching Claude Desktop connection and opens it in Claude Desktop, which asks you to confirm the install unless it's already installed.")
  if not deps.confirm(question) then
    return { ok = false, message = nil }
  end

  local wanted = { { key = "mcpb", path = deps.workPath("fh-mcp-bridge-" .. latest.version .. ".mcpb"), label = "Claude Desktop connection" } }
  if replaceBridge then
    wanted[2] = { key = "bridge", path = deps.workPath("AI Connector.fh_lua.download"), label = "AI Connector" }
  end
  local function cleanUp()
    for _, item in ipairs(wanted) do removeFile(item.path) end
  end

  for _, item in ipairs(wanted) do
    deps.status("Downloading the " .. item.label .. "...")
    ok, reason = deps.download(latest[item.key].url, item.path)
    if not ok then
      cleanUp()
      return fail("Downloading the " .. item.label .. " failed: " .. tostring(reason) .. ". Nothing was installed." .. INSTEAD, M.PAGE_URL)
    end
    deps.status("Checking the " .. item.label .. "...")
    if hashFile(item.path) ~= latest[item.key].sha256 then
      cleanUp()
      return fail("The downloaded " .. item.label .. " didn't match its published checksum, so nothing was installed." .. INSTEAD, M.PAGE_URL)
    end
  end

  if replaceBridge then
    deps.status("Replacing the AI Connector...")
    ok, reason = replaceFile(wanted[2].path, deps.pluginPath)
    removeFile(wanted[2].path)
    if not ok then
      cleanUp()
      return fail("Couldn't replace the AI Connector plugin file: " .. tostring(reason) .. ". Nothing was installed." .. INSTEAD, M.PAGE_URL)
    end
  end

  deps.status("Opening Claude Desktop...")
  ok, reason = deps.openMcpb(wanted[1].path)
  if not ok then
    local done = replaceBridge and "The AI Connector was updated, but Claude Desktop" or "Claude Desktop"
    local retry = replaceBridge and "reopen the AI Connector and click this button again. When you click OK, the AI Connector closes." or "click this button again."
    return { ok = false, bridgeReplaced = replaceBridge, openUrl = M.CLAUDE_DOWNLOAD_URL,
      message = done .. " couldn't be opened: " .. tostring(reason) .. ". If it isn't installed, install it from " .. M.CLAUDE_DOWNLOAD_URL .. ", then " .. retry }
  end

  local message = replaceBridge
    and "Claude Desktop is showing the new connection: click Install or Update."
    or "Claude Desktop is showing the connection. If it offers Install, click it. If the connection is already installed, Claude Desktop just shows its page and there's nothing more to do."
  if replaceBridge then
    message = message .. "\n\nWhen you click OK, the AI Connector closes. Reopen it from Tools > Plugins to start version " .. latest.version .. "."
  end
  message = message .. "\n\nIf Claude doesn't pick up the new connection, restart Claude Desktop."
  return { ok = true, bridgeReplaced = replaceBridge, message = message }
end

return M
