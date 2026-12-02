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
local StatsDB = require("multistats/statsdb")
local Sync = require("multistats/sync")
local Text = require("multistats/text")

local VERSION = "0.1.0"
local SETUP_FILE = "multistats-setup.txt"

local MultiStats = WidgetContainer:extend{
    name = "multistats",
    is_doc_only = false,
}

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
            sink = ltn12.sink.table(sink),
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

function MultiStats:init()
    local settings_dir = DataStorage:getSettingsDir()
    self.json = require("dkjson")
    self.store = makeStore(settings_dir .. "/multistats.lua")
    self.sync = Sync.new{
        store = self.store,
        fs = makeFs(),
        json = self.json,
        cache_dir = settings_dir .. "/multistats",
        version = VERSION,
        dropbox = function(creds)
            return Dropbox.new{
                app_key = creds.app_key, app_secret = creds.app_secret, refresh_token = creds.refresh_token,
                request = httpRequest, json = self.json, base64 = require("ffi/sha2").bin_to_base64,
            }
        end,
        stats = function()
            local SQ3 = require("lua-ljsqlite3/init")
            return StatsDB.read(settings_dir .. "/statistics.sqlite3", SQ3, fileExists)
        end,
        clock = os.time,
        tz = Dates.tzOffsetMin,
    }
    self:importSetupFile()
    self.ui.menu:registerToMainMenu(self)
end

function MultiStats:importSetupFile()
    local path = DataStorage:getDataDir() .. "/" .. SETUP_FILE
    local result = self.sync:importSetup(path, Text.parseSetup)
    if result == "imported" then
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
        sub_item_table = {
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
        },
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
        buttons = { {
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
                    if old_id ~= id then self.store:set("claimed", nil) end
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
        buttons = {
            { { text = _("Enter values by hand"), callback = function()
                UIManager:close(dialog)
                self:enterCredentials(done)
            end } },
            { { text = _("Forget Dropbox credentials"), enabled = self.sync:creds() ~= nil, callback = function()
                UIManager:close(dialog)
                UIManager:show(ConfirmBox:new{
                    text = _("Remove the Dropbox credentials from this device?"),
                    ok_text = _("Remove"),
                    ok_callback = function()
                        self.store:set("dropbox", nil)
                        self.store:set("auth_error", nil)
                        self.store:flush()
                        if done then done() end
                    end,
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
        buttons = { {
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
    NetworkMgr:runWhenOnline(function()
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
    end)
end

function MultiStats:resolveNameTaken(after)
    local id = self.store:get("id")
    UIManager:show(ConfirmBox:new{
        text = T(_("Someone already shares stats as \"%1\" in this Dropbox folder.\n\nIf that's you from an earlier install, choose \"That's me\". Otherwise pick another name."),
            id),
        ok_text = _("That's me"),
        cancel_text = _("Change name"),
        ok_callback = function()
            self.store:set("claimed", true)
            self.store:flush()
            self:syncNow(after)
        end,
        cancel_callback = function()
            self:askName(function() self:syncNow(after) end)
        end,
    })
end

function MultiStats:autoSync()
    if not self:isAuto() then return end
    if not NetworkMgr:isConnected() then return end
    local now = os.time()
    if not self.sync:shouldAuto(now) then return end
    local result = self.sync:run()
    logger.info("MultiStats: auto sync", result.ok and "ok" or result.err)
    if result.ok and self.view then self:refreshView() end
end

function MultiStats:scheduleAuto(delay)
    if not self._auto_fn then
        self._auto_fn = function() self:autoSync() end
    end
    UIManager:unschedule(self._auto_fn)
    UIManager:scheduleIn(delay, self._auto_fn)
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
    if self.view then UIManager:close(self.view) end
    opts.now = os.time()
    opts.on_menu = function() self:viewMenu() end
    if self.store:get("auth_error") then
        opts.banner = _("Dropbox needs reconnecting: see Multi stats → Dropbox")
    end
    local view = Insights:new(opts)
    local orig_close = view.onClose
    view.onClose = function(v)
        if self.view == v then self.view = nil end
        return orig_close(v)
    end
    self.view = view
    UIManager:show(view)
end

local function subtitleFor(summary)
    local age = os.time() - (tonumber(summary.generated_at) or os.time())
    return T(_("Updated %1"), Text.ago(age))
end

function MultiStats:showFriend(summary)
    self.current = { kind = "friend", id = summary.id }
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
        self.current = { kind = "friend" }
        self:openView{ message = self:friendsMessage(), title = _("Multi stats") }
        if self.sync:creds() and self.sync:identity() and NetworkMgr:isConnected() then
            UIManager:scheduleIn(1, function() self:autoSync() end)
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
    UIManager:scheduleIn(1, function() self:autoSync() end)
end

function MultiStats:showMine()
    self.current = { kind = "mine" }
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

function MultiStats:refreshView()
    if not self.view or not self.current then return end
    if self.current.kind == "mine" then return self:showMine() end
    for _, f in ipairs(self.sync:loadCached()) do
        if f.id == self.current.id then return self:showFriend(f) end
    end
    self:showFriends()
end

function MultiStats:viewMenu()
    local buttons = {}
    for _, f in ipairs(self.sync:loadCached()) do
        buttons[#buttons + 1] = { {
            text = f.name or f.id,
            callback = function()
                UIManager:close(self.menu_dialog)
                self:showFriend(f)
            end,
        } }
    end
    buttons[#buttons + 1] = { {
        text = _("My shared stats"),
        callback = function()
            UIManager:close(self.menu_dialog)
            self:showMine()
        end,
    } }
    buttons[#buttons + 1] = { {
        text = _("Sync now"),
        callback = function()
            UIManager:close(self.menu_dialog)
            self:syncNow(function() self:refreshView() end)
        end,
    } }
    self.menu_dialog = ButtonDialog:new{ title = _("Multi stats"), buttons = buttons }
    UIManager:show(self.menu_dialog)
end

return MultiStats
