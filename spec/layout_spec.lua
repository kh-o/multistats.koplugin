package.path = "multistats.koplugin/?.lua;" .. package.path

local Layout = require("multistats/layout")

local function rows(n, h)
    local t = {}
    for i = 1, n do t[i] = h end
    return t
end

describe("layout", function()
    it("moves a fixed block that doesn't fit to the next page", function()
        local pages = Layout.plan({ { h = 60 }, { h = 50 } }, 100)
        assert.same({ { { block = 1 } }, { { block = 2 } } }, pages)
    end)

    it("splits a row list to fill the rest of the page", function()
        -- 40 used; list head 10, rows 15 with 1px separators: 10+15+1+15 = 41 <= 60 left
        local list = { head = 10, cont_head = 10, sep = 1, rows = rows(4, 15) }
        local pages = Layout.plan({ { h = 40 }, list }, 100)
        assert.same({
            { { block = 1 }, { block = 2, from = 1, to = 3, cont = false } },
            { { block = 2, from = 4, to = 4, cont = true } },
        }, pages)
    end)

    it("starts a list on a new page when not even one row fits", function()
        local list = { head = 10, cont_head = 10, sep = 1, rows = rows(2, 15) }
        local pages = Layout.plan({ { h = 80 }, list }, 100)
        assert.same({ block = 2, from = 1, to = 2, cont = false }, pages[2][1])
        assert.equal(2, #pages)
    end)

    it("puts at least one row on an empty page even if it overflows", function()
        local list = { head = 10, cont_head = 10, sep = 1, rows = rows(2, 200) }
        local pages = Layout.plan({ list }, 100)
        assert.same({ { { block = 1, from = 1, to = 1, cont = false } }, { { block = 1, from = 2, to = 2, cont = true } } }, pages)
    end)

    it("continues with following blocks after a split list", function()
        local list = { head = 10, cont_head = 10, sep = 0, rows = rows(10, 20) }
        local pages = Layout.plan({ list, { h = 30 } }, 100)
        -- 4 rows per page (10 + 4*20 = 90), 10 rows -> pages of 4, 4, 2, then the fixed block fits after
        assert.equal(3, #pages)
        assert.same({ block = 1, from = 9, to = 10, cont = true }, pages[3][1])
        assert.same({ block = 2 }, pages[3][2])
    end)
end)
