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
    elseif action == "menu" then
        ui.menu:onShowMenu(3) -- tools tab
    end
    UIManager:scheduleIn(2, function()
        snap("p1")
        if ms.view and #ms.view.pages > 1 then
            ms.view:onNextPage()
            UIManager:scheduleIn(1, function()
                snap("p2")
                UIManager:quit()
            end)
        else
            UIManager:quit()
        end
    end)
end)
