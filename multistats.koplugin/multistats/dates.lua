--[[
Calendar helpers on ISO day strings ("YYYY-MM-DD"). Pure Lua, no KOReader deps.
Day numbers count days since 1970-01-01 (proleptic Gregorian).
--]]
local floor = math.floor

local Dates = {}

-- Howard Hinnant's days_from_civil / civil_from_days.
local function daysFromCivil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

local function civilFromDays(z)
    z = z + 719468
    local era = floor(z / 146097)
    local doe = z - era * 146097
    local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
    local mp = floor((5 * doy + 2) / 153)
    local d = doy - floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and mp + 3 or mp - 9
    if m <= 2 then y = y + 1 end
    return y, m, d
end

function Dates.parse(day)
    if type(day) ~= "string" then return nil end
    local y, m, d = day:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return nil end
    return tonumber(y), tonumber(m), tonumber(d)
end

function Dates.toNumber(day)
    local y, m, d = Dates.parse(day)
    if not y then return nil end
    return daysFromCivil(y, m, d)
end

function Dates.fromNumber(n)
    local y, m, d = civilFromDays(n)
    return string.format("%04d-%02d-%02d", y, m, d)
end

function Dates.addDays(day, n)
    return Dates.fromNumber(Dates.toNumber(day) + n)
end

--- 0 = Monday … 6 = Sunday.
function Dates.weekday(day)
    return (Dates.toNumber(day) + 3) % 7
end

--- Monday of the week holding `day`.
function Dates.weekStart(day)
    return Dates.addDays(day, -Dates.weekday(day))
end

--- Local calendar day of a Unix timestamp, for a UTC offset in minutes.
function Dates.localDay(ts, tz_offset_min)
    local n = floor((ts + (tz_offset_min or 0) * 60) / 86400)
    return Dates.fromNumber(n)
end

--- This device's UTC offset in minutes at `now` (DST aware).
function Dates.tzOffsetMin(now)
    now = now or os.time()
    local loc = os.date("*t", now)
    local utc = os.date("!*t", now)
    utc.isdst = loc.isdst
    return floor(os.difftime(os.time(loc), os.time(utc)) / 60 + 0.5)
end

Dates.SHORT_WEEKDAYS = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }

return Dates
