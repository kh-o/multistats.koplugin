--[[--
Multi stats: share a summary of your KOReader reading statistics with a
friend through a Dropbox app folder, and view theirs.

Scope guard: this plugin only READS statistics.sqlite3 (opened read-only),
keeps its own settings in settings/multistats.lua and its cache in
settings/multistats/, and talks only to its own Dropbox app folder. It does
not call into, patch or reconfigure any other plugin.

@module koplugin.multistats
--]]--

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local Dates = require("multistats/dates")
local Dropbox = require("multistats/dropbox")
local Guard = require("multistats/guard")
local StatsDB = require("multistats/statsdb")
local Sync = require("multistats/sync")
local Text = require("multistats/text")

local VERSION = "0.1.2"
local SETUP_FILE = "multistats-setup.txt"

local MultiStats = WidgetContainer:extend{
    name = "multistats",
    is_doc_only = false,
}

-- KOReader creates a new plugin instance for every FileManager / ReaderUI.
-- Settings, sync state and the open view are shared across instances through
-- this module-level table, so instances never hold stale copies.
local shared = {}

-- Errors in callbacks, scheduled jobs and painting are not sandboxed by
-- KOReader; these route them to the log (and a short notice) instead.
local function logError(label, err)
    logger.warn("MultiStats: error in", label, err)
end

local function showError(label, err)
    logError(label, err)
    UIManager:show(InfoMessage:new{
        text = _("Multi stats ran into a problem and stopped that action. The rest of KOReader is unaffected."),
    })
end

local function guarded(label, fn) return Guard.wrap(label, fn, showError) end
local function quiet(label, fn) return Guard.wrap(label, fn, logError) end
local function safeButtons(rows) return Guard.wrapItems(rows, "dialog", showError) end

-- Adapters ------------------------------------------------------------------

local function fileExists(path)
    return lfs.attributes(path, "mode") == "file"
end

local function makeFs()
    return {
        read = function(path)
            local f = io.open(path, "rb")
            if not f then return nil end
            local data = f:read("*a")
            f:close()
            return data
        end,
        write = function(path, data)
            local tmp = path .. ".tmp"
            local f = io.open(tmp, "wb")
            if not f then return false end
            local ok = f:write(data)
            f:close()
            if not ok then os.remove(tmp) return false end
            return os.rename(tmp, path) and true or false
        end,
        remove = function(path) os.remove(path) end,
        mkdir = function(path)
            if lfs.attributes(path, "mode") ~= "directory" then lfs.mkdir(path) end
        end,
    }
end

local function makeStore(path)
    local settings = LuaSettings:open(path)
    return {
        get = function(_, k) return settings:readSetting(k) end,
        set = function(_, k, v)
            if v == nil then settings:delSetting(k) else settings:saveSetting(k, v) end
        end,
        flush = function() settings:flush() end,
        reread = function(_, k) return LuaSettings:open(path):readSetting(k) end,
        wipe = function()
            os.remove(path)
            os.remove(path .. ".old")
            settings = LuaSettings:open(path)
        end,
    }
end

