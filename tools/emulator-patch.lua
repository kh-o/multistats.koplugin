-- Dev-only KOReader user patch to drive Multi stats in the desktop emulator.
-- Copy to <koreader data dir>/patches/2-multistats-dev.lua.
-- MS_ACTION = mine | friends | sync | menu ; MS_SHOT = screenshot path prefix.
local UIManager = require("ui/uimanager")
local action = os.getenv("MS_ACTION")
if not action then return end
local shot = os.getenv("MS_SHOT") or "/tmp/ms"
UIManager:scheduleIn(2, function()
    local FileManager = require("apps/filemanager/filemanager")
    local ui = FileManager.instance or require("apps/reader/readerui").instance
    local ms = ui and ui.multistats
    if not ms then
        print("MSDEV: plugin not loaded")
        UIManager:quit()
        return
    end
    local Screen = require("device").screen
    local function snap(name) Screen:shot(shot .. "-" .. name .. ".png") end
    if action == "sync" then
        local r = ms.sync:run()
        print("MSDEV: sync", r.ok, r.err, r.friends)
        ms:showFriends()
    elseif action == "mine" then
        ms:showMine()
    elseif action == "friends" then
        ms:showFriends()
    elseif action == "reader" then
        -- open and close a book: auto sync should run a few seconds after closing
        ms.store:set("last_attempt", 0)
        local book = os.getenv("MS_BOOK")
        require("apps/reader/readerui"):showReader(book)
        UIManager:scheduleIn(4, function()
            local ReaderUI = require("apps/reader/readerui")
            if ReaderUI.instance then ReaderUI.instance:onClose() end
        end)
        UIManager:scheduleIn(14, function()
            print("MSDEV: last_attempt", ms.store:get("last_attempt"))
            UIManager:quit()
        end)
        return
    elseif action == "menu" then
        ui.menu:onShowMenu(3) -- tools tab
    end
    UIManager:scheduleIn(2, function()
        snap("p1")
        local view = ms:getView()
        if view and #view.pages > 1 then
            view:onNextPage()
            UIManager:scheduleIn(1, function()
                snap("p2")
                UIManager:quit()
            end)
        else
            UIManager:quit()
        end
    end)
end)
