-- The Bridge plugin's dialog UI and Session lifecycle: the IUP dialog (Access-mode
-- selector, idle-timeout countdown, Start/Stop/Settings; the idle-timeout spin-box itself
-- lives in the Settings popup), the TCP listener and its
-- poll-timer callback, and request-framing dispatch. Split out of `AI Connector.fh_lua`
-- itself so Serena's symbol tools can cover it -- `.fh_lua` files aren't recognized by
-- Serena's Lua language server, `.lua` files are. See CONTEXT.md's "Session" and "Bridge
-- plugin" entries.
--
-- Required, not run standalone: the entry file calls fhInitialise(...) and
-- fhSetStringEncoding("UTF-8") itself before requiring this module -- both must stay
-- direct calls in the entry file, never inside a required module (FH's own docs:
-- fhSetStringEncoding "should never be used by modules"; fhInitialise "should be the
-- first function called in the plugin").
--
-- No automatable test -- FH is proprietary and Windows/CrossOver-only, so this is tested
-- manually inside FH (see bridge/README.md's "Manual test" section).
--
-- Start binds a local TCP listener and polls it via an IUP timer (not a manual while-loop
-- -- fhExhibitResponsiveness()+while-loop doesn't work, per the prototype-era ADR
-- findings). Stop unbinds it. Closing the dialog ends the plugin and cleans up. The same
-- poll timer also watches for an idle Session (no accepted request for the configured
-- idle-timeout) and auto-Stops it, with a live countdown shown in lblTimeLeft.
--
-- While a session is running, FH's main window is locked -- a deliberate "Session" (see
-- CONTEXT.md): start it to hand control to Claude, Stop when you want FH back.
--
-- Access mode (read-only/read-write) is chosen once at Start and fixed for the whole
-- Session, threaded through to the sandbox via runScript.run(script, currentAccessMode()).
-- describe_project's fixed script instead always forces the Read-only sandbox, via the
-- LUA_RO request form -- see requestFraming.lua.
--
-- The dialog's settings are remembered (sessionSettings.lua, ADR 0056) at Start and when the
-- Settings popup closes, so the dialog reopens with last time's choices. This is a different code path from bridge/sandbox.lua's block
-- on those same fhu functions for run_lua-submitted scripts -- that block is about keeping
-- filesystem access out of Claude-authored scripts, not this file's own dialog code.
--
-- Debug logging (debugLog.lua) records every run_lua call's script/result to a log file
-- under the project's public folder, for the Session's own lifetime -- entirely
-- outside runScript.lua's sandbox, same "not the sandboxed script's own I/O" distinction as
-- sessionSettings.lua above.

local socket = require("socket")
require("iuplua")
-- FH's own IUP setup: CUSTOMQUITMESSAGE (avoids a known FH/IUP issue on quit), the
-- Property Box font, and UTF8MODE -- without it IUP reads label text as ANSI on Windows,
-- garbling non-ASCII (the Settings dialog's warning sign, accented names in status text).
require("fhUtils").setIupDefaults()

local runScript = require("runScript")
local json = require("jsonEncode")
local requestFraming = require("requestFraming")
local commitStack = require("commitStack")
local fhTransaction = require("fhTransaction")
local sessionPolicy = require("sessionPolicy")
local timeoutDisplay = require("timeoutDisplay")
local versionCompare = require("versionCompare")
local versionLabel = require("versionLabel")
local sessionSettings = require("sessionSettings")
local debugLog = require("debugLog")
local sessionLogHelper = require("sessionLogHelper")
local userModules = require("userModules")
local connectorUpdate = require("connectorUpdate")
local portRange = require("portRange")
local peerCheck = require("peerCheck")
local jsonDecode = require("jsonDecode")
local writeReservation = require("writeReservation")

-- The port this Session listens on, picked at Start from portRange.
local listeningPort = nil
-- Remembered settings, loaded once here so the widgets below can seed themselves from them.
-- sessionSettings.load() never raises.
-- A GEDCOM file opened without a project has no project record to remember them in.
local GEDCOM_MODE = fhGetContextInfo("CI_APP_MODE") ~= "Project Mode"
local lastSettings = sessionSettings.load(GEDCOM_MODE)
-- Shown under the status while it applies: the stored Privacy levels couldn't be read (so
-- both are Hidden completely), the last save to this project's record failed, or there is
-- no project to remember them in.
local UNREADABLE_NOTE = "This project's Privacy settings couldn't be read: both levels are Hidden completely."
local SAVE_FAILED_NOTE = "Settings couldn't be saved for this project."
local GEDCOM_NOTE = "Settings aren't remembered for a GEDCOM file; open it as a project to keep them."
local settingsNote = (lastSettings.unreadable and UNREADABLE_NOTE) or (GEDCOM_MODE and GEDCOM_NOTE) or nil
local function notListening()
    return "Not listening." .. (settingsNote and ("\n" .. settingsNote) or "")
end
local DEFAULT_IDLE_TIMEOUT_MINUTES = lastSettings.idleTimeoutMinutes
-- Exit (and the window's X) only prompts to confirm closing a running Session when the
-- last request was handled this recently -- the only observable proxy for "Claude might
-- send another request any moment," since IUP's mainloop is single-threaded so a script
-- actually executing can never overlap with a button click. Hardcoded, not exposed on the
-- dialog -- a safety-net nudge, not a per-user tunable. Measured against
-- lastRequestHandledTime, not lastActivityTime, since lastActivityTime is also stamped at
-- Start itself -- using it here would warn on a Start-then-immediately-Exit with no
-- request ever handled.
local RECENT_ACTIVITY_CONFIRM_SECONDS = 10

-- Dialog background colours (see sessionPolicy.lua for the palette): a muted
-- traffic-light so the Session's state -- and, while listening, whether write access is
-- armed -- is visible without reading the status label. Set on the dialog itself
-- (dlg.bgcolor), not lblStatus -- IUP native labels don't reliably honour BGCOLOR.
local STATUS_COLOR_STOPPED   = sessionPolicy.STATUS_COLOR_STOPPED
local STATUS_COLOR_ERROR     = sessionPolicy.STATUS_COLOR_ERROR
local server = nil
local lastActivityTime = nil
-- Distinct from lastActivityTime above: only stamped when a real request is actually
-- handled, never at Start -- see RECENT_ACTIVITY_CONFIRM_SECONDS above.
local lastRequestHandledTime = nil
-- Set by a VERSION request, cleared on a match or a fresh Start. A VERSION check is
-- handled and closed within a single poll tick -- appending this to every subsequent
-- status update (rather than noting it only in that tick) keeps a real mismatch visible
-- for the rest of the Session, not just the tick it was detected on.
local currentVersionWarning = nil
-- Set at Start when another AI Connector may have this same file open (peerCheck.lua):
-- the Session is then read-only whatever the toggle says, and this is shown and reported.
local readOnlyReason = nil

-- The Session's assistants and write reservation (writeReservation.lua); reset at Start.
local reservations = writeReservation.new()

-- The lines appended to every status update while the Session runs.
local function statusNotes()
    local assistants = writeReservation.dialogLine(reservations, os.time())
    return (settingsNote and ("\n" .. settingsNote) or "") ..
        (readOnlyReason and ("\n" .. readOnlyReason) or "") .. (currentVersionWarning or "") ..
        (assistants and ("\n" .. assistants) or "")
end
-- Set by a VERSION request whose server differs at major.minor (either way), cleared on a
-- match or a fresh Start: the error LUA and UNDO requests get until the versions match.
-- LUA_RO still runs, so describe_project can report the mismatch. The server sends VERSION
-- ahead of every request, so this reflects the server that sent the next one.
local serverMismatchError = nil

local lblStatus = iup.label{title="Not listening.", padding="10x10"}
-- Footer, bottom right: this plugin's own version and build date (both injected by the
-- bundler), so a user can tell at a glance which AI Connector is installed.
local lblVersion = iup.label{
    title=versionLabel.format(BRIDGE_VERSION, BRIDGE_BUILD_DATE, BRIDGE_BUILD_TIME), alignment="ARIGHT"
}
-- Seeded from lastSettings rather than always "Read-only" -- restores a read-write habit
-- too, not just the safer default.
local togReadOnly  = iup.toggle{title="Read-only", value=(lastSettings.accessMode == "read-only") and "ON" or "OFF"}
local togReadWrite = iup.toggle{title="Read-write", value=(lastSettings.accessMode == "read-write") and "ON" or "OFF"}
local radAccessMode = iup.radio{iup.hbox{togReadOnly, togReadWrite, gap="8"}}
-- Debug logging: records every run_lua script/result to a log file under the project's
-- public folder for the Session's lifetime. Off by default, editable only while
-- stopped -- same rule as Access mode/idle timeout -- and persisted the same way. Lives in
-- the Settings popup below (dlgSettings), not the main dialog -- built here as a standalone
-- widget so currentDebugLogging() can keep reading togDebugLogging.value regardless of
-- whether the popup is currently open.
local togDebugLogging = iup.toggle{title="Logging", value=lastSettings.debugLogging and "ON" or "OFF"}

-- Privacy level dropdowns (Private/Living Record Flags), least restrictive first; order,
-- labels come from sessionPolicy.PRIVACY_LEVELS.
local function newPrivacyLevelList(initialValue)
    local list = iup.list{dropdown="YES", visiblecolumns=18}
    for i, level in ipairs(sessionPolicy.PRIVACY_LEVELS) do
        list[tostring(i)] = level.label
    end
    list.value = tostring(sessionPolicy.privacyLevelIndex(initialValue))
    return list
end


local lstPrivateVisibility = newPrivacyLevelList(lastSettings.privateVisibility)
local lstLivingVisibility = newPrivacyLevelList(lastSettings.livingVisibility)

-- Which MCP client runs the server (Settings popup). Saved when the popup closes, not at
-- Start: Check for updates... reads it while stopped.
local lstAiClient = iup.list{dropdown="YES", visiblecolumns=18, "Claude Desktop", "Other"}
lstAiClient.value = lastSettings.aiClient == "other" and "2" or "1"
local function currentAiClient()
    return lstAiClient.value == "2" and "other" or "claude"
end

local SETTINGS_HELP_URL = "https://www.family-historian.co.uk/help/fh8/aiconnector-settings.html"
-- iup.link's default ACTION opens url in the browser (IupHelp).
local lnkPrivacyHelp = iup.link{title="More about privacy settings", url=SETTINGS_HELP_URL}
local btnSettings = iup.button{title="Settings...", padding="4x4"}
local btnSettingsOk = iup.button{title="OK", padding="4x4"}
-- Idle-timeout control: minutes, 5-120, editable only while the Session is stopped.
-- SPINMIN/SPINMAX are the widget's own guard; timeoutDisplay.clampMinutes is a second,
-- defensive clamp applied when the value is read, in case a manually typed value slips
-- past the widget.
local txtIdleTimeout = iup.text{
    spin="YES", spinmin=timeoutDisplay.MIN_MINUTES, spinmax=timeoutDisplay.MAX_MINUTES,
    value=tostring(DEFAULT_IDLE_TIMEOUT_MINUTES), visiblecolumns=4
}
local lblTimeLeft = iup.label{title="", padding="0x4"}
local btnStart  = iup.button{title="Start", padding="4x4"}
local btnStop   = iup.button{title="Stop", padding="4x4", active="NO"}
-- Always active, Session running or not -- mirrors the window's X, likewise clickable
-- regardless of Session state.
local btnExit   = iup.button{title="Exit", padding="4x4"}
-- Downloads and installs the published AI Connector and Claude Desktop connection
-- (connectorUpdate.lua). Visible always, usable only while stopped: it may replace this
-- plugin's own file.
local btnUpdate = iup.button{title="Check for updates...", padding="4x4"}
-- Under btnUpdate, filled only when Claude Desktop's alias is missing (see
-- refreshClaudeDesktopHint). Start filled so the dialog's MINSIZE reserves their width.
local lblClaudeMissing = iup.label{title=connectorUpdate.CLAUDE_MISSING}
-- Right of the hint row: the installed Claude Desktop extension (connectorUpdate.connectionLabel).
-- Seeded with the longest text so the width IUP fixes at map time fits it.
local lblConnection = iup.label{title=connectorUpdate.connectionLabel("99.99.99"), alignment="ARIGHT"}
-- Takes lblConnection's place when the extension isn't installed: runs Check for updates...
local lnkInstallBridge = iup.link{title=connectorUpdate.INSTALL_BRIDGE_LINK, url=""}
local lnkClaudeMissing = iup.link{title=connectorUpdate.CLAUDE_LINK_TITLE, url=connectorUpdate.CLAUDE_DOWNLOAD_URL}

