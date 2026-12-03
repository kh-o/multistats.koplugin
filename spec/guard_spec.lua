package.path = "multistats.koplugin/?.lua;" .. package.path

local Guard = require("multistats/guard")

describe("guard", function()
    it("passes arguments and results through", function()
        local f = Guard.wrap("t", function(a, b, c) return a + b, c end)
        local x, y = f(1, 2, nil)
        assert.equal(3, x)
        assert.is_nil(y)
    end)

    it("catches errors and reports them with a traceback", function()
        local seen
        local f = Guard.wrap("menu.sync", function() error("boom") end, function(label, msg) seen = { label, msg } end)
        assert.has_no.errors(function() assert.is_nil(f()) end)
        assert.equal("menu.sync", seen[1])
        assert.truthy(seen[2]:find("boom"))
        assert.truthy(seen[2]:find("traceback"))
    end)

    it("survives an error in the error handler", function()
        local f = Guard.wrap("t", function() error("a") end, function() error("b") end)
        assert.has_no.errors(f)
    end)

    it("wraps menu items, sub menus and button rows", function()
        local errors = 0
        local on_error = function() errors = errors + 1 end
        local bad = function() error("x") end
        local items = Guard.wrapItems({
            { text_func = bad, checked_func = bad, enabled_func = bad, callback = bad,
              sub_item_table = { { callback = bad } } },
            { { text = "Cancel", callback = bad }, { text = "OK", ok_callback = bad } },
            { text_func = function() return "fine" end },
        }, "menu", on_error)
        assert.equal("Multi stats", items[1].text_func())
        assert.is_false(items[1].checked_func())
        assert.is_true(items[1].enabled_func())
        items[1].callback()
        items[1].sub_item_table[1].callback()
        items[2][1].callback()
        items[2][2].ok_callback()
        assert.equal("fine", items[3].text_func())
        assert.equal(7, errors)
    end)
end)
