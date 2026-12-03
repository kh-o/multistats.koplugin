--[[
Error containment. KOReader sandboxes a plugin's loading and its on* event
handlers, but not menu callbacks, dialog buttons, scheduled functions or
widget painting: an error there reaches the event loop and closes KOReader.
Every such entry point in this plugin goes through Guard.wrap, so a bug in
Multi stats stops only the action that hit it.
--]]
local unpack = unpack -- luacheck: ignore (LuaJIT / Lua 5.1 global)

local Guard = {}

--- Returns a function that calls fn with the same arguments and returns its
--- results. If fn raises an error, on_error(label, message) is called instead
--- (its own errors are swallowed) and the wrapper returns nothing.
function Guard.wrap(label, fn, on_error)
    return function(...)
        local args = { n = select("#", ...), ... }
        local res = { xpcall(function() return fn(unpack(args, 1, args.n)) end, debug.traceback) }
        if res[1] then return unpack(res, 2, table.maxn(res)) end
        if on_error then pcall(on_error, label, res[2]) end
    end
end

--- Wraps every callback field found in a menu item table or in rows of dialog
--- buttons (recursing into sub_item_table). Functions that must return a value
--- for KOReader to draw the menu get a fallback instead of nil.
local CALLBACKS = { "callback", "hold_callback", "ok_callback", "cancel_callback" }
local VALUE_FUNCS = { text_func = "Multi stats", checked_func = false, enabled_func = true }

function Guard.wrapItems(items, label, on_error)
    for _, item in ipairs(items) do
        if type(item) == "table" then
            for _, key in ipairs(CALLBACKS) do
                if type(item[key]) == "function" then
                    item[key] = Guard.wrap(label .. "." .. key, item[key], on_error)
                end
            end
            for key, fallback in pairs(VALUE_FUNCS) do
                local fn = item[key]
                if type(fn) == "function" then
                    local wrapped = Guard.wrap(label .. "." .. key, fn, on_error)
                    item[key] = function(...)
                        local v = wrapped(...)
                        if v == nil then return fallback end
                        return v
                    end
                end
            end
            if item.sub_item_table then Guard.wrapItems(item.sub_item_table, label, on_error) end
            -- a row of dialog buttons is a plain array of button tables
            if item[1] ~= nil then Guard.wrapItems(item, label, on_error) end
        end
    end
    return items
end

return Guard
