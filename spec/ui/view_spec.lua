-- spec/ui/view_spec.lua
-- Tests for the View container

require("spec_helper")

local View = require("./ui/view")
local Button = require("./ui/button")

local function make_button(id)
    return Button.new({ label = id, custom_id = id })
end

describe("View", function()
    it("creates a view with no items", function()
        local view = View.new()

        assert.equals(0, #view.items)
        assert.equals(false, view.stopped)
    end)

    it("stores a timeout in milliseconds", function()
        local view = View.new({ timeout = 30000 })

        assert.equals(30000, view.timeout_ms)
    end)

    it("adds an item and assigns row automatically", function()
        local view = View.new()
        local button = make_button("b1")
        view:add(button)

        assert.equals(1, #view.items)
        assert.equals(0, button.row)
    end)

    it("packs up to 5 items per row before moving to the next", function()
        local view = View.new()
        for i = 1, 5 do
            view:add(make_button("b" .. i))
        end
        local overflow = make_button("b6")
        view:add(overflow)

        assert.equals(1, overflow.row)
    end)

    it("errors when all 5 rows are full", function()
        local view = View.new()
        for i = 1, 25 do
            view:add(make_button("b" .. i))
        end

        assert.has_error(function()
            view:add(make_button("overflow"))
        end)
    end)

    it("respects an explicit row on the item", function()
        local view = View.new()
        local button = make_button("b1")
        button.row = 3
        view:add(button)

        assert.equals(3, button.row)
    end)

    it("removes an item by reference", function()
        local view = View.new()
        local button = make_button("b1")
        view:add(button)
        view:remove(button)

        assert.equals(0, #view.items)
    end)

    it("removes an item by custom_id", function()
        local view = View.new()
        view:add(make_button("b1"))
        view:remove("b1")

        assert.equals(0, #view.items)
    end)

    it("clears all items", function()
        local view = View.new()
        view:add(make_button("b1"))
        view:add(make_button("b2"))
        view:clear()

        assert.equals(0, #view.items)
    end)

    it("updates the timeout", function()
        local view = View.new()
        view:timeout(60000)

        assert.equals(60000, view.timeout_ms)
    end)

    it("serializes items grouped into action rows", function()
        local view = View.new()
        view:add(make_button("b1"))
        local components = view:to_components()

        assert.equals(1, #components)
        assert.equals(1, components[1].type)
        assert.equals(1, #components[1].components)
    end)

    it("produces separate action rows for explicit rows", function()
        local view = View.new()
        local b1 = make_button("b1")
        b1.row = 0
        local b2 = make_button("b2")
        b2.row = 1
        view:add(b1)
        view:add(b2)

        local components = view:to_components()

        assert.equals(2, #components)
    end)

    it("marks the view as stopped", function()
        local view = View.new()
        view:stop()

        assert.equals(true, view.stopped)
    end)

    it("sets view reference on attached items", function()
        local view = View.new()
        local button = make_button("b1")
        view:add(button)

        assert.equals(view, button.view)
    end)

    it("finds an attached item by custom_id", function()
        local view = View.new()
        local button = make_button("b1")
        view:add(button)

        assert.equals(button, view:find_item("b1"))
        assert.is_nil(view:find_item("missing"))
    end)

    it("frees row weight when removing an item", function()
        local view = View.new()
        local buttons = {}
        for i = 1, 5 do
            buttons[i] = make_button("b" .. i)
            view:add(buttons[i])
        end
        view:remove(buttons[3])

        local replacement = make_button("replacement")
        view:add(replacement)

        assert.equals(0, replacement.row)
    end)

    it("resets row weights when cleared", function()
        local view = View.new()
        for i = 1, 6 do
            view:add(make_button("b" .. i))
        end
        view:clear()

        local fresh = make_button("fresh")
        view:add(fresh)

        assert.equals(0, fresh.row)
    end)

    it("preserves Item inheritance on Button and Select", function()
        local class = require("./core/class")
        local Select = require("./ui/select")
        local btn = Button.new({ custom_id = "b1" })
        local sel = Select.new({ custom_id = "s1" })

        assert.equals(Button, getmetatable(btn))
        assert.equals(Select, getmetatable(sel))
        assert.equals("Item", Button._parent._name)
        assert.equals(Button._parent, Select._parent)
        assert.is_true(class.isInstanceOf(btn, Button._parent))
        assert.is_true(class.isInstanceOf(sel, Select._parent))
        btn:set_row(2)
        assert.equals(2, btn.row)
    end)

    it("recomputes row weights after set_row and handles mutated out-of-range rows safely on remove", function()
        local view = View.new()
        local buttons = {}
        for i = 1, 5 do
            buttons[i] = make_button("b" .. i)
            view:add(buttons[i])
        end
        buttons[1]:set_row(2)

        local replacement = make_button("r1")
        view:add(replacement)
        assert.equals(0, replacement.row)

        buttons[2].row = 0 / 0
        assert.has_no.errors(function()
            view:remove(buttons[2])
        end)

        local Select = require("./ui/select")
        assert.has_error(function() Button.new({ custom_id = "bad", row = 1.5 }) end)
        assert.has_error(function() Select.new({ custom_id = "bad", row = 0 / 0 }) end)
        assert.has_error(function()
            local bad = make_button("bad")
            bad.row = 0 / 0
            view:add(bad)
        end)

        local link = Button.new({ label = "Docs", url = "https://example.com" }):to_component()
        assert.equals(5, link.style)
        assert.equals("https://example.com", link.url)
        assert.is_nil(link.custom_id)

        local prem = Button.new({ sku_id = "12345" }):to_component()
        assert.equals(6, prem.style)
        assert.equals("12345", prem.sku_id)
        assert.is_nil(prem.label)

        local ch = Select.new({ custom_id = "ch", select_type = "channel", channel_types = { 0 }, disabled = true }):to_component()
        assert.equals(8, ch.type)
        assert.is_nil(ch.options)
        assert.same({ 0 }, ch.channel_types)
        assert.is_true(ch.disabled)
    end)

    it("reflects direct item.row mutation on attached items during subsequent add()", function()
        local view = View.new()
        local row0 = {}
        for i = 1, 5 do
            row0[i] = make_button("r0_" .. i)
            view:add(row0[i])
        end

        -- Fill row 1 with 4 items
        for i = 1, 4 do
            local btn = make_button("r1_" .. i)
            btn.row = 1
            view:add(btn)
        end

        -- Directly move row0[5] to row 1 (without set_row): row 0 now has 4, row 1 now has 5
        row0[5].row = 1

        local refill = make_button("refill_r0")
        view:add(refill)
        assert.equals(0, refill.row)

        local skip_r1 = make_button("skip_r1")
        view:add(skip_r1)
        assert.equals(2, skip_r1.row)
    end)
end)
