--[[
Page planning for the stats screen. Fixed blocks move to the next page whole
when they don't fit; lists of rows split, so a long "Currently reading" or
"All books" list fills the rest of a page and continues on the next one.
--]]
local Layout = {}

--- blocks: list of either { h = height } (fixed) or
---   { head = h, cont_head = h, sep = h, rows = { h1, h2, ... } } (splittable;
---   head/cont_head include the section title and card frame).
--- Returns pages, each a list of { block = i } or { block = i, from = a, to = b, cont = bool }.
function Layout.plan(blocks, avail)
    local pages, page, used = {}, nil, 0
    local function newPage()
        page, used = {}, 0
        pages[#pages + 1] = page
    end
    newPage()
    for i, b in ipairs(blocks) do
        if b.rows then
            local k, first = 1, true
            while k <= #b.rows do
                local head = first and b.head or b.cont_head
                if used > 0 and used + head + b.rows[k] > avail then newPage() end
                local j, h = k, head + b.rows[k]
                while j < #b.rows and used + h + b.sep + b.rows[j + 1] <= avail do
                    j = j + 1
                    h = h + b.sep + b.rows[j]
                end
                page[#page + 1] = { block = i, from = k, to = j, cont = not first }
                used = used + h
                k, first = j + 1, false
                if k <= #b.rows then newPage() end
            end
        else
            if used > 0 and used + b.h > avail then newPage() end
            page[#page + 1] = { block = i }
            used = used + b.h
        end
    end
    return pages
end

return Layout
