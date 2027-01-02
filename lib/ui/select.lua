-- lib/ui/select.lua
-- SelectMenu component for discord.lua UI, contract mirrors pycord discord.ui.Select
--
-- Public Contract:
--   Select.new(opts) -> select
--     opts.select_type: string - one of "string", "user", "role", "channel", "mentionable". Defaults to "string".
--     opts.custom_id: string or nil - up to 100 characters, auto generated if omitted
--     opts.placeholder: string or nil
--     opts.min_values: number - defaults to 1, 0..25
--     opts.max_values: number - defaults to 1, 1..25
--     opts.options: table or nil - list of {label, value, description, emoji, default} for "string" selects
--     opts.disabled: boolean - defaults to false
--     opts.row: number or nil - 0..4
--
--   select:add_option(option) -> self
--     Appends an option table for "string" selects. Errors if more than 25 options.
--
--   select:to_component() -> table
--     Serializes to the Discord select component payload.

local class = require("../core/class")
local Item = require("./item")

local TYPE_NUMBERS = {
    string = 3,
    user = 5,
    role = 6,
    mentionable = 7,
    channel = 8,
}

local EMPTY_OPTS = {}

local Select = class("Select", Item)

function Select.new(opts)
    opts = opts or EMPTY_OPTS

    local select_type = opts.select_type or "string"
    if not TYPE_NUMBERS[select_type] then
        error("invalid select type: " .. tostring(select_type))
    end

    local custom_id = opts.custom_id
    if custom_id ~= nil and (type(custom_id) == "string" and #custom_id or #tostring(custom_id)) > 100 then
        error("custom_id must be 100 characters or fewer")
    end

    local min_values = opts.min_values or 1
    local max_values = opts.max_values or 1

    if min_values < 0 or min_values > 25 then
        error("min_values must be between 0 and 25")
    end

    if max_values < 1 or max_values > 25 then
        error("max_values must be between 1 and 25")
    end

    local row = opts.row
    if row ~= nil and (type(row) ~= "number" or row ~= row or row % 1 ~= 0 or row < 0 or row > 4) then
        error("row must be between 0 and 4")
    end

    return setmetatable({
        type = "select",
        row = row,
        view = nil,
        select_type = select_type,
        custom_id = custom_id or ("select_" .. tostring(math.random(1, 1e9))),
        placeholder = opts.placeholder,
        min_values = min_values,
        max_values = max_values,
        options = opts.options or {},
        channel_types = opts.channel_types,
        default_values = opts.default_values,
        required = opts.required,
        id = opts.id,
        disabled = opts.disabled or false,
        callback = opts.callback,
        width = 5,
    }, Select)
end

function Select:add_option(option)
    if self.select_type ~= "string" then
        error("add_option is only valid for string selects")
    end

    local options = self.options
    local n = #options
    if n >= 25 then
        error("select menus can only hold 25 options")
    end

    options[n + 1] = option
    return self
end

function Select:to_component()
    local select_type = self.select_type
    return {
        type = TYPE_NUMBERS[select_type],
        custom_id = self.custom_id,
        min_values = self.min_values,
        max_values = self.max_values,
        disabled = self.disabled,
        placeholder = self.placeholder,
        options = select_type == "string" and self.options or nil,
        channel_types = select_type == "channel" and self.channel_types or nil,
        default_values = self.default_values,
        required = self.required,
        id = self.id,
    }
end

return Select
