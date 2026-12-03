package.path = "multistats.koplugin/?.lua;" .. package.path

local json = require("dkjson")
local Dropbox = require("multistats/dropbox")
local Sync = require("multistats/sync")
local Text = require("multistats/text")

local NOW = 1796223600

-- In-memory Dropbox HTTP fake -------------------------------------------------
local function fakeServer()
    local srv = { files = {}, calls = {}, token_ok = true, valid_token = "tok1", offline = false, page_size = 100 }
    function srv.request(req)
        srv.calls[#srv.calls + 1] = req.url
        if srv.offline then return nil end
        if req.url:match("oauth2/token") then
            if not srv.token_ok then return 400, '{"error":"invalid_grant"}' end
            assert(req.headers["Authorization"]:match("^Basic "))
            return 200, json.encode({ access_token = srv.valid_token })
        end
        if req.headers["Authorization"] ~= "Bearer " .. srv.valid_token then
            return 401, '{"error":"expired_access_token"}'
        end
        if req.url:match("list_folder/continue") then
            local cursor = json.decode(req.body).cursor
            local start = tonumber(cursor)
            local entries, names = {}, {}
            for n in pairs(srv.files) do names[#names + 1] = n end
            table.sort(names)
            for i = start, math.min(#names, start + srv.page_size - 1) do
                entries[#entries + 1] = { [".tag"] = "file", name = names[i] }
            end
            local more = start + srv.page_size - 1 < #names
            return 200, json.encode({ entries = entries, has_more = more, cursor = tostring(start + srv.page_size) })
        elseif req.url:match("list_folder") then
            local names = {}
            for n in pairs(srv.files) do names[#names + 1] = n end
            table.sort(names)
            local entries = { { [".tag"] = "folder", name = "sub" } }
            for i = 1, math.min(#names, srv.page_size) do
                entries[#entries + 1] = { [".tag"] = "file", name = names[i] }
            end
            return 200, json.encode({ entries = entries, has_more = #names > srv.page_size,
                cursor = tostring(srv.page_size + 1) })
        elseif req.url:match("files/download") then
            local path = json.decode(req.headers["Dropbox-API-Arg"]).path:sub(2)
            if not srv.files[path] then return 409, '{"error_summary":"path/not_found/"}' end
            return 200, srv.files[path]
        elseif req.url:match("files/delete_v2") then
            local path = json.decode(req.body).path:sub(2)
            if not srv.files[path] then return 409, '{"error_summary":"path_lookup/not_found/"}' end
            srv.files[path] = nil
            return 200, "{}"
        elseif req.url:match("files/upload") then
            if srv.upload_409 then return 409, srv.upload_409 end
            local arg = json.decode(req.headers["Dropbox-API-Arg"])
            local path = arg.path:sub(2)
            if arg.mode == "add" and srv.files[path] then return 409, '{"error_summary":"path/conflict/"}' end
            srv.files[path] = req.body
            return 200, "{}"
        end
        return 404, ""
    end
    return srv
end

local function client(srv)
    return Dropbox.new{
        app_key = "k", app_secret = "s", refresh_token = "r",
        request = srv.request, json = json, base64 = function(s) return "b64(" .. s .. ")" end,
    }
end

describe("dropbox client", function()
    it("refreshes, uploads, lists only json files and downloads", function()
        local srv = fakeServer()
        local d = client(srv)
        assert.is_true(d:upload("alex.json", "{}", "add"))
        srv.files["notes.txt"] = "x"
        assert.same({ "alex.json" }, d:list())
        assert.equal("{}", d:download("alex.json"))
        local token_calls = 0
        for _, u in ipairs(srv.calls) do
            if u:match("token") then token_calls = token_calls + 1 end
        end
        assert.equal(1, token_calls) -- access token reused across calls
    end)

    it("reports a conflict when adding an existing file", function()
        local srv = fakeServer()
        srv.files["alex.json"] = "{}"
        local ok, err = client(srv):upload("alex.json", "{}", "add")
        assert.is_nil(ok)
        assert.equal("conflict", err)
    end)

    it("refreshes once on an expired access token", function()
        local srv = fakeServer()
        local d = client(srv)
        assert.is_true(d:upload("a.json", "{}"))
        srv.valid_token = "tok2"
        assert.is_true(d:upload("a.json", "{}"))
    end)

    it("maps invalid_grant to auth and no network to offline", function()
        local srv = fakeServer()
        srv.token_ok = false
        local ok, err = client(srv):list()
        assert.is_nil(ok)
        assert.equal("auth", err)
        local srv2 = fakeServer()
        srv2.offline = true
        local ok2, err2 = client(srv2):download("x.json")
        assert.is_nil(ok2)
        assert.equal("offline", err2)
    end)

    it("follows list pagination", function()
        local srv = fakeServer()
        srv.page_size = 2
        for i = 1, 5 do srv.files["p" .. i .. ".json"] = "{}" end
        local names = client(srv):list()
        assert.equal(5, #names)
    end)

    it("maps a 401 that survives a fresh token to auth", function()
        local srv = fakeServer()
        local d = client(srv)
        local orig = srv.request
        srv.request = function(req)
            if req.url:match("oauth2") then return orig(req) end
            return 401, "{}"
        end
        d.request = srv.request
        local _, err = d:list()
        assert.equal("auth", err)
    end)

    it("only treats path/conflict as a name conflict", function()
        local srv = fakeServer()
        srv.upload_409 = '{"error_summary":"path/insufficient_space/.."}'
        local _, err = client(srv):upload("a.json", "{}", "add")
        assert.equal("dropbox_path/insufficient_space/", err)
    end)

    it("deletes files and treats a missing one as done", function()
        local srv = fakeServer()
        srv.files["old.json"] = "{}"
        local d = client(srv)
        assert.is_true(d:delete("old.json"))
        assert.is_nil(srv.files["old.json"])
        assert.is_true(d:delete("old.json"))
    end)

    it("returns not_found for a missing file", function()
        local _, err = client(fakeServer()):download("ghost.json")
        assert.equal("not_found", err)
    end)
end)

-- Sync ------------------------------------------------------------------------
local function memStore(init)
    local data = init or {}
    return {
        data = data,
        get = function(_, k) return data[k] end,
        set = function(_, k, v) data[k] = v end,
        flush = function() end,
    }
end

local function memFs()
    local files = {}
    return {
        files = files,
        read = function(p) return files[p] end,
        write = function(p, s) files[p] = s return true end,
        remove = function(p) files[p] = nil return true end,
        mkdir = function() end,
    }
end

local CREDS = { app_key = "k", app_secret = "s", refresh_token = "r" }

local function newSync(srv, store, stats)
    return Sync.new{
        store = store, fs = memFs(), json = json, cache_dir = "/cache", version = "0.1.0",
        dropbox = function() return client(srv) end,
        stats = stats or function()
            return { { title = "Piranesi", authors = "S. Clarke", read_sec = 3600, last_read = NOW - 60,
                       progress_frac = 0.63 } },
                   { { "2026-12-02", 1500 } }
        end,
        clock = function() return NOW end,
        tz = function() return 0 end,
    }
end

local function friendFile(id, name)
    return json.encode({ schema = 1, id = id, name = name, generated_at = NOW - 7200,
        tz_offset_min = 0, daily = {}, books = {} })
end

describe("sync", function()
    it("needs credentials and a name", function()
        local srv = fakeServer()
        assert.equal("not_setup", newSync(srv, memStore()):run().err)
        assert.equal("no_name", newSync(srv, memStore({ dropbox = CREDS })):run().err)
    end)

    it("publishes my summary and caches valid friends only", function()
        local srv = fakeServer()
        srv.files["sam.json"] = friendFile("sam", "Sam")
        srv.files["broken.json"] = "{not json"
        srv.files["foreign.json"] = json.encode({ hello = "world" })
        srv.files["liar.json"] = friendFile("someone-else", "X")
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex" })
        local s = newSync(srv, store)
        local r = s:run()
        assert.is_true(r.ok)
        assert.equal(1, r.friends)
        local mine = json.decode(srv.files["alex.json"])
        assert.equal("Alex", mine.name)
        assert.equal(63, mine.books[1].progress)
        assert.same({ { "2026-12-02", 1500 } }, mine.daily)
        assert.is_true(store.data.claimed)
        assert.equal(NOW, store.data.last_sync)
        local cached = s:loadCached()
        assert.equal(1, #cached)
        assert.equal("Sam", cached[1].name)
    end)

    it("drops a friend whose file was removed from Dropbox, cache included", function()
        local srv = fakeServer()
        srv.files["sam.json"] = friendFile("sam", "Sam")
        srv.files["demo-friend.json"] = friendFile("demo-friend", "Demo friend")
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex" })
        local s = newSync(srv, store)
        assert.equal(2, s:run().friends)
        assert.truthy(s.fs.files["/cache/demo-friend.json"])
        srv.files["demo-friend.json"] = nil
        s.clock = function() return NOW + 3600 end
        assert.equal(1, s:run().friends)
        assert.is_nil(s.fs.files["/cache/demo-friend.json"])
        assert.truthy(s.fs.files["/cache/sam.json"])
        assert.same({ "sam" }, store.data.friends)
    end)

    it("refuses a name someone else already uses", function()
        local srv = fakeServer()
        srv.files["alex.json"] = friendFile("alex", "Other Alex")
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex" })
        local r = newSync(srv, store):run()
        assert.is_false(r.ok)
        assert.equal("name_taken", r.err)
        assert.equal("Other Alex", json.decode(srv.files["alex.json"]).name)
    end)

    it("overwrites my own file once the name is claimed", function()
        local srv = fakeServer()
        srv.files["alex.json"] = friendFile("alex", "Old me")
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex", claimed = true })
        assert.is_true(newSync(srv, store):run().ok)
        assert.equal("Alex", json.decode(srv.files["alex.json"]).name)
    end)

    it("still publishes when there is no stats DB", function()
        local srv = fakeServer()
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex" })
        local r = newSync(srv, store, function() return nil, "no_db" end):run()
        assert.is_true(r.ok)
        assert.equal(0, json.decode(srv.files["alex.json"]).totals.all_time_sec)
    end)

    it("keeps the cache and records the error when offline", function()
        local srv = fakeServer()
        srv.files["sam.json"] = friendFile("sam", "Sam")
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex" })
        local s = newSync(srv, store)
        assert.is_true(s:run().ok)
        srv.offline = true
        local r = s:run()
        assert.equal("offline", r.err)
        assert.equal(1, #s:loadCached())
    end)

    it("flags a revoked token and stops auto sync", function()
        local srv = fakeServer()
        srv.token_ok = false
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex" })
        local s = newSync(srv, store)
        assert.equal("auth", s:run().err)
        assert.is_true(store.data.auth_error)
        assert.is_false(s:shouldAuto(NOW + 3600))
    end)

    it("throttles automatic sync to every 15 minutes", function()
        local store = memStore({ dropbox = CREDS, id = "alex", last_attempt = NOW })
        local s = newSync(fakeServer(), store)
        assert.is_false(s:shouldAuto(NOW + 60))
        assert.is_true(s:shouldAuto(NOW + 15 * 60))
    end)

    it("removes the old file after a rename and never lists it as a friend", function()
        local srv = fakeServer()
        srv.files["alex.json"] = friendFile("alex", "Alex")
        local store = memStore({ dropbox = CREDS, id = "alexander", name = "Alexander", old_id = "alex" })
        local s = newSync(srv, store)
        local r = s:run()
        assert.is_true(r.ok)
        assert.equal(0, r.friends)
        assert.is_nil(srv.files["alex.json"])
        assert.is_not_nil(srv.files["alexander.json"])
        assert.is_nil(store.data.old_id)
    end)

    it("stops downloading at the first network failure", function()
        local srv = fakeServer()
        for i = 1, 5 do srv.files["f" .. i .. ".json"] = friendFile("f" .. i, "F") end
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex", claimed = true })
        local s = newSync(srv, store)
        local orig, downloads = srv.request, 0
        srv.request = function(req)
            if req.url:match("download") then
                downloads = downloads + 1
                return nil
            end
            return orig(req)
        end
        local r = s:run()
        assert.equal("offline", r.err)
        assert.equal(1, downloads)
    end)

    it("cleans up malformed friend files before showing them", function()
        local srv = fakeServer()
        srv.files["odd.json"] = json.encode({ schema = 1, id = "odd", name = 42, generated_at = NOW,
            books = { "junk", { title = { "x" }, authors = {}, progress = "abc" }, { title = "Ok", progress = 250 } },
            daily = { "bad", { 1, 2 }, { "2026-12-02", "60" } }, streak = "no", totals = 5 })
        local store = memStore({ dropbox = CREDS, id = "alex", name = "Alex" })
        local s = newSync(srv, store)
        assert.is_true(s:run().ok)
        local f = s:loadCached()[1]
        assert.equal("42", f.name)
        assert.equal(2, #f.books)
        assert.equal("Untitled", f.books[1].title)
        assert.is_nil(f.books[1].authors)
        assert.is_nil(f.books[1].progress)
        assert.equal(100, f.books[2].progress)
        assert.same({ { "2026-12-02", 60 } }, f.daily)
        local View = require("multistats/view")
        local v = View.derive(f, NOW)
        assert.equal(60, v.today_sec)
    end)

    it("imports the setup file and deletes it only after saving", function()
        local store = memStore()
        local s = newSync(fakeServer(), store)
        s.fs.files["/k/multistats-setup.txt"] = "app_key=a\napp_secret=b\nrefresh_token=c\n"
        assert.equal("imported", s:importSetup("/k/multistats-setup.txt", Text.parseSetup))
        assert.is_nil(s.fs.files["/k/multistats-setup.txt"])
        assert.equal("c", store.data.dropbox.refresh_token)
        assert.is_nil(s:importSetup("/k/multistats-setup.txt", Text.parseSetup))
    end)

    it("keeps an invalid setup file in place", function()
        local s = newSync(fakeServer(), memStore())
        s.fs.files["/k/setup"] = "app_key=a\n"
        assert.equal("invalid", s:importSetup("/k/setup", Text.parseSetup))
        assert.is_not_nil(s.fs.files["/k/setup"])
    end)
end)
