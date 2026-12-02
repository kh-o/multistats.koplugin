--[[
Small pure helpers: setup-file parsing, name → file id, human formatting.
--]]
local Text = {}

--- Parses multistats-setup.txt: `key=value` lines; `#` comments; tolerates
--- a UTF-8 BOM, CRLF, spaces and quotes around values.
-- @treturn table|nil {app_key, app_secret, refresh_token}
-- @treturn string|nil error
function Text.parseSetup(content)
    if type(content) ~= "string" then return nil, "empty" end
    content = content:gsub("^\239\187\191", "")
    local out = {}
    for line in (content .. "\n"):gmatch("([^\n]*)\n") do
        line = line:gsub("\r$", "")
        if not line:match("^%s*#") then
            local k, v = line:match("^%s*([%w_]+)%s*[=:]%s*(.-)%s*$")
            if k then
                v = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
                out[k:lower()] = v
            end
        end
    end
    for _, k in ipairs({ "app_key", "app_secret", "refresh_token" }) do
        if not out[k] or out[k] == "" then return nil, "missing " .. k end
    end
    return { app_key = out.app_key, app_secret = out.app_secret, refresh_token = out.refresh_token }
end

--- Display name → file id: lowercase ASCII letters, digits, dashes; 1–32 chars.
function Text.nameToId(name)
    if type(name) ~= "string" then return nil, "empty" end
    local id = name:lower():gsub("[%s_%.]+", "-"):gsub("[^a-z0-9%-]", "")
    id = id:gsub("%-+", "-"):gsub("^%-", ""):gsub("%-$", "")
    if #id == 0 then return nil, "empty" end
    if #id > 32 then id = id:sub(1, 32):gsub("%-$", "") end
    return id
end

--- Compact duration: "0m", "42m", "5h 10m", "212h".
function Text.duration(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    if h >= 100 then return string.format("%dh", h) end
    if h > 0 then
        if m == 0 then return string.format("%dh", h) end
        return string.format("%dh %dm", h, m)
    end
    if m == 0 and sec > 0 then return "<1m" end
    return string.format("%dm", m)
end

function Text.ago(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    if sec < 90 then return "just now" end
    if sec < 3600 then return string.format("%d min ago", math.floor(sec / 60)) end
    if sec < 86400 then return string.format("%d h ago", math.floor(sec / 3600)) end
    local d = math.floor(sec / 86400)
    return d == 1 and "1 day ago" or string.format("%d days ago", d)
end

return Text
