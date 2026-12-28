-- spec/ui/thumbnail_spec.lua
-- Tests for the Thumbnail UI component (Components V2)

require("spec_helper")

local Thumbnail = require("./ui/thumbnail")

describe("Thumbnail", function()
    it("creates a thumbnail with a url", function()
        local thumbnail = Thumbnail.new({ url = "attachment://image.png" })
        assert.equals("attachment://image.png", thumbnail.url)
        assert.is_false(thumbnail.spoiler)
    end)

    it("requires a url", function()
        assert.has_error(function()
            Thumbnail.new({})
        end)
    end)

    it("rejects a description over 1024 characters", function()
        local long_description = string.rep("a", 1025)
        assert.has_error(function()
            Thumbnail.new({ url = "attachment://image.png", description = long_description })
        end)
    end)

    it("serializes to a type 11 component", function()
        local thumbnail = Thumbnail.new({
            url = "attachment://image.png",
            description = "An image",
            spoiler = true,
        })
        local component = thumbnail:to_component()

        assert.equals(11, component.type)
        assert.equals("attachment://image.png", component.media.url)
        assert.equals("An image", component.description)
        assert.is_true(component.spoiler)
    end)

    it("supports THUMBNAIL_SIZE values (0..4) and optional id", function()
        local enums = require("./core/enums")
        local sizes = {
            enums.THUMBNAIL_SIZE.LARGE_RESPONSIVE,
            enums.THUMBNAIL_SIZE.LARGE,
            enums.THUMBNAIL_SIZE.MEDIUM_RESPONSIVE,
            enums.THUMBNAIL_SIZE.MEDIUM,
            enums.THUMBNAIL_SIZE.SMALL,
        }
        for idx, size in ipairs(sizes) do
            local thumb = Thumbnail.new({
                url = "https://example.com/img.png",
                size = size,
                id = idx,
            })
            local payload = thumb:to_component()
            assert.equals(size, payload.size)
            assert.equals(idx, payload.id)
        end

        assert.has_error(function()
            Thumbnail.new({ url = "https://example.com/img.png", size = -1 })
        end)
        assert.has_error(function()
            Thumbnail.new({ url = "https://example.com/img.png", size = 5 })
        end)
        assert.has_error(function()
            Thumbnail.new({ url = "https://example.com/img.png", size = 1.5 })
        end)
        assert.has_error(function()
            Thumbnail.new({ url = "https://example.com/img.png", size = "small" })
        end)
    end)
end)
