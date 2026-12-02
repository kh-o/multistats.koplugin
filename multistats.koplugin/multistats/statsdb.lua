--[[
Reads KOReader's statistics DB. READ-ONLY: the DB is opened with mode "ro"
and only SELECTs are run. Never writes, never touches the statistics plugin.
--]]
local StatsDB = {}

local BOOKS_SQL = [[
    SELECT b.title, b.authors, b.total_read_time, b.last_open,
           (SELECT MAX(CAST(p.page AS REAL) / p.total_pages)
              FROM page_stat_data p
             WHERE p.id_book = b.id AND p.total_pages > 0)
      FROM book b
     WHERE b.total_read_time > 0
]]

-- Bucketed by the device's local day, the same way KOReader's own stats do.
local DAYS_SQL = [[
    SELECT date(start_time, 'unixepoch', 'localtime') AS d, SUM(duration)
      FROM page_stat_data
     GROUP BY d
]]

local function num(v)
    if v == nil then return nil end
    return tonumber(v)
end

local function each(conn, sql, fn)
    local stmt = conn:prepare(sql)
    local row = stmt:step()
    while row do
        fn(row)
        row = stmt:step()
    end
    stmt:close()
end

--- @param path string path to statistics.sqlite3
--- @param SQ3 table lua-ljsqlite3 module
--- @param file_exists function(path) -> bool
-- @treturn table|nil books rows
-- @treturn table|string days rows, or an error string ("no_db", "db_error")
function StatsDB.read(path, SQ3, file_exists)
    if not file_exists(path) then return nil, "no_db" end
    local ok, conn = pcall(SQ3.open, path, "ro")
    if not ok or not conn then return nil, "db_error" end
    local books, days = {}, {}
    local ok_q, err = pcall(function()
        each(conn, BOOKS_SQL, function(r)
            books[#books + 1] = {
                title = r[1] and tostring(r[1]) or nil,
                authors = r[2] and tostring(r[2]) or nil,
                read_sec = num(r[3]) or 0,
                last_read = num(r[4]) or 0,
                progress_frac = num(r[5]),
            }
        end)
        each(conn, DAYS_SQL, function(r)
            if r[1] then days[#days + 1] = { tostring(r[1]), num(r[2]) or 0 } end
        end)
    end)
    pcall(conn.close, conn)
    if not ok_q then return nil, "db_error", err end
    return books, days
end

return StatsDB
