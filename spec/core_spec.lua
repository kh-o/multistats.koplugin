package.path = "multistats.koplugin/?.lua;" .. package.path

local Dates = require("multistats/dates")
local Summary = require("multistats/summary")
local View = require("multistats/view")
local Text = require("multistats/text")

-- 2026-12-02 15:00 UTC (a Wednesday)
local NOW = 1796223600

describe("dates", function()
    it("round-trips day numbers", function()
        assert.equal(0, Dates.toNumber("1970-01-01"))
        assert.equal("2024-02-29", Dates.addDays("2024-02-28", 1))
        assert.equal("2026-01-01", Dates.addDays("2025-12-31", 1))
        assert.equal("2025-12-31", Dates.addDays("2026-01-01", -1))
    end)
    it("finds Monday-based weeks", function()
        assert.equal(2, Dates.weekday("2026-12-02")) -- Wednesday
        assert.equal("2026-11-30", Dates.weekStart("2026-12-02"))
        assert.equal("2026-11-30", Dates.weekStart("2026-11-30"))
        assert.equal("2026-11-30", Dates.weekStart("2026-12-06")) -- Sunday
    end)
    it("applies the publisher's offset to local days", function()
        assert.equal("2026-12-02", Dates.localDay(NOW, 0))
        -- 15:00 UTC is 00:00 next day at UTC+9
        assert.equal("2026-12-03", Dates.localDay(NOW, 540))
        assert.equal("2026-12-02", Dates.localDay(NOW, -300))
    end)
    it("rejects malformed days", function()
        assert.is_nil(Dates.toNumber("2026-1-2"))
        assert.is_nil(Dates.toNumber(nil))
    end)
end)

describe("summary.computeStreak", function()
    local today = "2026-12-02"
    it("counts back from today", function()
        local d = { ["2026-12-02"] = 600, ["2026-12-01"] = 600, ["2026-11-30"] = 600, ["2026-11-28"] = 600 }
        local n, last = Summary.computeStreak(d, today)
        assert.equal(3, n)
        assert.equal("2026-12-02", last)
    end)
    it("keeps a streak alive when today has no reading yet", function()
        local d = { ["2026-12-01"] = 600, ["2026-11-30"] = 600 }
        local n, last = Summary.computeStreak(d, today)
        assert.equal(2, n)
        assert.equal("2026-12-01", last)
    end)
    it("is zero when the last read was two days ago", function()
        local n, last = Summary.computeStreak({ ["2026-11-30"] = 600 }, today)
        assert.equal(0, n)
        assert.is_nil(last)
    end)
    it("ignores days under a minute", function()
        local n = Summary.computeStreak({ ["2026-12-02"] = 30 }, today)
        assert.equal(0, n)
    end)
end)

