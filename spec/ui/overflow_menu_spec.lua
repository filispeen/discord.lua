require("spec_helper")

local discord = require("init")
local enums = require("./core/enums")
local MenuActionItem = require("./ui/menu_action_item")
local OverflowMenu = require("./ui/overflow_menu")
local ActionRow = require("./ui/action_row")
local Button = require("./ui/button")
local Select = require("./ui/select")
local Section = require("./ui/section")
local TextDisplay = require("./ui/text_display")
local Collapsible = require("./ui/collapsible")
local Container = require("./ui/container")
local View = require("./ui/view")

describe("MenuActionItem and OverflowMenu", function()
    it("exports OverflowMenu and MenuActionItem on discord.ui", function()
        assert.equals(OverflowMenu, discord.ui.OverflowMenu)
        assert.equals(MenuActionItem, discord.ui.MenuActionItem)
    end)

    it("builds and validates MenuActionItem across DEFAULT, DANGER, and LINK styles", function()
        local cb = function() end
        local def_item = MenuActionItem.new({
            label = "Edit",
            description = "Edit this item",
            emoji = "<:pencil:12345>",
            callback = cb,
        })
        local def_payload = def_item:to_component()
        assert.equals(26, def_payload.type)
        assert.equals(enums.MENU_ACTION_ITEM_STYLE.DEFAULT, def_payload.style)
        assert.is_truthy(def_payload.custom_id:match("^menu_action_item_"))
        assert.equals("Edit", def_payload.label)
        assert.equals("Edit this item", def_payload.description)
        assert.same({ id = "12345", name = "pencil", animated = false }, def_payload.emoji)
        assert.equals(cb, def_item.callback)

        local danger_item = MenuActionItem.new({
            label = "Delete",
            style = "danger",
            custom_id = "del_1",
            disabled = true,
            id = 5,
        })
        local danger_payload = danger_item:to_component()
        assert.equals(enums.MENU_ACTION_ITEM_STYLE.DANGER, danger_payload.style)
        assert.equals("del_1", danger_payload.custom_id)
        assert.is_true(danger_payload.disabled)
        assert.equals(5, danger_payload.id)

        local link_item = MenuActionItem.new({
            label = "Docs",
            style = enums.MENU_ACTION_ITEM_STYLE.LINK,
            url = "https://discord.com/developers/docs",
        })
        local link_payload = link_item:to_component()
        assert.equals(enums.MENU_ACTION_ITEM_STYLE.LINK, link_payload.style)
        assert.equals("https://discord.com/developers/docs", link_payload.url)
        assert.is_nil(link_payload.custom_id)

        -- Validation errors
        assert.has_error(function() MenuActionItem.new({ label = "" }) end)
        assert.has_error(function() MenuActionItem.new({ label = string.rep("a", 81) }) end)
        assert.has_error(function() MenuActionItem.new({ label = "Ok", description = string.rep("a", 101) }) end)
        assert.has_error(function() MenuActionItem.new({ label = "Both", custom_id = "x", url = "https://a.b" }) end)
        assert.has_error(function() MenuActionItem.new({ label = "NoUrl", style = "link" }) end)
        assert.has_error(function()
            MenuActionItem.new({ label = "LongUrl", style = "link", url = "https://a.b/" .. string.rep("x", 510) })
        end)
        assert.has_error(function() MenuActionItem.new({ label = "BadStyle", style = 99 }) end)
    end)

    it("enforces 1-8 groups and max 8 total MenuActionItems across all groups", function()
        local menu = OverflowMenu.new({ id = 12 })
        menu:add_group({
            MenuActionItem.new({ label = "One", custom_id = "m1" }),
            MenuActionItem.new({ label = "Two", custom_id = "m2" }),
        }, "Primary")
        menu:add_group({
            label = "Danger Zone",
            components = {
                MenuActionItem.new({ label = "Remove", style = "danger", custom_id = "m3" }),
            },
        })

        local payload = menu:to_component()
        assert.equals(25, payload.type)
        assert.equals(12, payload.id)
        assert.equals(2, #payload.groups)
        assert.equals("Primary", payload.groups[1].label)
        assert.equals(2, #payload.groups[1].components)
        assert.equals("Danger Zone", payload.groups[2].label)
        assert.equals(1, #payload.groups[2].components)

        -- Exceeding 8 total items across groups must fail
        local full_menu = OverflowMenu.new()
        for i = 1, 8 do
            full_menu:add_group({ MenuActionItem.new({ label = "Item " .. i, custom_id = "i" .. i }) })
        end
        assert.equals(8, #full_menu:to_component().groups)
        assert.has_error(function()
            full_menu:add_group({ MenuActionItem.new({ label = "Item 9", custom_id = "i9" }) })
        end)

        local split_menu = OverflowMenu.new()
        split_menu:add_group({
            MenuActionItem.new({ label = "A1", custom_id = "a1" }),
            MenuActionItem.new({ label = "A2", custom_id = "a2" }),
            MenuActionItem.new({ label = "A3", custom_id = "a3" }),
            MenuActionItem.new({ label = "A4", custom_id = "a4" }),
            MenuActionItem.new({ label = "A5", custom_id = "a5" }),
        })
        assert.has_error(function()
            split_menu:add_group({
                MenuActionItem.new({ label = "B1", custom_id = "b1" }),
                MenuActionItem.new({ label = "B2", custom_id = "b2" }),
                MenuActionItem.new({ label = "B3", custom_id = "b3" }),
                MenuActionItem.new({ label = "B4", custom_id = "b4" }),
            })
        end)
    end)

    it("places OverflowMenu inside ActionRow with Button, rejects mixing with Select, and wraps in ActionRow on View", function()
        local menu = OverflowMenu.new({
            groups = { { components = { MenuActionItem.new({ label = "More", custom_id = "more_1" }) } } },
        })
        local btn = Button.new({ label = "Save", custom_id = "save_1" })

        local row = ActionRow.new({ items = { btn, menu } })
        local row_payload = row:to_component()
        assert.equals(1, row_payload.type)
        assert.equals(2, row_payload.components[1].type)
        assert.equals(25, row_payload.components[2].type)

        -- Mixing OverflowMenu with Select must fail (width 5 + 1 > 5)
        local bad_row = ActionRow.new()
        bad_row:add_item(Select.new({ custom_id = "sel_1", options = { { label = "A", value = "a" } } }))
        assert.has_error(function()
            bad_row:add_item(OverflowMenu.new({
                groups = { { components = { MenuActionItem.new({ label = "X", custom_id = "x1" }) } } },
            }))
        end)

        -- Placing OverflowMenu directly in View wraps it in ActionRow, never top-level type 25
        local view = View.new()
        view:add(Button.new({ label = "Ok", custom_id = "ok_1" }))
        view:add(OverflowMenu.new({
            groups = { { components = { MenuActionItem.new({ label = "Extra", custom_id = "extra_1" }) } } },
        }))
        local components = view:to_components()
        assert.equals(1, #components)
        assert.equals(1, components[1].type)
        assert.equals(2, components[1].components[1].type)
        assert.equals(25, components[1].components[2].type)
    end)

    it("supports Section.accessory, View:has_v2(), and recursive View:find_item()", function()
        -- Pure V1 view
        local v1_view = View.new()
        v1_view:add(Button.new({ label = "V1", custom_id = "v1_btn" }))
        assert.is_false(v1_view:has_v2())

        -- View with OverflowMenu directly
        local direct_v2 = View.new()
        direct_v2:add(OverflowMenu.new({
            groups = { { components = { MenuActionItem.new({ label = "Act", custom_id = "direct_act" }) } } },
        }))
        assert.is_true(direct_v2:has_v2())
        assert.equals("direct_act", direct_v2:find_item("direct_act").custom_id)

        -- View with OverflowMenu inside ActionRow
        local row_v2 = View.new()
        row_v2:add(ActionRow.new({
            items = {
                OverflowMenu.new({
                    groups = { { components = { MenuActionItem.new({ label = "RowAct", custom_id = "row_act" }) } } },
                }),
            },
        }))
        assert.is_true(row_v2:has_v2())
        assert.equals("row_act", row_v2:find_item("row_act").custom_id)

        -- View with OverflowMenu inside Section.accessory
        local sec_item = MenuActionItem.new({ label = "SecAct", custom_id = "sec_act" })
        local sec_v2 = View.new()
        sec_v2:add(Section.new({
            components = { TextDisplay.new({ content = "Row text" }) },
            accessory = OverflowMenu.new({ groups = { { components = { sec_item } } } }),
        }))
        assert.is_true(sec_v2:has_v2())
        assert.equals(sec_item, sec_v2:find_item("sec_act"))

        -- View with MenuActionItem inside Collapsible -> Container -> View
        local deep_item = MenuActionItem.new({ label = "DeepAct", custom_id = "deep_act" })
        local deep_view = View.new()
        deep_view:add(Container.new({
            components = {
                Collapsible.new({
                    items = {
                        {
                            label = "Nested",
                            components = {
                                ActionRow.new({
                                    items = {
                                        OverflowMenu.new({
                                            groups = { { components = { deep_item } } },
                                        }),
                                    },
                                }),
                            },
                        },
                    },
                }),
            },
        }))
        assert.is_true(deep_view:has_v2())
        assert.equals(deep_item, deep_view:find_item("deep_act"))
        assert.is_nil(deep_view:find_item(nil))
    end)

    it("enforces 0 groups, >8 groups, UTF-8 group label bounds, PartialEmoji, numeric custom_id, and Bot dispatch", function()
        local PartialEmoji = require("./models/partial_emoji")
        local Bot = require("./commands/bot")

        -- 0 groups rejected in constructor and on to_component()
        assert.has_error(function() OverflowMenu.new({ groups = {} }) end)
        assert.has_error(function() OverflowMenu.new():to_component() end)

        -- Group label bounds: 0 chars rejected, 80 UTF-8 chars allowed, 81 UTF-8 chars rejected
        local valid_utf8_label = string.rep("\208\144", 80) -- 80 Cyrillic 'А' (160 bytes)
        local too_long_utf8_label = string.rep("\208\144", 81)
        local utf8_menu = OverflowMenu.new()
        utf8_menu:add_group({
            label = valid_utf8_label,
            components = { MenuActionItem.new({ label = "OK", custom_id = "utf8_ok" }) },
        })
        assert.equals(valid_utf8_label, utf8_menu:to_component().groups[1].label)

        assert.has_error(function()
            OverflowMenu.new():add_group({
                label = "",
                components = { MenuActionItem.new({ label = "Empty", custom_id = "e1" }) },
            })
        end)
        assert.has_error(function()
            OverflowMenu.new():add_group({
                label = too_long_utf8_label,
                components = { MenuActionItem.new({ label = "Long", custom_id = "e2" }) },
            })
        end)

        -- > 8 groups rejected even when adding 9th group
        local nine_groups = {}
        for i = 1, 9 do
            nine_groups[i] = { components = { MenuActionItem.new({ label = "G" .. i, custom_id = "g" .. i }) } }
        end
        assert.has_error(function() OverflowMenu.new({ groups = nine_groups }) end)

        -- PartialEmoji:to_dict() and numeric custom_id
        local emoji_obj = PartialEmoji.new({ id = "998877", name = "star", animated = true })
        local num_item = MenuActionItem.new({
            label = "Star",
            custom_id = 42,
            emoji = emoji_obj,
        })
        local num_payload = num_item:to_component()
        assert.equals("42", num_payload.custom_id)
        assert.same({ id = "998877", name = "star", animated = true }, num_payload.emoji)

        -- End-to-end Bot:dispatch_interaction for component_type = 26
        local received_ctx = nil
        local bot = Bot.new()
        local action_item = MenuActionItem.new({
            label = "Run Action",
            custom_id = "overflow_action_26",
            callback = function(ctx)
                received_ctx = ctx
            end,
        })
        local view = View.new()
        view:add(OverflowMenu.new({
            groups = { { label = "Tools", components = { action_item } } },
        }))
        bot:component(view)

        local handled = bot:dispatch_interaction({
            id = "int_26",
            token = "tok_26",
            type = 3,
            data = {
                component_type = 26,
                custom_id = "overflow_action_26",
            },
        })
        assert.is_true(handled)
        assert.is_not_nil(received_ctx)
        assert.equals(26, received_ctx.component_type)
        assert.equals("overflow_action_26", received_ctx.custom_id)
    end)
end)
