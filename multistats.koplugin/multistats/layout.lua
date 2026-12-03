--[[
Fits a list of rows into the space left on a page. The stats screen has a
fixed two-page layout; each book list shows only as many rows as fit.
--]]
local Layout = {}

--- How many rows fit in `room`: the list's head (section title and card
--- frame) plus rows separated by `sep`. row_h(k) returns row k's height, or
--- nil when there are no more rows; it is called lazily, so rows that won't be
--- shown are never built. Returns 0 when not even the first row fits.
function Layout.fit(room, head, sep, row_h, max)
    local used, n = head, 0
    while not max or n < max do
        local h = row_h(n + 1)
        if not h then break end
        local add = (n > 0 and sep or 0) + h
        if used + add > room then break end
        used = used + add
        n = n + 1
    end
    return n
end

return Layout
