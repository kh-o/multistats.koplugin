--[[
Sync orchestration: publish my summary, fetch everyone else's, cache them.
All side effects go through injected deps so this is testable without
KOReader:
  store  : get(key), set(key, value), flush()
  fs     : read(path) -> string|nil, write(path, string) -> bool, mkdir(path)
  json   : encode / decode
  dropbox: function(creds) -> Dropbox client
  stats  : function() -> books, days | nil, err   (read-only stats reader)
  clock  : function() -> unix time
  tz     : function(now) -> UTC offset minutes
--]]
local Summary = require("multistats/summary")

local Sync = {
    AUTO_INTERVAL_SEC = 15 * 60,
    MAX_FRIENDS = 20,
}
Sync.__index = Sync

function Sync.new(deps)
    return setmetatable(deps, Sync)
end

function Sync:creds()
    local c = self.store:get("dropbox")
    if type(c) == "table" and c.app_key and c.app_secret and c.refresh_token then return c end
end

function Sync:identity()
    local id, name = self.store:get("id"), self.store:get("name")
    if type(id) == "string" and id ~= "" then return id, name or id end
end

function Sync:cachePath(id)
    return self.cache_dir .. "/" .. id .. ".json"
end

function Sync:buildMine(now)
    local id, name = self:identity()
    local books, days = self.stats()
    if not books then books, days = {}, {} end
    return Summary.build{
        name = name, id = id, now = now, tz_offset_min = self.tz(now),
        version = self.version, books = books, days = days,
    }
end

--- Can an automatic sync run now? (credentials + name set, throttled)
function Sync:shouldAuto(now)
    if not self:creds() or not self:identity() then return false end
    if self.store:get("auth_error") then return false end
    local last = tonumber(self.store:get("last_attempt")) or 0
    return now - last >= Sync.AUTO_INTERVAL_SEC
end

local function fail(self, err)
    if err == "auth" then self.store:set("auth_error", true) end
    self.store:set("last_error", err)
    self.store:flush()
    return { ok = false, err = err }
end

--- Runs one full sync. Never raises.
-- @treturn table { ok, err, friends }
function Sync:run()
    local now = self.clock()
    local creds = self:creds()
    if not creds then return { ok = false, err = "not_setup" } end
    local id = self:identity()
    if not id then return { ok = false, err = "no_name" } end

    self.store:set("last_attempt", now)
    local dbx = self.dropbox(creds)
    local my_file = id .. ".json"

    local mine = self:buildMine(now)
    local body = self.json.encode(mine)
    local claimed = self.store:get("claimed")
    local ok, err = dbx:upload(my_file, body, claimed and "overwrite" or "add")
    if not ok then
        if err == "conflict" and not claimed then err = "name_taken" end
        return fail(self, err)
    end
    if not claimed then self.store:set("claimed", true) end
    self.store:set("auth_error", nil)

    -- after a rename, remove the file published under the old name
    local old_id = self.store:get("old_id")
    if type(old_id) == "string" and old_id ~= id then
        if dbx:delete(old_id .. ".json") then self.store:set("old_id", nil) end
    elseif old_id then
        self.store:set("old_id", nil)
    end

    local names, lerr = dbx:list()
    if not names then return fail(self, lerr) end

    self.fs.mkdir(self.cache_dir)
    local friends = {}
    local skip = self.store:get("old_id")
    for _, fname in ipairs(names) do
        local fid = fname:lower():gsub("%.json$", "")
        if fid ~= id and fid ~= skip and #friends < Sync.MAX_FRIENDS then
            local raw, derr = dbx:download(fname)
            -- a dead connection: stop here instead of timing out once per file
            if derr == "offline" then return fail(self, derr) end
            if raw then
                local okd, t = pcall(self.json.decode, raw)
                if okd and Summary.isValid(t) and t.id == fid then
                    if self.fs.write(self:cachePath(fid), raw) then
                        friends[#friends + 1] = fid
                    end
                end
            end
        end
    end
    table.sort(friends)
    -- friends whose file is gone from Dropbox: drop their cached copy too
    local keep = {}
    for _, fid in ipairs(friends) do keep[fid] = true end
    for _, fid in ipairs(self.store:get("friends") or {}) do
        if not keep[fid] then self.fs.remove(self:cachePath(fid)) end
    end
    self.store:set("friends", friends)
    self.store:set("last_sync", now)
    self.store:set("last_error", nil)
    self.store:flush()
    return { ok = true, friends = #friends }
end

--- Cached friend summaries, sorted by display name.
function Sync:loadCached()
    local out = {}
    for _, fid in ipairs(self.store:get("friends") or {}) do
        local raw = self.fs.read(self:cachePath(fid))
        if raw then
            local ok, t = pcall(self.json.decode, raw)
            local clean = ok and Summary.normalize(t)
            if clean then out[#out + 1] = clean end
        end
    end
    table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
    return out
end

--- Imports the setup file if present. Deletes it only after a verified save.
-- @treturn string|nil "imported" | "not_removed" | "invalid" | nil (no file)
function Sync:importSetup(path, parse)
    local raw = self.fs.read(path)
    if not raw then return nil end
    local creds = parse(raw)
    if not creds then return "invalid" end
    self.store:set("dropbox", creds)
    self.store:set("auth_error", nil)
    self.store:flush()
    -- re-read from disk when the store supports it, so we know the flush landed
    local saved = self.store.reread and self.store:reread("dropbox") or self.store:get("dropbox")
    if type(saved) == "table" and saved.refresh_token == creds.refresh_token then
        if self.fs.remove(path) then return "imported" end
        return "not_removed"
    end
    return "invalid"
end

return Sync