-- HTTPS request through KOReader's LuaSocket/LuaSec stack, with short timeouts
-- so a bad connection never freezes the UI for long.
local function httpRequest(req)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local sink = {}
    local headers = req.headers or {}
    local body = req.body
    if body then headers["Content-Length"] = tostring(#body) end
    socketutil:set_timeout(8, 20)
    local ok, code = pcall(function()
        return socket.skip(1, http.request{
            url = req.url,
            method = req.method or "GET",
            headers = headers,
            source = body and ltn12.source.string(body) or nil,
            sink = socketutil.table_sink(sink), -- enforces the total timeout
        })
    end)
    socketutil:reset_timeout()
    if not ok or type(code) ~= "number" then
        logger.dbg("MultiStats: request failed", req.url, code)
        return nil
    end
    return code, table.concat(sink)
end

-- Plugin ----------------------------------------------------------------------

local function getShared()
    if shared.sync then return shared end
    local settings_dir = DataStorage:getSettingsDir()
    local json = require("dkjson")
    shared.json = json
    shared.settings_path = settings_dir .. "/multistats.lua"
    shared.store = makeStore(shared.settings_path)
    shared.sync = Sync.new{
        store = shared.store,
        fs = makeFs(),
        json = json,
        cache_dir = settings_dir .. "/multistats",
        version = VERSION,
        dropbox = function(creds)
            return Dropbox.new{
                app_key = creds.app_key, app_secret = creds.app_secret, refresh_token = creds.refresh_token,
                request = httpRequest, json = json, base64 = require("ffi/sha2").bin_to_base64,
            }
        end,
        stats = function()
            local SQ3 = require("lua-ljsqlite3/init")
            return StatsDB.read(settings_dir .. "/statistics.sqlite3", SQ3, fileExists)
        end,
        clock = os.time,
        tz = Dates.tzOffsetMin,
    }
    return shared
end

function MultiStats:init()
    local sh = getShared()
    self.store = sh.store
    self.sync = sh.sync
    -- lets Plugin Manager's "delete settings" remove our settings file
    self.settings_file = sh.settings_path
    if not sh.setup_checked then
        sh.setup_checked = true -- once per KOReader run, not per book opened
        self:importSetupFile()
    end
    self.ui.menu:registerToMainMenu(self)
end

function MultiStats:importSetupFile()
    local path = DataStorage:getDataDir() .. "/" .. SETUP_FILE
    local result = self.sync:importSetup(path, Text.parseSetup)
    if result == "not_removed" then
        UIManager:show(InfoMessage:new{
            text = T(_("Multi stats: Dropbox is set up, but %1 couldn't be deleted. Please delete it from the koreader folder."),
                SETUP_FILE),
        })
    elseif result == "imported" then
        logger.info("MultiStats: imported Dropbox setup file")
        UIManager:show(InfoMessage:new{
            text = _("Multi stats: Dropbox is set up. The setup file was deleted from the device."),
            timeout = 4,
        })
    elseif result == "invalid" then
        UIManager:show(InfoMessage:new{
            text = T(_("Multi stats: %1 is missing app_key, app_secret or refresh_token. Please fix it and restart KOReader."),
                SETUP_FILE),
        })
    end
end

function MultiStats:isAuto()
    return self.store:get("auto_sync") ~= false
end

function MultiStats:addToMainMenu(menu_items)
    menu_items.multistats = {
        text = _("Multi stats"),
        sorting_hint = "tools",
        sub_item_table = Guard.wrapItems({
            {
                text = _("View friends' stats"),
                callback = function() self:showFriends() end,
            },
            {
                text = _("View my shared stats"),
                callback = function() self:showMine() end,
            },
            {
                text = _("Sync now"),
                callback = function() self:syncNow() end,
                separator = true,
            },
            {
                text_func = function()
                    local _id, name = self.sync:identity()
                    return T(_("Your name: %1"), name or _("not set"))
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    self:askName(function() touchmenu_instance:updateItems() end)
                end,
            },
            {
                text_func = function()
                    if not self.sync:creds() then return _("Dropbox: not set up") end
                    if self.store:get("auth_error") then return _("Dropbox: needs reconnecting") end
                    return _("Dropbox: connected")
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    self:dropboxMenu(function() touchmenu_instance:updateItems() end)
                end,
            },
            {
                text = _("Sync automatically when Wi-Fi is on"),
                checked_func = function() return self:isAuto() end,
                callback = function()
                    self.store:set("auto_sync", not self:isAuto())
                    self.store:flush()
                end,
            },
            {
                text_func = function()
                    local last = self.store:get("last_sync")
                    return last and T(_("Last synced: %1"), Text.ago(os.time() - last)) or _("Never synced")
                end,
                enabled_func = function() return false end,
            },
        }, "menu", showError),
    }
end

-- Name ------------------------------------------------------------------------

function MultiStats:askName(done)
    local _id, current = self.sync:identity()
    local dialog
    dialog = InputDialog:new{
        title = _("Your name"),
        description = _("Shown to your friends. Letters and numbers work best."),
        input = current or "",
        buttons = safeButtons{ {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            {
                text = _("Save"), is_enter_default = true,
                callback = function()
                    local name = dialog:getInputText():gsub("^%s+", ""):gsub("%s+$", "")
                    local id = Text.nameToId(name)
                    if not id then
                        UIManager:show(InfoMessage:new{ text = _("Please use at least one letter or number.") })
                        return
                    end
                    UIManager:close(dialog)
                    local old_id = self.store:get("id")
                    self.store:set("name", name)
                    self.store:set("id", id)
                    if old_id ~= id then
                        -- the next sync removes the file published under the old name
                        if old_id and self.store:get("claimed") then self.store:set("old_id", old_id) end
                        self.store:set("claimed", nil)
                    end
                    self.store:flush()
                    if done then done() end
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Dropbox credentials ---------------------------------------------------------

function MultiStats:dropboxMenu(done)
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("Copy %1 into the koreader folder over USB and restart KOReader, or enter the values by hand."),
            SETUP_FILE),
        buttons = safeButtons{
            { { text = _("Enter values by hand"), callback = function()
                UIManager:close(dialog)
                self:enterCredentials(done)
            end } },
            { { text = _("Forget Dropbox credentials"), enabled = self.sync:creds() ~= nil, callback = function()
                UIManager:close(dialog)
                UIManager:show(ConfirmBox:new{
                    text = _("Remove the Dropbox credentials from this device?"),
                    ok_text = _("Remove"),
                    ok_callback = guarded("forget", function()
                        self.store:set("dropbox", nil)
                        self.store:set("auth_error", nil)
                        self.store:flush()
                        -- LuaSettings keeps a .old backup that would still hold the secrets
                        os.remove(shared.settings_path .. ".old")
                        if done then done() end
                    end),
                })
            end } },
        },
    }
    UIManager:show(dialog)
end

function MultiStats:enterCredentials(done)
    local c = self.sync:creds() or {}
    local dialog
    dialog = MultiInputDialog:new{
        title = _("Dropbox app"),
        fields = {
            { description = _("App key"), text = c.app_key or "", hint = "app_key" },
            { description = _("App secret"), text = c.app_secret or "", hint = "app_secret" },
            { description = _("Refresh token"), text = c.refresh_token or "", hint = "refresh_token" },
        },
        buttons = safeButtons{ {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), callback = function()
                local f = dialog:getFields()
                local creds = Text.parseSetup(string.format("app_key=%s\napp_secret=%s\nrefresh_token=%s\n",
                    f[1] or "", f[2] or "", f[3] or ""))
                if not creds then
                    UIManager:show(InfoMessage:new{ text = _("All three values are needed.") })
                    return
                end
                UIManager:close(dialog)
                self.store:set("dropbox", creds)
                self.store:set("auth_error", nil)
                self.store:flush()
                if done then done() end
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Sync ------------------------------------------------------------------------

local ERRORS = {
    offline = _("Couldn't reach Dropbox. Check your Wi-Fi and try again."),
    auth = _("Dropbox refused the credentials. Copy a fresh multistats-setup.txt to the device, or re-enter them."),
}

function MultiStats:syncNow(after)
    if not self.sync:creds() then
        UIManager:show(InfoMessage:new{
            text = T(_("Dropbox isn't set up yet. Copy %1 into the koreader folder over USB, then restart KOReader."),
                SETUP_FILE),
        })
        return
    end
    if not self.sync:identity() then
        self:askName(function() self:syncNow(after) end)
        return
    end
    NetworkMgr:runWhenOnline(guarded("sync", function()
        local msg = InfoMessage:new{ text = _("Syncing reading stats…"), dismissable = false }
        UIManager:show(msg)
        UIManager:forceRePaint()
        local result = self.sync:run()
        UIManager:close(msg)
        if result.ok then
            if after then
                after()
            else
                UIManager:show(InfoMessage:new{
                    text = result.friends == 1 and _("Synced. 1 friend's stats are up to date.")
                        or T(_("Synced. %1 friends' stats are up to date."), result.friends),
                    timeout = 3,
                })
            end
        elseif result.err == "name_taken" then
            self:resolveNameTaken(after)
        else
            UIManager:show(InfoMessage:new{
                text = ERRORS[result.err] or T(_("Sync failed (%1)."), tostring(result.err)),
            })
        end
    end))
end

function MultiStats:resolveNameTaken(after)
    local id = self.store:get("id")
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("Someone already shares stats as \"%1\" in this Dropbox folder.\n\nIf that's you from an earlier install, choose \"That's me\". Otherwise pick another name."),
            id),
        buttons = safeButtons{ {
            { text = _("Change name"), callback = function()
                UIManager:close(dialog)
                self:askName(function() self:syncNow(after) end)
            end },
            { text = _("That's me"), callback = function()
                UIManager:close(dialog)
                self.store:set("claimed", true)
                self.store:flush()
                self:syncNow(after)
            end },
        } },
    }
    UIManager:show(dialog)
end

function MultiStats:autoSync()
    if not self:isAuto() then return end
    if not NetworkMgr:isConnected() then return end
    local now = os.time()
    if not self.sync:shouldAuto(now) then return end
    local before = self:currentStamp()
    local result = self.sync:run()
    logger.info("MultiStats: auto sync", result.ok and "ok" or result.err)
    if result.ok and shared.view and self:currentStamp() ~= before then self:refreshView() end
end

-- Identifies what the open view shows, to skip needless redraws after a sync.
function MultiStats:currentStamp()
    local cur = shared.current
    if not cur or cur.kind ~= "friend" then return nil end
    local parts = {}
    for _, f in ipairs(self.sync:loadCached()) do parts[#parts + 1] = f.id .. ":" .. tostring(f.generated_at) end
    return table.concat(parts, ",")
end

function MultiStats:scheduleAuto(delay)
    if shared.auto_fn then UIManager:unschedule(shared.auto_fn) end
    shared.auto_fn = quiet("auto sync", function()
        shared.auto_fn = nil
        self:autoSync()
    end)
    UIManager:scheduleIn(delay, shared.auto_fn)
end

-- After a book closes the statistics plugin saves its session; we only sync
-- a few seconds later so the upload includes it.
function MultiStats:onCloseDocument()
    self:scheduleAuto(3)
end

function MultiStats:onNetworkConnected()
    self:scheduleAuto(5)
end

-- Views -------------------------------------------------------------------------

function MultiStats:friendsMessage()
    if not self.sync:creds() then
        return T(_("Dropbox isn't set up yet.\n\nCopy %1 into the koreader folder over USB and restart KOReader. See the plugin's README for how to make it."),
            SETUP_FILE)
    end
    if not self.sync:identity() then
        return _("Set your name in Multi stats → Your name, then Sync now.")
    end
    if not self.store:get("last_sync") then
        return _("Not synced yet. Tap the menu icon (top left) → Sync now.")
    end
    return _("No one else has shared stats in this Dropbox folder yet.")
end

function MultiStats:openView(opts)
    local Insights = require("multistats/ui/insights")
    if shared.view then UIManager:close(shared.view) end
    opts.now = os.time()
    opts.on_menu = guarded("view menu", function() self:viewMenu() end)
    if self.store:get("auth_error") then
        opts.banner = _("Dropbox needs reconnecting: see Multi stats → Dropbox")
    end
    local view = Insights:new(opts)
    local orig_close = view.onClose
    view.onClose = function(v)
        if shared.view == v then shared.view = nil end
        return orig_close(v)
    end
    self:guardView(view)
    shared.view = view
    UIManager:show(view)
end

-- If drawing the screen or handling a tap on it fails, close it and say so
-- rather than letting the error reach KOReader's event loop.
function MultiStats:guardView(view)
    local failed = false
    local function fail(label, err)
        if failed then return end
        failed = true
        logError(label, err)
        UIManager:nextTick(function()
            if shared.view == view then shared.view = nil end
            UIManager:close(view)
            showError("view", "closed after error")
        end)
    end
    local orig_paint, orig_event = view.paintTo, view.handleEvent
    view.paintTo = function(v, ...)
        if failed then return end
        local ok, err = pcall(orig_paint, v, ...)
        if not ok then fail("paint", err) end
    end
    view.handleEvent = function(v, ev)
        if failed then return true end
        local ok, res = pcall(orig_event, v, ev)
        if ok then return res end
        fail("event", res)
        return true
    end
end

local function subtitleFor(summary)
    local age = os.time() - (tonumber(summary.generated_at) or os.time())
    return T(_("Updated %1"), Text.ago(age))
end

function MultiStats:showFriend(summary)
    shared.current = { kind = "friend", id = summary.id }
    self.store:set("last_friend", summary.id)
    self:openView{
        summary = summary,
        title = summary.name or summary.id,
        subtitle = subtitleFor(summary),
    }
end

function MultiStats:showFriends()
    local friends = self.sync:loadCached()
    if #friends == 0 then
        shared.current = { kind = "friend" }
        self:openView{ message = self:friendsMessage(), title = _("Multi stats") }
        if self.sync:creds() and self.sync:identity() and NetworkMgr:isConnected() then
            UIManager:scheduleIn(1, quiet("auto sync", function() self:autoSync() end))
        end
        return
    end
    local pick = friends[1]
    local last = self.store:get("last_friend")
    for _, f in ipairs(friends) do
        if f.id == last then pick = f end
    end
    self:showFriend(pick)
    -- freshen in the background if Wi-Fi is already on (throttled, silent)
    UIManager:scheduleIn(1, quiet("auto sync", function() self:autoSync() end))
end

function MultiStats:showMine()
    shared.current = { kind = "mine" }
    local _id, name = self.sync:identity()
    local mine = self.sync:buildMine(os.time())
    mine.name = name or _("Me")
    mine.id = mine.id or "me"
    self:openView{
        summary = mine,
        title = T(_("%1 (you)"), mine.name),
        subtitle = _("What your friends see"),
    }
end

--- Plugin Manager's "delete settings": also clears cached friend stats. KOReader
--- removes settings_file itself afterwards; wiping the store here keeps a later
--- save from writing the old values back.
function MultiStats:deletePluginSettings()
    local dir = self.sync.cache_dir
    if lfs.attributes(dir, "mode") == "directory" then
        for f in lfs.dir(dir) do
            if f:match("%.json$") or f:match("%.tmp$") then os.remove(dir .. "/" .. f) end
        end
        os.remove(dir)
    end
    self.store:wipe()
end

--- The open stats screen, if any (used by the dev harness).
function MultiStats:getView()
    return shared.view
end

function MultiStats:refreshView()
    if not shared.view or not shared.current then return end
    if shared.current.kind == "mine" then return self:showMine() end
    for _, f in ipairs(self.sync:loadCached()) do
        if f.id == shared.current.id then return self:showFriend(f) end
    end
    self:showFriends()
end

function MultiStats:viewMenu()
    local buttons = {}
    for _, f in ipairs(self.sync:loadCached()) do
        buttons[#buttons + 1] = { {
            text = f.name or f.id,
            callback = function()
                UIManager:close(shared.menu_dialog)
                self:showFriend(f)
            end,
        } }
    end
    buttons[#buttons + 1] = { {
        text = _("My shared stats"),
        callback = function()
            UIManager:close(shared.menu_dialog)
            self:showMine()
        end,
    } }
    buttons[#buttons + 1] = { {
        text = _("Sync now"),
        callback = function()
            UIManager:close(shared.menu_dialog)
            self:syncNow(function() self:refreshView() end)
        end,
    } }
    shared.menu_dialog = ButtonDialog:new{ title = _("Multi stats"), buttons = safeButtons(buttons) }
    UIManager:show(shared.menu_dialog)
end

return MultiStats