-- fhFileUtils behind connectorUpdate's fs interface.
local function claudeFs()
    local fhfu = require("fhFileUtils")
    return {
        listFolder = function(path)
            if not fhfu.folderExists(path) then return nil end
            local paths = {}
            for _, item in ipairs(fhfu.getFolderContents(path, false, false) or {}) do
                paths[#paths + 1] = item.path
            end
            return paths
        end,
        folderExists = function(path) return fhfu.folderExists(path) == true end,
        fileExists = function(path) return fhfu.fileExists(path) == true end,
        readFile = function(path)
            local handle = io.open(path, "rb")
            if not handle then return nil end
            local text = handle:read("a")
            handle:close()
            return text
        end,
    }
end

-- connectorUpdate.findClaudeAlias's result (nil when Claude Desktop is missing), and whether
-- it could be checked: false under Wine or on error.
local function claudeAlias()
    local okWine, isWine = pcall(function() return require("fhUtils").isWine() end)
    local localAppData = os.getenv("LOCALAPPDATA")
    if (okWine and isWine) or not localAppData then return nil, false end
    local ok, alias = pcall(function() return connectorUpdate.findClaudeAlias(localAppData, claudeFs()) end)
    if not ok then return nil, false end
    return alias, true
end

-- true/false on Windows; nil under Wine or when it can't be checked.
local function claudeDesktopFound()
    local alias, checked = claudeAlias()
    if not checked then return nil end
    return alias ~= nil
end

-- The installed Claude Desktop extension's version, false, or nil (connectorUpdate.installedConnection).
local function installedConnection()
    local ok, result = pcall(function()
        local alias = claudeAlias()
        return connectorUpdate.installedConnection({
            localAppData = os.getenv("LOCALAPPDATA"),
            appData = os.getenv("APPDATA"),
            packageFamily = alias and alias.packageFamily,
        }, claudeFs())
    end)
    if ok then return result end
    return nil
end

-- The Updates frame's second line: the Claude Desktop hint when it is missing, otherwise
-- the installed connection's version. Returns claudeDesktopFound(), or nil for another AI
-- client (nothing shown then).
local function refreshClaudeDesktopHint()
    -- Not `aiClient == "claude" and claudeDesktopFound() or nil`: that turns false into nil.
    local aiClient = currentAiClient()
    local claudeFound = nil
    if aiClient == "claude" then claudeFound = claudeDesktopFound() end
    local row, found = connectorUpdate.updatesRow(aiClient, claudeFound, installedConnection)
    lblClaudeMissing.title = row.hint
    lnkClaudeMissing.title = row.hintLink
    lblConnection.title = row.status
    lnkInstallBridge.title = row.installLink
    -- Labels keep the width from the last layout; an empty one is 0 wide and would clip
    -- new text, so lay the dialog out again.
    iup.Refresh(lblConnection)
    return found
end

-- Expands both ways, top-aligned: the label is sized once from its title at map time, so
-- without vertical expansion later, longer text (the marker line) is clipped at the bottom.
lblStatus.expand = "YES"
lblStatus.alignment = "ALEFT:ATOP"
-- Without an explicit expand this label maps at near-zero width and never grows to fit
-- text set into it later -- IUP sizes a label once, at map time, from whatever title it
-- had then.
lblTimeLeft.expand = "HORIZONTAL"

local dlg = iup.dialog{
    iup.vbox{
        -- Mode frame above the status text. The trailing iup.fill{} gives the frame a
        -- horizontally-expanding child so it stretches to the full dialog width --
        -- expand="HORIZONTAL" on the frame alone, and normalizesize, both left it at its
        -- natural (narrow) width.
        iup.frame{
            iup.hbox{radAccessMode, iup.fill{}},
            title="Mode", padding="8x8", expand="HORIZONTAL"
        },
        -- lblStatus soaks up any extra height, so the button row stays pinned to the
        -- bottom edge when the dialog is resized taller.
        lblStatus,
        -- lblTimeLeft rides alongside the buttons rather than owning its own row -- it's
        -- blank most of the time this dialog is on screen, and a dedicated row costs a
        -- full row height even while empty.
        iup.hbox{btnStart, btnStop, btnSettings, btnExit, lblTimeLeft, gap="10"},
        iup.frame{
            iup.vbox{
                iup.hbox{btnUpdate, iup.fill{}, lblVersion, alignment="ACENTER", margin="0x0"},
                iup.hbox{lblClaudeMissing, lnkClaudeMissing, iup.fill{}, lblConnection, lnkInstallBridge, gap="6", margin="0x0"},
                gap="6", margin="0x0"
            },
            title="Updates", padding="8x8", expand="HORIZONTAL"
        },
        margin="10x10", gap="10"
    },
    title="AI Connector",
    resize="YES", maxbox="NO", minbox="NO",
    bgcolor=STATUS_COLOR_STOPPED
}
-- Parent to FH's own window (per FH's help: "Ensuring your Window stays on top") rather
-- than a system-wide topmost -- this keeps the dialog above Family Historian specifically,
-- not above every other application on screen.
iup.SetAttribute(dlg, "NATIVEPARENT", fhGetContextInfo("CI_PARENT_HWND"))
-- lblStatus can later grow to 4 lines ("Listening.../Last request.../a version-mismatch
-- line/the changes-applied marker) but starts as a single short line ("Not listening.")
-- -- if MINSIZE below is captured from *that* rastersize, the dialog can never grow to fit
-- the 4-line case later (IUP doesn't auto-grow past a fixed MINSIZE), truncating the
-- status text. Seed a worst-case 4-line placeholder before mapping, purely so MINSIZE
-- reserves enough height/width, then reset it to the real initial text once MINSIZE is
-- captured. Widens/heightens the dialog's floor permanently (even when no mismatch is in
-- play), which is the deliberate trade-off here.
lblStatus.title = "Listening on 127.0.0.1:" .. portRange.LAST_PORT .. " (read-write)" ..
    "\nLast request handled at 00:00:00" ..
    "\nVersion mismatch: AI Connector 99.99.99 vs Family Historian Bridge 99.99.99 (major version differs)" ..
    "\n" .. sessionPolicy.changesAppliedMarker(99)
