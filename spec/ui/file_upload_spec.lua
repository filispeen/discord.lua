require("spec_helper")

local FileUpload = require("./ui/file_upload")

describe("FileUpload", function()
    it("creates a modal file upload component with defaults", function()
        local upload = FileUpload.new({ custom_id = "attachments" })
        assert.equals("attachments", upload.custom_id)
        assert.is_true(upload.v2)
    end)

    it("validates min_values and max_values bounds", function()
        assert.has_error(function()
            FileUpload.new({ min_values = -1 })
        end)
        assert.has_error(function()
            FileUpload.new({ max_values = 11 })
        end)
        assert.has_error(function()
            FileUpload.new({ min_values = 5, max_values = 2 })
        end)
    end)

    it("serializes to a type 19 modal file upload component", function()
        local upload = FileUpload.new({
            custom_id = "report_files",
            min_values = 1,
            max_values = 3,
            required = true,
            id = 42,
        })
        local component = upload:to_component()

        assert.equals(19, component.type)
        assert.equals("report_files", component.custom_id)
        assert.equals(1, component.min_values)
        assert.equals(3, component.max_values)
        assert.is_true(component.required)
        assert.equals(42, component.id)
    end)

    it("supports, validates, and serializes file_types", function()
        local upload = FileUpload.new({
            custom_id = "proof",
            file_types = { "image", "video", "audio", ".pdf", ".png" },
        })
        local component = upload:to_component()
        assert.same({ "image", "video", "audio", ".pdf", ".png" }, component.file_types)

        local too_many = {}
        for i = 1, 11 do
            too_many[i] = ".e" .. tostring(i)
        end
        assert.has_error(function()
            FileUpload.new({ file_types = too_many })
        end)
        assert.has_error(function()
            FileUpload.new({ file_types = { "pdf" } })
        end)
        assert.has_error(function()
            FileUpload.new({ file_types = { "." } })
        end)
        assert.has_error(function()
            FileUpload.new({ file_types = "image" })
        end)
    end)
end)
