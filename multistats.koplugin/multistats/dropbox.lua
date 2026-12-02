--[[
Minimal Dropbox client for an "App folder" app: list / download / upload of
small JSON files at the app folder root.

Transport is injected: `request{url, method, headers, body} -> code, body`.
`code` is a number, or nil when the network failed. This keeps the client
testable and lets main.lua provide KOReader's socket/ssl stack.
--]]
local Dropbox = {}
Dropbox.__index = Dropbox

local TOKEN_URL    = "https://api.dropbox.com/oauth2/token"
local LIST_URL     = "https://api.dropboxapi.com/2/files/list_folder"
local CONTINUE_URL = "https://api.dropboxapi.com/2/files/list_folder/continue"
local DOWNLOAD_URL = "https://content.dropboxapi.com/2/files/download"
local UPLOAD_URL   = "https://content.dropboxapi.com/2/files/upload"
local DELETE_URL   = "https://api.dropboxapi.com/2/files/delete_v2"

--- @param o table {app_key, app_secret, refresh_token, request, json, base64}
function Dropbox.new(o)
    return setmetatable({
        app_key = o.app_key,
        app_secret = o.app_secret,
        refresh_token = o.refresh_token,
        request = o.request,
        json = o.json,
        base64 = o.base64,
        access_token = nil,
    }, Dropbox)
end

-- Dropbox puts the error kind in error_summary, e.g. "path/conflict/file/..".
local function errorSummary(body)
    return type(body) == "string" and body:match('"error_summary"%s*:%s*"([^"]*)"') or ""
end

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

-- Dropbox-API-Arg must be ASCII: escape non-ASCII as \uXXXX (our names are ASCII anyway).
function Dropbox:_arg(t)
    return self.json.encode(t)
end

function Dropbox:refresh()
    local body = "grant_type=refresh_token&refresh_token=" .. urlencode(self.refresh_token)
    local code, resp = self.request{
        url = TOKEN_URL,
        method = "POST",
        headers = {
            ["Authorization"] = "Basic " .. self.base64(self.app_key .. ":" .. self.app_secret),
            ["Content-Type"] = "application/x-www-form-urlencoded",
        },
        body = body,
    }
    if not code then return nil, "offline" end
    if code == 200 then
        local t = self.json.decode(resp or "")
        if type(t) == "table" and type(t.access_token) == "string" then
            self.access_token = t.access_token
            return true
        end
        return nil, "http_200_bad_body"
    end
    if code == 400 or code == 401 then return nil, "auth" end
    return nil, "http_" .. tostring(code)
end

-- Performs an authorized call, refreshing the token first and once on 401.
function Dropbox:_call(req)
    if not self.access_token then
        local ok, err = self:refresh()
        if not ok then return nil, err end
    end
    for attempt = 1, 2 do
        req.headers = req.headers or {}
        req.headers["Authorization"] = "Bearer " .. self.access_token
        local code, resp = self.request(req)
        if not code then return nil, "offline" end
        if code == 401 then
            if attempt == 2 then return nil, "auth" end
            self.access_token = nil
            local ok, err = self:refresh()
            if not ok then return nil, err end
        else
            return code, resp
        end
    end
end

--- @treturn table|nil list of file names (e.g. "alex.json") at the folder root
function Dropbox:list()
    local names = {}
    local code, resp = self:_call{
        url = LIST_URL, method = "POST",
        headers = { ["Content-Type"] = "application/json" },
        body = self.json.encode({ path = "", recursive = false }),
    }
    for _ = 1, 50 do -- pagination guard
        if not code then return nil, resp end
        if code ~= 200 then return nil, "http_" .. tostring(code) end
        local t = self.json.decode(resp or "")
        if type(t) ~= "table" or type(t.entries) ~= "table" then return nil, "bad_list" end
        for _, e in ipairs(t.entries) do
            if e[".tag"] == "file" and type(e.name) == "string" and e.name:lower():match("%.json$") then
                names[#names + 1] = e.name
            end
        end
        if not t.has_more then return names end
        code, resp = self:_call{
            url = CONTINUE_URL, method = "POST",
            headers = { ["Content-Type"] = "application/json" },
            body = self.json.encode({ cursor = t.cursor }),
        }
    end
    return names
end

--- @treturn string|nil file body
function Dropbox:download(name)
    local code, resp = self:_call{
        url = DOWNLOAD_URL, method = "POST",
        headers = { ["Dropbox-API-Arg"] = self:_arg({ path = "/" .. name }) },
        body = "",
    }
    if not code then return nil, resp end
    if code == 200 then return resp or "" end
    if code == 409 and errorSummary(resp):match("not_found") then return nil, "not_found" end
    return nil, "http_" .. tostring(code)
end

--- @param mode string "add" (fails if the file exists) or "overwrite"
function Dropbox:upload(name, body, mode)
    local code, resp = self:_call{
        url = UPLOAD_URL, method = "POST",
        headers = {
            ["Content-Type"] = "application/octet-stream",
            ["Dropbox-API-Arg"] = self:_arg({
                path = "/" .. name, mode = mode or "overwrite", autorename = false, mute = true,
            }),
        },
        body = body,
    }
    if not code then return nil, resp end
    if code == 200 then return true end
    if code == 409 then
        local summary = errorSummary(resp)
        if summary:match("^path/conflict") then return nil, "conflict" end
        return nil, "dropbox_" .. (summary:match("^[%w_/]+") or "409")
    end
    return nil, "http_" .. tostring(code)
end

--- Deletes a file; a missing file counts as success.
function Dropbox:delete(name)
    local code, resp = self:_call{
        url = DELETE_URL, method = "POST",
        headers = { ["Content-Type"] = "application/json" },
        body = self.json.encode({ path = "/" .. name }),
    }
    if not code then return nil, resp end
    if code == 200 then return true end
    if code == 409 and errorSummary(resp):match("not_found") then return true end
    return nil, "http_" .. tostring(code)
end

return Dropbox