-- Map first so RASTERSIZE is populated, then use that as the floor for MINSIZE --
-- otherwise a user could resize the dialog small enough to push the Start/Stop buttons
-- off-screen.
dlg:map()
dlg.minsize = dlg.rastersize
lblStatus.title = notListening()
-- After MINSIZE is captured, so the hint's line is reserved even when it starts empty.
refreshClaudeDesktopHint()

-- Settings popup: Idle timeout, Privacy (two Privacy level dropdowns)
-- and Debug logging. Built once, shown modally via :popup() each time btnSettings is clicked
-- (rather than build/destroy per click) so currentPrivacySettings/currentDebugLogging can
-- always read the live widget values even while the popup itself is closed. No Cancel button --
-- whatever's selected when the popup closes (OK or the window's own X) is already live in
-- the widgets; there's nothing to revert.
local btnSettingsHelp = iup.button{title="Help", padding="4x4"}
local dlgSettings = iup.dialog{
    iup.vbox{
        -- The frames sit in their own vbox with normalizesize so all three take the widest
        -- one's width (expand="HORIZONTAL" alone didn't stretch them); the buttons stay
        -- outside it so they keep their natural size.
        iup.vbox{
            iup.frame{
                iup.hbox{
                    iup.label{title="Stop the session after"}, txtIdleTimeout,
                    iup.label{title="minutes of inactivity."},
                    gap="8", alignment="ACENTER"
                },
                title="Idle timeout", padding="8x8"
            },
            iup.frame{
                iup.vbox{
                    iup.label{title="You can limit what the AI assistant sees about people whose\n" ..
                        "Private or Living flag is set. Other people are not affected."},
                    iup.label{title="People flagged Private:"},
                    iup.hbox{lstPrivateVisibility, margin="8x0"},
                    iup.label{title="People flagged Living:"},
                    iup.hbox{lstLivingVisibility, margin="8x0"},
                    iup.label{title="⚠ Experimental. While access is limited,\nsome questions can't be answered."},
                    lnkPrivacyHelp,
                    gap="6"
                },
                title="Privacy: what the AI assistant can see", padding="8x8"
            },
            -- The inner vbox's margin gives the toggle breathing room -- the frame's own
            -- padding leaves it tight against the bottom border, and (x) indents it to
            -- line up with the labels, which IUP insets from the frame edge more than a
            -- bare toggle.
            iup.frame{
                iup.vbox{
                    iup.hbox{iup.label{title="The Family Historian Bridge runs in:"}, lstAiClient, gap="8", alignment="ACENTER"},
                    iup.label{title="See help for more details."},
                    gap="6"
                },
                title="AI client", padding="8x8"
            },
            iup.frame{iup.vbox{togDebugLogging, margin="16x4"}, title="Debug", padding="8x8"},
            gap="10", normalizesize="HORIZONTAL"
        },
        iup.hbox{iup.fill{}, btnSettingsOk, btnSettingsHelp, gap="10"},
        margin="10x10", gap="10"
    },
    title="Settings"
}
-- Parented to dlg (the main dialog), not FH's own window directly -- dlg is itself
-- NATIVEPARENT'd above FH, and a child also parented straight to FH could render behind dlg.
dlgSettings.parentdialog = dlg

