--[[
Turns a received summary into the numbers the screen shows, as of the
viewer's "now". Day-based figures are recomputed in the publisher's time
zone so an old summary doesn't keep showing yesterday's "today".
--]]
local Dates = require("multistats/dates")

local View = {
    READING_WINDOW_SEC = 14 * 86400,
    MAX_READING = 3,
}

function View.derive(s, now)
    local tz = tonumber(s.tz_offset_min) or 0
    local today = Dates.localDay(now, tz)
    local yesterday = Dates.addDays(today, -1)

    local by_day = {}
    for _, row in ipairs(s.daily or {}) do
        if type(row) == "table" and Dates.parse(row[1]) then
            by_day[row[1]] = tonumber(row[2]) or 0
        end
    end
    local function sec(day) return by_day[day] or 0 end

    local week_start = Dates.weekStart(today)
    local week_sec, prev_week_sec = 0, 0
    local days_into_week = Dates.weekday(today) -- 0..6
    for i = 0, days_into_week do
        week_sec = week_sec + sec(Dates.addDays(week_start, i))
        prev_week_sec = prev_week_sec + sec(Dates.addDays(week_start, i - 7))
    end

    local last7 = {}
    for i = 6, 0, -1 do
        local day = Dates.addDays(today, -i)
        last7[#last7 + 1] = {
            day = day,
            sec = sec(day),
            label = Dates.SHORT_WEEKDAYS[Dates.weekday(day) + 1],
            is_today = i == 0,
        }
    end

    local sum30, active30 = 0, 0
    for i = 0, 29 do
        local v = sec(Dates.addDays(today, -i))
        sum30 = sum30 + v
        if v > 0 then active30 = active30 + 1 end
    end

    local streak = 0
    if type(s.streak) == "table" and type(s.streak.last_day) == "string"
            and s.streak.last_day >= yesterday then
        streak = tonumber(s.streak.days) or 0
    end

    local books = type(s.books) == "table" and s.books or {}
    local reading = {}
    for _, b in ipairs(books) do
        if #reading >= View.MAX_READING then break end
        if (tonumber(b.last_read) or 0) >= now - View.READING_WINDOW_SEC then
            reading[#reading + 1] = b
        end
    end

    local totals = type(s.totals) == "table" and s.totals or {}
    return {
        name = s.name or s.id or "?",
        today_sec = sec(today),
        week_sec = week_sec,
        prev_week_sec = prev_week_sec,
        last7 = last7,
        avg30_sec = math.floor(sum30 / 30),
        active30 = active30,
        streak_days = streak,
        all_time_sec = tonumber(totals.all_time_sec) or 0,
        book_count = tonumber(totals.books) or #books,
        reading = reading,
        books = books,
        age_sec = math.max(0, now - (tonumber(s.generated_at) or now)),
    }
end

return View
