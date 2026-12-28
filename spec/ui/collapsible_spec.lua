require("spec_helper")

local discord = require("init")
local Collapsible = require("./ui/collapsible")
local Container = require("./ui/container")
local ActionRow = require("./ui/action_row")
local Button = require("./ui/button")
local Section = require("./ui/section")
local TextDisplay = require("./ui/text_display")
local Thumbnail = require("./ui/thumbnail")
local MediaGallery = require("./ui/media_gallery")
local File = require("./ui/file")
local Separator = require("./ui/separator")

describe("Collapsible", function()
    it("is exported on discord.ui and serializes valid child component types", function()
        assert.equals(Collapsible, discord.ui.Collapsible)

        local collapsible = Collapsible.new({ id = 99 })
        collapsible:add_item({
            label = "Details",
            description = "More info",
            expanded = true,
            components = {
                TextDisplay.new({ content = "Hello" }),
                Separator.new(),
                ActionRow.new({ items = { Button.new({ label = "Click", custom_id = "btn_c" }) } }),
                Section.new({
                    components = { TextDisplay.new({ content = "Sec" }) },
                    accessory = Thumbnail.new({ url = "https://example.com/a.png" }),
                }),
                MediaGallery.new({ items = { { url = "https://example.com/b.png" } } }),
                File.new({ url = "attachment://doc.txt" }),
            },
        })

        local payload = collapsible:to_component()
        assert.equals(24, payload.type)
        assert.equals(99, payload.id)
        assert.equals(1, #payload.items)
        assert.equals("Details", payload.items[1].label)
        assert.equals("More info", payload.items[1].description)
        assert.is_true(payload.items[1].expanded)
        assert.equals(6, #payload.items[1].components)
        assert.equals(10, payload.items[1].components[1].type)
        assert.equals(14, payload.items[1].components[2].type)
        assert.equals(1, payload.items[1].components[3].type)
        assert.equals(9, payload.items[1].components[4].type)
        assert.equals(12, payload.items[1].components[5].type)
        assert.equals(13, payload.items[1].components[6].type)
    end)

    it("enforces 1-10 items, label/description limits, and non-empty components", function()
        assert.has_error(function()
            Collapsible.new({ items = {} })
        end)
        assert.has_error(function()
            Collapsible.new():to_component()
        end)
        assert.has_error(function()
            Collapsible.new({ items = { { label = "", components = { TextDisplay.new({ content = "a" }) } } } })
        end)
        assert.has_error(function()
            Collapsible.new({
                items = { { label = string.rep("x", 101), components = { TextDisplay.new({ content = "a" }) } } },
            })
        end)
        assert.has_error(function()
            Collapsible.new({
                items = {
                    {
                        label = "Valid",
                        description = string.rep("d", 101),
                        components = { TextDisplay.new({ content = "a" }) },
                    },
                },
            })
        end)
        assert.has_error(function()
            Collapsible.new({ items = { { label = "Empty", components = {} } } })
        end)

        local c = Collapsible.new()
        for i = 1, 10 do
            c:add_item({ label = "Item " .. i, components = { TextDisplay.new({ content = "Body " .. i }) } })
        end
        assert.equals(10, #c:to_component().items)
        assert.has_error(function()
            c:add_item({ label = "Item 11", components = { TextDisplay.new({ content = "Overflow" }) } })
        end)
    end)

    it("rejects nested Collapsible and Container inside Collapsible, but allows Collapsible inside Container", function()
        local inner_collapsible = Collapsible.new({
            items = { { label = "Inner", components = { TextDisplay.new({ content = "x" }) } } },
        })
        local inner_container = Container.new({
            components = { TextDisplay.new({ content = "y" }) },
        })

        assert.has_error(function()
            Collapsible.new({ items = { { label = "Bad1", components = { inner_collapsible } } } })
        end)
        assert.has_error(function()
            Collapsible.new({ items = { { label = "Bad2", components = { inner_container } } } })
        end)

        local outer = Container.new({ components = { inner_collapsible } })
        local payload = outer:to_component()
        assert.equals(17, payload.type)
        assert.equals(24, payload.components[1].type)
    end)
end)