-- A native message box owned by the main dialog, so it stays on top of it and centred over
-- it (iup.Alarm/iup.Message take no parent). buttons is "OK" or "YESNO"; returns true for
-- OK/Yes.
local function messageBox(title, text, buttons)
    local box = iup.messagedlg{
        title=title, value=text, buttons=buttons or "OK",
        dialogtype=(buttons == "YESNO") and "QUESTION" or "INFORMATION",
    }
    box.parentdialog = dlg
    box:popup(iup.CENTERPARENT, iup.CENTERPARENT)
    local response = box.buttonresponse
    box:destroy()
    return response == "1"
end

function btnSettingsOk:action()
    return iup.CLOSE
end

function btnSettingsHelp:action()
    iup.Help(SETTINGS_HELP_URL)
end

local function currentAccessMode()
    if readOnlyReason then return "read-only" end
    return togReadWrite.value == "ON" and "read-write" or "read-only"
end

-- Read live from the Settings popup's two dropdowns, same "live widget, not snapshotted"
-- pattern as currentAccessMode() above. privacyLevelValue maps iup.list's VALUE=="0" (nothing
-- selected) to "all": a nil level would skip runScript.lua's own default-to-"all" fallback
-- while still failing every =='all' check, so every script would run restricted.
local function currentPrivacySettings()
    return {
        privateVisibility = sessionPolicy.privacyLevelValue(lstPrivateVisibility.value),
        livingVisibility = sessionPolicy.privacyLevelValue(lstLivingVisibility.value),
    }
end

local function currentDebugLogging()
    return togDebugLogging.value == "ON"
end

-- Saves the dialog's current settings (sessionSettings.save) and sets settingsNote from the
-- result. idleTimeoutMinutes is the clamped minutes figure, not currentIdleTimeoutSeconds().
local function saveSettings()
    local privacySettings = currentPrivacySettings()
    -- The toggle, not currentAccessMode(): a stale readOnlyReason from a forced-read-only
    -- Session that has since stopped must not be remembered as the user's choice.
    local saved = sessionSettings.save({
        accessMode = togReadWrite.value == "ON" and "read-write" or "read-only",
        idleTimeoutMinutes = timeoutDisplay.clampMinutes(txtIdleTimeout.value),
        debugLogging = currentDebugLogging(),
        privateVisibility = privacySettings.privateVisibility,
        livingVisibility = privacySettings.livingVisibility,
        aiClient = currentAiClient(),
    }, GEDCOM_MODE)
    settingsNote = ((not saved) and SAVE_FAILED_NOTE) or (GEDCOM_MODE and GEDCOM_NOTE) or nil
end

