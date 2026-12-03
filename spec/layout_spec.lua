package.path = "multistats.koplugin/?.lua;" .. package.path

local Layout = require("multistats/layout")

local function rows(n, h, calls)
    return function(k)
        if calls then calls[#calls + 1] = k end
        if k <= n then return h end
    end
end

describe("layout.fit", function()
    it("fits as many rows as the room allows", function()
        -- head 10 + 20 + (2+20) + (2+20) = 74 <= 80; a 4th row would be 96
        assert.equal(3, Layout.fit(80, 10, 2, rows(10, 20)))
    end)

    it("stops at the last row", function()
        assert.equal(2, Layout.fit(1000, 10, 2, rows(2, 20)))
    end)

    it("respects max", function()
        assert.equal(3, Layout.fit(1000, 10, 2, rows(10, 20), 3))
    end)

    it("returns 0 when not even one row fits", function()
        assert.equal(0, Layout.fit(25, 10, 2, rows(5, 20)))
        assert.equal(0, Layout.fit(100, 10, 2, rows(0, 20)))
    end)

    it("only asks for rows up to the first that doesn't fit", function()
        local calls = {}
        Layout.fit(80, 10, 2, rows(200, 20, calls))
        assert.same({ 1, 2, 3, 4 }, calls)
    end)
end)