describe("summary.build", function()
    local function build(books, days)
        return Summary.build{
            name = "Alex", id = "alex", now = NOW, tz_offset_min = 0, version = "0.1.0",
            books = books or {}, days = days or {},
        }
    end

    it("keeps only the last 90 days of non-zero daily totals, sorted", function()
        local days = { { "2026-12-02", 100 }, { "2026-09-04", 50 }, { "2026-09-03", 50 }, { "2026-11-01", 0 } }
        local s = build(nil, days)
        assert.same({ { "2026-09-04", 50 }, { "2026-12-02", 100 } }, s.daily)
    end)

    it("sorts books by last read, caps the list, totals every book", function()
        local books = {}
        for i = 1, 250 do
            books[i] = { title = "B" .. i, authors = "A", read_sec = 10, last_read = i, progress_frac = 0.5 }
        end
        books[251] = { title = "Never read", read_sec = 0, last_read = 999 }
        local s = build(books)
        assert.equal(200, #s.books)
        assert.equal("B250", s.books[1].title)
        assert.equal(2500, s.totals.all_time_sec)
        assert.equal(250, s.totals.books)
        assert.equal(50, s.books[1].progress)
    end)

    it("clamps progress and handles missing values", function()
        local s = build({
            { title = "", authors = "N/A", read_sec = 5, last_read = 1, progress_frac = 1.7 },
            { title = "X", read_sec = 5, last_read = 2 },
        })
        assert.equal("X", s.books[1].title)
        assert.is_nil(s.books[1].progress)
        assert.equal("Untitled", s.books[2].title)
        assert.is_nil(s.books[2].authors)
        assert.equal(100, s.books[2].progress)
    end)

    it("produces a valid schema-1 envelope", function()
        local s = build()
        assert.is_true(Summary.isValid(s))
        assert.equal(1, s.schema)
        assert.equal(NOW, s.generated_at)
        assert.is_false(Summary.isValid({ schema = 2, id = "x", generated_at = 1 }))
        assert.is_false(Summary.isValid("nope"))
    end)
end)

describe("view.derive", function()
    local base = {
        schema = 1, id = "alex", name = "Alex", generated_at = NOW, tz_offset_min = 0,
        totals = { all_time_sec = 7200, books = 2 },
        streak = { days = 5, last_day = "2026-12-02" },
        daily = { { "2026-11-24", 600 }, { "2026-11-30", 1200 }, { "2026-12-01", 600 }, { "2026-12-02", 300 } },
        books = {
            { title = "Now", read_sec = 100, last_read = NOW - 3600, progress = 40 },
            { title = "Old", read_sec = 100, last_read = NOW - 30 * 86400, progress = 90 },
        },
    }

    it("computes today, this week and last week to date", function()
        local v = View.derive(base, NOW)
        assert.equal(300, v.today_sec)
        assert.equal(2100, v.week_sec)       -- Mon 30th .. Wed 2nd
        assert.equal(600, v.prev_week_sec)   -- Mon 24th .. Wed 26th
        assert.equal(7, #v.last7)
        assert.equal("Wed", v.last7[7].label)
        assert.is_true(v.last7[7].is_today)
        assert.equal(5, v.streak_days)
        assert.equal(1, #v.reading)
        assert.equal(0, v.age_sec)
        assert.equal(90, v.avg30_sec) -- 2700 s over 30 days
        assert.equal(4, v.active30)
    end)

    it("lists at most 3 books as currently reading, most recent first", function()
        local books = {}
        for i = 1, 5 do books[i] = { title = "B" .. i, last_read = NOW - i * 3600 } end
        local v = View.derive({ schema = 1, id = "x", generated_at = NOW, books = books }, NOW)
        assert.equal(3, #v.reading)
        assert.equal("B1", v.reading[1].title)
        assert.equal("B3", v.reading[3].title)
    end)

    it("rolls over: yesterday's summary shows 0 today and keeps the streak", function()
        local v = View.derive(base, NOW + 86400)
        assert.equal(0, v.today_sec)
        assert.equal(5, v.streak_days)
        assert.equal(86400, v.age_sec)
    end)

    it("drops the streak once it is broken", function()
        local v = View.derive(base, NOW + 2 * 86400)
        assert.equal(0, v.streak_days)
    end)

    it("uses the publisher's time zone, not the viewer's", function()
        local s = {}
        for k, val in pairs(base) do s[k] = val end
        s.tz_offset_min = 540 -- NOW is already 2026-12-03 for this publisher
        local v = View.derive(s, NOW)
        assert.equal(0, v.today_sec)
        assert.equal("2026-12-03", v.last7[7].day)
    end)

    it("survives a minimal file", function()
        local v = View.derive({ schema = 1, id = "x", generated_at = NOW }, NOW)
        assert.equal(0, v.week_sec)
        assert.equal(0, v.streak_days)
        assert.equal("x", v.name)
        assert.same({}, v.books)
    end)
end)

describe("text", function()
    it("parses the setup file", function()
        local t = Text.parseSetup("\239\187\191# Multi stats\r\napp_key = abc\r\n"
            .. "app_secret=\"def\"\r\nrefresh_token: ghi \r\n")
        assert.same({ app_key = "abc", app_secret = "def", refresh_token = "ghi" }, t)
    end)
    it("reports a missing setup value", function()
        local t, err = Text.parseSetup("app_key=a\napp_secret=b\n")
        assert.is_nil(t)
        assert.equal("missing refresh_token", err)
    end)
    it("turns names into file ids", function()
        assert.equal("alex", Text.nameToId("Alex"))
        assert.equal("mary-jane", Text.nameToId("  Mary Jane! "))
        assert.equal("jos", Text.nameToId("José")) -- non-ASCII dropped; display name keeps it
        assert.is_nil(Text.nameToId("!!!"))
        assert.equal(32, #Text.nameToId(string.rep("a", 40)))
    end)
    it("formats durations", function()
        assert.equal("0m", Text.duration(0))
        assert.equal("<1m", Text.duration(20))
        assert.equal("42m", Text.duration(42 * 60))
        assert.equal("5h 10m", Text.duration(5 * 3600 + 600))
        assert.equal("2h", Text.duration(7200))
        assert.equal("212h", Text.duration(212 * 3600 + 59))
    end)
    it("formats ages", function()
        assert.equal("just now", Text.ago(10))
        assert.equal("12 min ago", Text.ago(720))
        assert.equal("2 h ago", Text.ago(7300))
        assert.equal("3 days ago", Text.ago(3 * 86400))
    end)
end)