-- Saves on close (OK or the window's X), not only at Start, so a level changed and then
-- Exited without starting is still remembered. Settings is only enabled while stopped.
function btnSettings:action()
    dlgSettings:popup(iup.CENTERPARENT, iup.CENTERPARENT)
    saveSettings()
    lblStatus.title = notListening()
    refreshClaudeDesktopHint()
end

-- The active debug-log session -- see debugLog.lua. Always a Session object once a Session
-- has started (never nil then), including when Debug logging is off: Session:logRunLua is a
-- no-op on a disabled session, so callers below never need to check this for nil.
local debugLogSession = nil

-- dlg's bgcolor while listening -- lives in sessionPolicy.lua so it's testable standalone
-- (this file can't be require()'d from a plain-lua test).
local statusColorForMode = sessionPolicy.statusColorForMode

-- Read live rather than snapshotted at Start, same as currentAccessMode() above — safe
-- because txtIdleTimeout is locked (active="NO") for the whole Session, just like
-- togReadOnly/togReadWrite.
local function currentIdleTimeoutSeconds()
    return timeoutDisplay.minutesToSeconds(timeoutDisplay.clampMinutes(txtIdleTimeout.value))
end

local function updateTimeLeftLabel(secondsLeft)
    lblTimeLeft.title = "Time left: " .. timeoutDisplay.formatSecondsRemaining(secondsLeft)
end

local timPoll = iup.timer{time=100, run="NO"}

-- Set just before ending the plugin on a genuine write-mode error (see action_cb below) --
-- checked once iup.MainLoop() returns, so the error can be re-raised at the top level,
-- uncaught. An error raised from inside a callback alone never reaches that far -- IUP's
-- own callback dispatch swallows it first. Ending the plugin this way (rather than just
-- Stopping the Session) only happens when a write-mode script's own rollback attempt
-- itself fails.
local pendingRethrow = nil

-- Session-scoped stack of committed read-write run_lua calls (see commitStack.lua): one
-- per commit, dropped by an UNDO request, never touched by a rolled-back call, reset at
-- Start (a fresh dialog/plugin load, same lifetime as every other module-level local here).
-- sessionLogHelper.setCommitCount is given the next serial (the optimistic "number this
-- pending call will carry") before every read-write call, since the true post-commit value
-- isn't known until after the script -- and any logActivity call inside it -- has already
-- run. Serials are monotonic: an undone commit's number is never reused.
local commits = commitStack.new()

-- Handshake requests: says READY once this request has reached the front of
-- the queue, then waits for the client's go-ahead (the script body for LUA/LUA_RO, a "GO"
-- line for UNDO). A client that already timed out has closed its socket, so the send or the
-- read fails and nothing runs. Returns the body (LUA: the script, UNDO: "GO"), or nil plus the
-- socket error ("closed" when the client is gone).
local function awaitClientAfterReady(client, request)
    if not client:send("READY\n") then return nil, "closed" end
    if request.kind ~= "lua" then
        local line, err = client:receive("*l")
        if line ~= "GO" then return nil, err or "closed" end
        return line
    end
    return client:receive(request.byteCount)
end

-- The status label's second line ("Last request handled at ..."), kept so the label can be
-- redrawn when only the assistants line changes.
local statusLine = ""

-- Redraws the status label from statusLine and the Session's current state; sets the title
-- only when its text changed, so the poll timer can call it every tick without flicker.
local function refreshStatus()
    local title = "Listening on 127.0.0.1:" .. listeningPort .. " (" .. currentAccessMode() .. ")" ..
        "\n" .. statusLine .. statusNotes()
    local changesMarker = sessionPolicy.changesAppliedMarker(commitStack.userCount(commits))
    if changesMarker then title = title .. "\n" .. changesMarker end
    if lblStatus.title ~= title then lblStatus.title = title end
end

local function setStatus(line)
    statusLine = line
    refreshStatus()
end

-- Tells the user (status label, and the debug log when on) that a stale request was skipped.
local function noteSkippedRequest(kind)
    debugLogSession:logSkipped(kind)
    setStatus("Skipped a stale " .. (kind == "lua" and "run_lua" or kind:upper()) .. " request at " ..
        os.date("%H:%M:%S") .. ": its client had already given up.")
end

-- Writes the AI Connector's own entries (toWrite) to the Session note and commits them on
-- their own, as a connectorNote commit recording noteLines (every such entry the note then
-- holds), so they are never an undoable Commit and the commit-count cross-check stays in step.
-- create: start the note when there is none. Returns "written", "none" (no note to write to),
-- or "discarded" (the write failed and was discarded safely); or nil and the problem when a
-- failed entry could not be discarded safely and the tree can no longer be trusted.
local function commitConnectorEntries(toWrite, noteLines, create)
    local ok, appended = pcall(sessionLogHelper.logConnectorEntries, toWrite, { create = create })
    if ok and not appended then return "none" end
    -- Discarding goes through discardPending: the write may have thrown before writing
    -- anything, and a bare rollback would then undo one more commit.
    if ok and pcall(fhTransaction.commit) then
        commitStack.push(commits, "connectorNote", { lines = noteLines })
        sessionLogHelper.markNoteCommitted()
        return "written"
    end
    local discarded, problem = fhTransaction.discardPending()
    if not discarded then return nil, problem end
    sessionLogHelper.recoverAfterRollback()
    return "discarded"
end

-- Message for a Connector note entry that could not be discarded safely: the plugin then ends.
local function unsafeDiscardMessage(what, problem)
    return what .. " could not be discarded safely: " .. problem ..
        ". The AI Connector has closed so that Family Historian can offer to undo its " ..
        "changes; tell the user, who must reopen it to continue"
end

-- Logs a write reservation event to the Session note (read-write Sessions only, starting the
-- note if needed). Returns an error to re-raise, ending the plugin, when the entry could not
-- be discarded safely.
local function logReservationEvent(event)
    if not event or currentAccessMode() ~= "read-write" then return nil end
    local toWrite = { { text = writeReservation.logText(event) } }
    local noteLines = commitStack.connectorLines(commits)
    noteLines[#noteLines + 1] = toWrite[1]
    local outcome, problem = commitConnectorEntries(toWrite, noteLines, true)
    if not outcome then return unsafeDiscardMessage("the write reservation note entry", problem) end
    return nil
end

-- Handles one UNDO request: rolls back the newest n committed calls, resyncs the Session
-- note, and (when a note exists) appends and commits "undone commit N" entries, writing
-- again any earlier ones the rollback removed. clientId, token: the asking assistant and the
-- reservation token it sent; only its own commits are undone (commitStack.undo). Returns the response table, plus an error to
-- re-raise (ending the plugin, ADR 0005) when a failed note entry could not be discarded
-- safely and the tree can no longer be trusted.
local function handleUndo(count, clientId, token)
    if currentAccessMode() ~= "read-write" then
        return { error = "this Session is read-only, so there are no committed changes to undo" }
    end
    local now = os.time()
    local result = commitStack.undo(commits, count, fhTransaction.stepBack, {
        client = clientId,
        token = token,
        othersActive = #writeReservation.others(reservations, clientId, now) > 0,
        nameOf = function(owner) return writeReservation.nameOf(reservations, owner) end,
    })
    -- Not result.undone itself: logConnectorEntries stamps its entries with the time/tag they were written with.
    local reported = {}
    for i, entry in ipairs(result.undone) do reported[i] = { commit = entry.commit, actions = entry.actions } end
    local response = {
        undone = reported,
        remaining = result.remaining,
        remainingCount = result.remainingCount,
        noteEntry = false,
        error = result.error,
        incomplete = result.incomplete,
    }
    if #result.undone == 0 then return response end

    -- The rollback also undid the note's own entries for those commits (and the note
    -- itself, if one of them created it), so resync the cached note state with the disk.
    -- The rollbacks have already happened, so a failed resync must still answer the request.
    local resynced, resyncError = pcall(function()
        if result.noteCreationUndone then
            sessionLogHelper.resetNote()
        else
            sessionLogHelper.recoverAfterRollback()
        end
    end)
    if not resynced then
        response.error = (response.error and (response.error .. "; ") or "")
            .. "the Session note could not be resynced after the rollback: " .. tostring(resyncError)
        response.incomplete = true
    end
    -- After a failed or disagreeing step FH's state is uncertain: don't add a commit on top.
    if response.error then return response end

    -- The rollback also took out "undone" lines written by undo commits it passed over: write
    -- those again ahead of this undo's own, and keep the whole list on the new undo commit.
    local toWrite, noteLines = commitStack.connectorNoteLines(result)
    -- Undoing the commit that created the note removed the note itself: start it again so the
    -- undo history survives.
    local outcome, problem = commitConnectorEntries(toWrite, noteLines, result.noteCreationUndone)
    if not outcome then
        response.error = unsafeDiscardMessage("the undo note entry", problem)
        response.incomplete = true
        response.writeSessionRolledBack = true
        return response, response.error
    end
    response.noteEntry = outcome == "written"
    return response, nil
end

-- Records the request's client (when it says which) in the Session's assistants table. A
-- newcomer may give the assistant already mid-job an automatic hold, logged here. Returns an
-- error to re-raise when that log entry could not be discarded safely.
local function touchClient(request)
    if not request.client then return nil end
    return logReservationEvent(writeReservation.touch(reservations, request.client, request.assistant, os.time(),
        request.reservation))
end

-- Bodyless requests that change the Session's state: UNDO, RESERVE, RELEASE.
local SESSION_COMMANDS = { undo = true, reserve = true, release = true }

-- Handles a RESERVE or RELEASE request. Returns the response table, plus an error to re-raise
-- when the log entry could not be discarded safely.
local function handleReservation(request)
    local now = os.time()
    local reserving = request.kind == "reserve"
    if reserving and currentAccessMode() ~= "read-write" then
        return { error = "this Session is read-only, so there is no writing to reserve" }
    end
    local event, refusal
    if reserving then
        event, refusal = writeReservation.reserve(reservations, request.client, request.job, now, request.reservation)
    else
        event, refusal = writeReservation.release(reservations, request.client, now, request.reservation)
    end
    if not event then return { error = refusal } end
    local rethrowErr = logReservationEvent(event)
    if rethrowErr then return { error = rethrowErr, writeSessionRolledBack = true }, rethrowErr end
    if reserving then
        -- The stored token, which a reserve again keeps: the one later requests must carry.
        return { reserved = true, job = event.job, leaseSeconds = writeReservation.LEASE_SECONDS,
            reservation = reservations.holder.token }
    end
    return { released = true, job = event.job }
end

-- Ends the plugin with err uncaught once MainLoop returns, so FH's own auto-undo can act.
-- A callback's return value.
local function endPluginWith(err)
    pendingRethrow = err
    btnStop:action()
    return iup.CLOSE
end

-- Request framing: the bridge reads one line first, parsed by requestFraming.lua.
--   STOP           -- ends the Session immediately, same as clicking Stop.
--   LUA <n>        -- followed by exactly n bytes: the script body, read via receive(n).
--                     Runs under the Session's own current Access mode.
--   LUA_RO <n>     -- same, but forces the Read-only sandbox regardless of the Session's
--                     Access mode (used exclusively by describe_project).
--   UNDO <n>       -- no body. Rolls back the newest n committed read-write calls.
--   RESERVE / RELEASE -- no body. Take or give up the write reservation.
--   VERSION <v>    -- no body. Replies with this Bridge's own version and current Access
--                     mode, compares the version against the server's, surfacing a
--                     mismatch via currentVersionWarning rather than the LUA/LUA_RO
--                     response shape.
function timPoll:action_cb()
    if not server then return end

    -- Auto-Stop rule lives in sessionPolicy.lua so it's testable standalone.
    if sessionPolicy.shouldAutoStopForIdle(lastActivityTime, currentIdleTimeoutSeconds(), os.time()) then
        return btnStop:action("the Session timed out after no requests for " ..
            math.floor(currentIdleTimeoutSeconds() / 60) .. " minutes")
    end

    -- Live countdown -- updated every poll tick, not just when a request arrives, so it
    -- counts down even while idle.
    if lastActivityTime then
        updateTimeLeftLabel(currentIdleTimeoutSeconds() - (os.time() - lastActivityTime))
    end

    -- A write reservation whose holder has gone silent ends here, between requests.
    local expired = writeReservation.expire(reservations, os.time())
    if expired then
        local rethrowErr = logReservationEvent(expired)
        if rethrowErr then return endPluginWith(rethrowErr) end
    end
    -- An ended reservation or an assistant going inactive changes the assistants line.
    refreshStatus()

    local client = server:accept()
    if not client then return end

    client:settimeout(5)
    local header = client:receive("*l")
    if not header then
        client:close()
        return
    end

    local request = requestFraming.parse(header)
    if not request then
        -- malformed framing, not an accepted request — doesn't reset the idle timer
        client:send(json.encode({ error = "expected STOP or LUA <n>" }) .. "\n")
        client:close()
        return
    end

    if request.kind == "stop" then
        lastActivityTime = os.time()
        lastRequestHandledTime = lastActivityTime
        client:send("STOPPING\n")
        client:close()
        -- treat a socket STOP the same as clicking the Stop button
        return btnStop:action("an assistant sent STOP")
    end

    -- Not an AI request: answered without touching the idle timer.
    if request.kind == "peer" then
        client:send(json.encode({ gedcomFile = fhGetContextInfo("CI_GEDCOM_FILE") or "",
            accessMode = currentAccessMode() }) .. "\n")
        client:close()
        return
    end

    if serverMismatchError and (SESSION_COMMANDS[request.kind]
        or (request.kind == "lua" and not request.forceReadOnly)) then
        client:send(json.encode({ error = serverMismatchError }) .. "\n")
        client:close()
        return
    end

    if SESSION_COMMANDS[request.kind] then
        if request.handshake and not awaitClientAfterReady(client, request) then
            client:close()
            return noteSkippedRequest(request.kind)
        end
        lastActivityTime = os.time()
        lastRequestHandledTime = lastActivityTime
        local rethrowErr = touchClient(request)
        local response
        if not rethrowErr then
            if request.kind == "undo" then
                local refusal = writeReservation.writeRefusal(reservations, request.client, os.time(),
                    request.reservation)
                if refusal then
                    response = { error = refusal }
                else
                    sessionLogHelper.setAssistant(request.assistant)
                    response, rethrowErr = handleUndo(request.count, request.client, request.reservation)
                end
            else
                response, rethrowErr = handleReservation(request)
            end
        else
            response = { error = rethrowErr, writeSessionRolledBack = true }
        end
        client:send(json.encode(response) .. "\n")
        client:close()
        -- Same send-then-rethrow ending as a failed run_lua rollback (see the end of this
        -- function).
        if rethrowErr ~= nil then return endPluginWith(rethrowErr) end
        fhUpdateDisplay()
        setStatus("Last request handled at " .. os.date("%H:%M:%S"))
        return
    end

    if request.kind == "version" then
        -- Not activity: the server sends VERSION to every AI Connector on each call, to find
        -- the one it wants, so counting it would keep every idle Session from timing out.
        local severity = versionCompare.compare(BRIDGE_VERSION, request.serverVersion)
        -- also reports the Session's real Access mode, so the server's describe_project
        -- bridgeState can surface it without a second connection.
        -- project and port let the server tell apart several running instances.
        -- clients: requests may carry client=/assistant=, and RESERVE/RELEASE exist;
        -- reservationTokens: they may also carry reservation=;
        -- assistants/reservation let each Family Historian Bridge tell its assistant about others.
        local presence = writeReservation.status(reservations, os.time())
        client:send(json.encode({ version = BRIDGE_VERSION, accessMode = currentAccessMode(),
            privacySettings = currentPrivacySettings(), handshake = true,
            project = fhGetContextInfo("CI_PROJECT_NAME") or "", port = listeningPort,
            readOnlyReason = readOnlyReason, clients = true, reservationTokens = true,
            assistants = presence.assistants,
            reservation = presence.reservation }) .. "\n")
        client:close()
        if severity == "match" then
            currentVersionWarning = nil
            serverMismatchError = nil
        else
            local fix = severity == "block"
                and "This AI Connector is older than the Family Historian Bridge. In the AI Connector, click Stop, then Check for updates."
                or "The Family Historian Bridge is older than this AI Connector. In the AI Connector, click Stop, then Check for updates."
            currentVersionWarning = "\nVersion mismatch: AI Connector " .. BRIDGE_VERSION .. " vs Family Historian Bridge " ..
                request.serverVersion .. ". Claude's requests are refused. " .. fix
            serverMismatchError = "The AI Connector (v" .. BRIDGE_VERSION .. ") does not match the Family Historian Bridge (v" ..
                request.serverVersion .. "), so the AI Connector refuses this request. " .. fix
        end
        return
    end


    local script
    if request.handshake then
        local readError
        script, readError = awaitClientAfterReady(client, request)
        if not script then
            if readError ~= "closed" then
                client:send(json.encode({ error = "expected " .. request.byteCount .. " script bytes but the read failed (timeout or connection closed early)" }) .. "\n")
                client:close()
                return
            end
            client:close()
            return noteSkippedRequest("lua")
        end
    end

    lastActivityTime = os.time()
    lastRequestHandledTime = lastActivityTime

    script = script or client:receive(request.byteCount)
    if not script then
        client:send(json.encode({ error = "expected " .. request.byteCount .. " script bytes but the read failed (timeout or connection closed early)" }) .. "\n")
        client:close()
        return
    end

    -- Registering the client may log an automatic hold, committed before the script runs.
    local touchErr = touchClient(request)
    if touchErr then
        client:send(json.encode({ error = touchErr, writeSessionRolledBack = true }) .. "\n")
        client:close()
        return endPluginWith(touchErr)
    end

    local accessMode = requestFraming.resolveAccessMode(request, currentAccessMode())
    -- With two or more assistants active, writing needs the write reservation.
    local writeBlocked = accessMode == "read-write"
        and writeReservation.writeRefusal(reservations, request.client, os.time(), request.reservation) or nil
    -- Optimistic count-so-far, set before the script runs so a logActivity call inside it
    -- reports the right total -- see the commits comment above. Harmless to set on
    -- every call regardless of access mode: sessionLogHelper.logActivity only ever runs
    -- during a read-write call anyway (sandbox.lua only wires fhBridge.logActivity through
    -- then), and a read-only call never reaches it.
    sessionLogHelper.setCommitCount(commitStack.nextSerial(commits))
    local hadNote = sessionLogHelper.getNotePtr() ~= nil
    sessionLogHelper.setAssistant(request.assistant)
    -- forceReadOnly (describe_project/install_fh_plugin's fixed, internal scripts) always
    -- gets unfiltered "all"/"all" privacySettings, never the Session's actual restriction:
    -- these scripts are fixed source reviewed as part of this bridge, and describe_project's
    -- census needs the raw fh* reads a restricted env blocks (ADR 0047).
    local sessionVisibility = currentPrivacySettings()
    local privacySettings = not request.forceReadOnly and sessionVisibility or nil
    -- User project modules are user-supplied: sandbox.lua's listing won't load them in an
    -- unfiltered env while the Session is restricted.
    local modules = userModules.foldersFromFH()
    modules.sessionVisibility = sessionVisibility
    local response, rethrowErr, transactionResult =
        runScript.run(script, accessMode, privacySettings, modules, writeBlocked)
    client:send(response .. "\n")
    client:close()

    if transactionResult == "committed" then
        commitStack.push(commits, "run", {
            actions = sessionLogHelper.takeActions(),
            createdNote = not hadNote and sessionLogHelper.getNotePtr() ~= nil,
            client = request.client,
            token = writeReservation.heldToken(reservations, request.client, request.reservation),
        })
        if request.client then writeReservation.recordCommit(reservations, request.client, os.time()) end
        -- Tells sessionLogHelper this call's note writes (if any) are now durable, so a
        -- later rollback in this Session knows the note itself survives rather than having
        -- been created in that later, uncommitted call. See noteConfirmed's own comment.
        sessionLogHelper.markNoteCommitted()
    elseif transactionResult == "rolledback" then
        -- Resyncs this module's cached note state with what the rollback actually left on
        -- disk -- either the existing note's buffer (if it was already committed), or a
        -- clean slate for a brand-new note next call (if the rollback undid the note's own
        -- creation too). See sessionLogHelper.recoverAfterRollback's own comment.
        sessionLogHelper.recoverAfterRollback()
    end

    -- Only a plain "LUA <n>" request is run_lua's own -- "LUA_RO <n>"
    -- (describe_project/install_fh_plugin's fixed, internal scripts) is never logged.
    if debugLogSession and not request.forceReadOnly then
        debugLogSession:logRunLua(script, response, currentAccessMode())
    end

    -- Give FH a chance to redraw anything a write script changed -- unconditional,
    -- regardless of access mode or whether this particular script actually wrote
    -- anything: cheap when nothing changed, per fhUpdateDisplay's own docs.
    fhUpdateDisplay()

    dlg.bgcolor = statusColorForMode(currentAccessMode())
    setStatus("Last request handled at " .. os.date("%H:%M:%S"))

    -- Send-then-rethrow: a write-mode runtime error is already reported to the client
    -- above. To give FH's own auto-undo an actual chance to fire, the whole plugin has to
    -- end with the error uncaught -- ending the network side the same way a manual Stop
    -- does, then returning iup.CLOSE (the documented way a callback ends iup.MainLoop())
    -- so the code below can re-raise pendingRethrow once MainLoop() returns, truly at the
    -- top level. The Session does not survive this -- the user has to reopen the plugin to
    -- start a new one.
    if rethrowErr ~= nil then return endPluginWith(rethrowErr) end
end

function btnStart:action()
    local bindErr
    server, listeningPort, bindErr = portRange.bindFirstFree(socket, "127.0.0.1")
    if not server then
        dlg.bgcolor = STATUS_COLOR_ERROR
        lblStatus.title = "Failed to bind any of ports " .. portRange.describe() .. ":\n" .. tostring(bindErr)
        return
    end
    server:settimeout(0)
    lastActivityTime = os.time()
    currentVersionWarning = nil
    readOnlyReason = nil
    serverMismatchError = nil
    commits = commitStack.new()
    reservations = writeReservation.new()
    fhTransaction.startSession()
    -- After the bind above has succeeded, never for a failed Start.
    saveSettings()
    -- After the save above, so the toggle the user chose is what's remembered.
    local otherPorts = {}
    for port = portRange.FIRST_PORT, portRange.LAST_PORT do
        if port ~= listeningPort then otherPorts[#otherPorts + 1] = port end
    end
    local clash = peerCheck.findClash(socket, jsonDecode.decode, fhGetContextInfo("CI_GEDCOM_FILE") or "", otherPorts)
    if clash then
        readOnlyReason = peerCheck.message(clash)
        togReadOnly.value = "ON"
    end
    -- CI_PROJECT_PUBLIC_FOLDER queried once here, not re-queried per script.
    -- debugLog.start is itself a no-op (a disabled session) when Debug logging is off.
    debugLogSession = debugLog.start(currentDebugLogging(), fhGetContextInfo("CI_PROJECT_PUBLIC_FOLDER"), currentAccessMode())
    timPoll.run = "YES"
    btnStart.active = "NO"
    btnStop.active = "YES"
    togReadOnly.active = "NO"
    togReadWrite.active = "NO"
    btnSettings.active = "NO"
    btnUpdate.active = "NO"
    txtIdleTimeout.active = "NO"
    updateTimeLeftLabel(currentIdleTimeoutSeconds())
    dlg.bgcolor = statusColorForMode(currentAccessMode())
    setStatus("Waiting for a connection...")
end

-- Shared by btnStop, Exit and the window's X so the socket/timer teardown can't drift
-- between the three. Only the socket/timer/activity state; the "return dialog to
-- Start-ready" UI reset stays in btnStop:action() below, since it's meaningless when the
-- dialog is about to close rather than staying open.
local function stopSessionIfRunning(reason)
    -- A reservation still held is logged as interrupted, never once the tree can't be trusted.
    local ended = server and writeReservation.endSession(reservations, reason or "the Session stopped")
    if ended and pendingRethrow == nil then
        pendingRethrow = logReservationEvent(ended)
    end
    timPoll.run = "NO"
    if server then
        server:close()
        server = nil
    end
    lastActivityTime = nil
    lastRequestHandledTime = nil
    debugLogSession = nil
end

-- reason: for the log entry of a reservation this interrupts (IUP's own click passes none).
function btnStop:action(reason)
    stopSessionIfRunning(reason)
    btnStart.active = "YES"
    btnStop.active = "NO"
    togReadOnly.active = "YES"
    togReadWrite.active = "YES"
    btnSettings.active = "YES"
    btnUpdate.active = "YES"
    txtIdleTimeout.active = "YES"
    lblTimeLeft.title = ""
    dlg.bgcolor = STATUS_COLOR_STOPPED
    lblStatus.title = notListening()
    -- Logging an interrupted reservation failed unsafely: end the plugin (see endPluginWith).
    if pendingRethrow ~= nil then return iup.CLOSE end
end

-- Real FH/Windows side effects for connectorUpdate.run. os.execute takes the ANSI code page,
-- so the command is converted from the plugin's UTF-8.
local function connectorUpdateDeps()
    local workFolder = fhGetPluginDataFileName("CURRENT_USER", true)
    local userProfile = os.getenv("USERPROFILE")
    local downloadsFolder = userProfile and (userProfile .. "\\Downloads") or workFolder
    return {
        ownVersion = BRIDGE_VERSION,
        pluginPath = connectorUpdate.ownPluginPath(fhGetContextInfo("CI_APP_DATA_FOLDER"), fhGetContextInfo("CI_PLUGIN_NAME")),
        isWine = require("fhUtils").isWine(),
        claudeDesktopFound = refreshClaudeDesktopHint(),
        installedBridge = installedConnection(),
        aiClient = currentAiClient(),
        downloadsPath = function(name) return downloadsFolder .. "\\" .. name end,
        workPath = function(name) return workFolder .. "\\" .. name end,
        download = function(url, path)
            local command, reason = connectorUpdate.curlCommand(url, path)
            if not command then return nil, reason end
            os.remove(path)
            local ok, _, code = os.execute(fhConvertUTF8toANSI(command))
            if not ok then return nil, "curl exit code " .. tostring(code) end
            return true
        end,
        readFile = function(path)
            local handle = io.open(path, "rb")
            if not handle then return nil end
            local text = handle:read("a")
            handle:close()
            return text
        end,
        confirm = function(question)
            return messageBox("Update AI Connector", connectorUpdate.wrap(question), "YESNO")
        end,
        openMcpb = function(path)
            local alias = claudeAlias()
            local exe = alias and alias.name or connectorUpdate.CLAUDE_ALIASES[1]
            local ok, code, text = fhShellExecute(exe, '"' .. path .. '"')
            if ok then return true end
            return nil, text or ("error " .. tostring(code))
        end,
        status = function(text)
            lblStatus.title = text
            iup.Redraw(dlg, 1)
        end,
    }
end

function btnUpdate:action()
    btnStart.active = "NO"
    btnSettings.active = "NO"
    btnUpdate.active = "NO"
    -- Deps built inside the pcall too, so a failure there still re-enables the buttons.
    local ok, result = pcall(function() return connectorUpdate.run(connectorUpdateDeps()) end)
    if not ok then
        result = { message = "The update stopped unexpectedly: " .. tostring(result), openUrl = connectorUpdate.PAGE_URL }
    end
    btnStart.active = "YES"
    btnSettings.active = "YES"
    btnUpdate.active = "YES"
    lblStatus.title = notListening()
    if result.message then messageBox("Update AI Connector", connectorUpdate.wrap(result.message)) end
    if result.openUrl then iup.Help(result.openUrl) end
    -- This plugin's file now holds the new version; the code running here is the old one.
    if result.bridgeReplaced then return iup.CLOSE end
    refreshClaudeDesktopHint()
end

-- A link's DEFAULT return opens its url, so anything but CLOSE is IGNORE.
function lnkInstallBridge:action()
    if btnUpdate.active == "NO" then
        messageBox("Install the Family Historian Bridge", "Click Stop first, then click this link again.")
        return iup.IGNORE
    end
    return (btnUpdate:action() == iup.CLOSE) and iup.CLOSE or iup.IGNORE
end

-- Exit and the window's X both funnel through here. Confirms only when a Session is
-- running and the last request was handled within RECENT_ACTIVITY_CONFIRM_SECONDS --
-- otherwise closes straight away, silently. Returns false (and leaves the Session
-- untouched) if the user declines the prompt.
local function confirmAndStopSession()
    -- Freshness-confirm rule lives in sessionPolicy.lua so it's testable standalone.
    -- `server ~= nil` is this file's own "is a Session running" check.
    if sessionPolicy.shouldConfirmBeforeExit(server ~= nil, lastRequestHandledTime, os.time(), RECENT_ACTIVITY_CONFIRM_SECONDS) then
        if not messageBox("Confirm Exit", "A request was just handled -- close anyway?", "YESNO") then
            return false
        end
    end
    stopSessionIfRunning("the AI Connector was closed")
    return true
end

function btnExit:action()
    if confirmAndStopSession() then
        return iup.CLOSE
    end
end

function dlg:close_cb()
    if confirmAndStopSession() then
        return iup.CLOSE
    end
    return iup.IGNORE
end

dlg:show()
if (iup.MainLoopLevel() == 0) then
    iup.MainLoop()
end
-- dlgSettings.parentdialog = dlg (above) makes IUP cascade-destroy dlgSettings and its
-- children as part of destroying dlg -- an explicit dlgSettings:destroy() here would hit an
-- already-destroyed C handle ("destroyed iupHandle in C but not in Lua", confirmed live).
dlg:destroy()

-- Show this plugin load's log note on close (FH 8 beta's fhOutputNote): only when
-- logActivity actually created one, no write-mode error is about to trigger FH's own
-- rollback prompt (ADR 0005 -- that undoes this whole plugin load's writes, including the
-- note itself, so popping it first would be wrong), and FH's own major version supports
-- fhOutputNote (FH-8-beta-only). fhGetAppVersion() returns its 3 version numbers as
-- separate return values, not a dotted string, so only the first (the major) is read here.
local sessionNotePtr = sessionLogHelper.getNotePtr()
local appVersionMajor = fhGetAppVersion()
if sessionNotePtr ~= nil and pendingRethrow == nil and appVersionMajor ~= nil and appVersionMajor >= 8 then
    fhOutputNote(sessionNotePtr)
end

-- Re-raise a write-mode script's error here, past every other statement in this file,
-- genuinely uncaught.
if pendingRethrow ~= nil then
    error(pendingRethrow)
end
