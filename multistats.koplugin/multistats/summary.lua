--[[
Builds the shared summary (schema 1) from rows read out of KOReader's
statistics DB. Pure Lua: no KOReader deps, no I/O.
--]]
local Dates = require("multistats/dates")

local Summary = {
    SCHEMA = 1,
    DAILY_DAYS = 90,
    MAX_BOOKS = 200,
    STREAK_MIN_SEC = 60,
}

--- Streak of consecutive days with at least STREAK_MIN_SEC, ending today or
--- yesterday. `day_secs` maps "YYYY-MM-DD" -> seconds.
-- @treturn number days
-- @treturn string|nil last day of the streak
function Summary.computeStreak(day_secs, today)
    local function read(day) return (day_secs[day] or 0) >= Summary.STREAK_MIN_SEC end
    local start
    if read(today) then
        start = today
    else
        local yesterday = Dates.addDays(today, -1)
        if read(yesterday) then start = yesterday end
    end
    if not start then return 0, nil end
    local n, day = 0, start
    while read(day) do
        n = n + 1
        day = Dates.addDays(day, -1)
    end
    return n, start
end

--- @param input table
--   name, id, now, tz_offset_min, version
--   books: { {title, authors, read_sec, last_read, progress_frac}, ... }
--   days:  { {day, sec}, ... } publisher-local days
function Summary.build(input)
    local now = input.now
    local tz = input.tz_offset_min or 0
    local today = Dates.localDay(now, tz)
    local first_daily = Dates.addDays(today, -(Summary.DAILY_DAYS - 1))

    local day_secs, daily = {}, {}
    for _, row in ipairs(input.days or {}) do
        local day, sec = row[1], tonumber(row[2]) or 0
        if Dates.parse(day) and sec > 0 then
            day_secs[day] = (day_secs[day] or 0) + sec
        end
    end
    for day, sec in pairs(day_secs) do
        if day >= first_daily and day <= today then
            daily[#daily + 1] = { day, math.floor(sec) }
        end
    end
    table.sort(daily, function(a, b) return a[1] < b[1] end)

    local streak_days, streak_last = Summary.computeStreak(day_secs, today)

    local books, total = {}, 0
    for _, b in ipairs(input.books or {}) do
        local read_sec = math.floor(tonumber(b.read_sec) or 0)
        if read_sec > 0 then
            total = total + read_sec
            local progress
            local frac = tonumber(b.progress_frac)
            if frac then
                progress = math.floor(math.max(0, math.min(1, frac)) * 100 + 0.5)
            end
            books[#books + 1] = {
                title = (b.title and b.title ~= "") and b.title or "Untitled",
                authors = (b.authors and b.authors ~= "" and b.authors ~= "N/A") and b.authors or nil,
                progress = progress,
                read_sec = read_sec,
                last_read = math.floor(tonumber(b.last_read) or 0),
            }
        end
    end
    local book_count = #books
    table.sort(books, function(a, b)
        if a.last_read ~= b.last_read then return a.last_read > b.last_read end
        return a.title < b.title
    end)
    for i = #books, Summary.MAX_BOOKS + 1, -1 do books[i] = nil end

    return {
        schema = Summary.SCHEMA,
        name = input.name,
        id = input.id,
        generated_at = now,
        tz_offset_min = tz,
        plugin_version = input.version,
        totals = { all_time_sec = total, books = book_count },
        streak = { days = streak_days, last_day = streak_last },
        daily = daily,
        books = books,
    }
end

local function str(v, fallback)
    if type(v) == "string" and v ~= "" then return v end
    if type(v) == "number" then return tostring(v) end
    return fallback
end

local function num(v)
    v = tonumber(v)
    if v and v == v and v ~= math.huge and v ~= -math.huge then return v end
end

--- Returns a cleaned copy of a received summary, safe for the viewer:
--- strings are strings, numbers are numbers, bad rows are dropped.
--- Returns nil when the envelope itself is unusable.
function Summary.normalize(t)
    if not Summary.isValid(t) then return nil end
    local out = {
        schema = t.schema,
        id = t.id,
        name = str(t.name, t.id),
        generated_at = num(t.generated_at),
        tz_offset_min = num(t.tz_offset_min) or 0,
        plugin_version = str(t.plugin_version),
        totals = {},
        streak = {},
        daily = {},
        books = {},
    }
    if type(t.totals) == "table" then
        out.totals.all_time_sec = num(t.totals.all_time_sec)
        out.totals.books = num(t.totals.books)
    end
    if type(t.streak) == "table" then
        out.streak.days = num(t.streak.days)
        out.streak.last_day = str(t.streak.last_day)
    end
    if type(t.daily) == "table" then
        for _, row in ipairs(t.daily) do
            if type(row) == "table" and type(row[1]) == "string" and num(row[2]) then
                out.daily[#out.daily + 1] = { row[1], num(row[2]) }
            end
        end
    end
    if type(t.books) == "table" then
        for _, b in ipairs(t.books) do
            if type(b) == "table" then
                local p = num(b.progress)
                out.books[#out.books + 1] = {
                    title = str(b.title, "Untitled"),
                    authors = str(b.authors),
                    progress = p and math.floor(math.max(0, math.min(100, p))) or nil,
                    read_sec = num(b.read_sec),
                    last_read = num(b.last_read) or 0,
                }
            end
        end
    end
    return out
end

--- Checks that a decoded file looks like a summary we can show.
function Summary.isValid(t)
    return type(t) == "table"
        and t.schema == Summary.SCHEMA
        and type(t.id) == "string" and t.id ~= ""
        and type(t.generated_at) == "number"
end

return Summary
