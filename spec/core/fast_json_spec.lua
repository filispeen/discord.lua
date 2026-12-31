-- spec/core/fast_json_spec.lua
-- Comprehensive tests for lib/core/fast_json.lua

require("spec_helper")

local fast_json = require("./core/fast_json")
local json_compat = require("./core/json_compat")

describe("fast_json", function()
    it("re-exports the exact null sentinel from the base json module", function()
        local ok, base = pcall(require, "json")
        if not ok then
            base = require("dkjson")
        end
        assert.equals(base.null, fast_json.null)
        assert.equals(base.null, json_compat.null)
    end)

    it("encodes and decodes primitives, escapes, and control characters", function()
        assert.equals("true", fast_json.encode(true))
        assert.equals("false", fast_json.encode(false))
        assert.equals("null", fast_json.encode(nil))
        assert.equals("null", fast_json.encode(fast_json.null))
        assert.equals('"hello"', fast_json.encode("hello"))
        assert.equals('"a\\"b\\\\c\\nd\\te\\rf\\b\\u0001"', fast_json.encode('a"b\\c\nd\te\rf\b\1'))

        local decoded, next_pos, err = fast_json.decode('"a\\"b\\\\c\\/d\\ne\\tf\\rg\\bh\\f\\u0001"')
        assert.is_nil(err)
        assert.equals('a"b\\c/d\ne\tf\rg\bh\f\1', decoded)
        assert.is_number(next_pos)
    end)

    it("decodes UTF-16 surrogate pairs and unicode escapes to UTF-8", function()
        local rocket, _, err = fast_json.decode('"\\uD83D\\uDE80"')
        assert.is_nil(err)
        assert.equals("🚀", rocket)

        local accented, _, err2 = fast_json.decode('"caf\\u00e9"')
        assert.is_nil(err2)
        assert.equals("café", accented)

        local lone, _, err3 = fast_json.decode('"\\uD800"')
        assert.is_nil(err3)
        assert.equals("\239\191\189", lone)
    end)

    it("handles numbers including 0, -0, large ints, floats, scientific notation, and NaN/Inf", function()
        assert.equals("0", fast_json.encode(0))
        assert.equals("0", fast_json.encode(-0.0))
        assert.equals("42", fast_json.encode(42))
        assert.equals("-123456", fast_json.encode(-123456))
        assert.equals("9007199254740991", fast_json.encode(9007199254740991))
        assert.equals("null", fast_json.encode(0 / 0))
        assert.equals("null", fast_json.encode(math.huge))
        assert.equals("null", fast_json.encode(-math.huge))

        assert.equals(0, (fast_json.decode("0")))
        assert.equals(-0.0, (fast_json.decode("-0")))
        assert.equals(12345, (fast_json.decode("12345")))
        assert.equals(-987654321012345, (fast_json.decode("-987654321012345")))
        assert.equals(3.14, (fast_json.decode("3.14")))
        assert.equals(1.5e10, (fast_json.decode("1.5e10")))
        assert.equals(2e-3, (fast_json.decode("2E-3")))
    end)

    it("handles empty tables, __jsontype=object, __tojson, non-table __metatable, and reentrancy", function()
        assert.equals("[]", fast_json.encode({}))
        local empty_obj = setmetatable({}, { __jsontype = "object" })
        assert.equals("{}", fast_json.encode(empty_obj))

        local locked = setmetatable({ ok = true }, { __metatable = true })
        assert.equals('{"ok":true}', fast_json.encode(locked))

        local custom_str = setmetatable({}, {
            __tojson = function() return '{"custom":1}' end,
        })
        assert.equals('{"custom":1}', fast_json.encode(custom_str))

        local custom_buf = setmetatable({}, {
            __tojson = function(_, state)
                state.bufferlen = state.bufferlen + 1
                state.buffer[state.bufferlen] = '"from_buf"'
                return true
            end,
        })
        assert.equals('"from_buf"', fast_json.encode(custom_buf))

        local custom_reentrant = setmetatable({}, {
            __tojson = function()
                return fast_json.encode({ nested = true })
            end,
        })
        assert.equals('[1,{"nested":true},3]', fast_json.encode({ 1, custom_reentrant, 3 }))

        local custom_err = setmetatable({}, {
            __tojson = function() return nil, "boom" end,
        })
        assert.has_error(function() fast_json.encode(custom_err) end)

        assert.has_error(function() fast_json.encode({ [true] = 1 }) end)

        local v1 = fast_json.decode('{"a":null,"b":1}')
        assert.is_nil(v1.a)
        assert.equals(1, v1.b)

        local v2 = fast_json.decode('{"a":null,"b":1}', 1, fast_json.null)
        assert.equals(fast_json.null, v2.a)
        assert.equals(1, v2.b)

        local v3, next_pos = fast_json.decode("123abc")
        assert.equals(123, v3)
        assert.equals(4, next_pos)

        assert.equals("[1,null,3]", fast_json.encode({ 1, fast_json.null, 3 }))
        assert.is_string(fast_json.encode({ a = 1 }, { indent = true }))
    end)

    it("is safe across coroutine yields inside __tojson", function()
        local y = setmetatable({}, {
            __tojson = function()
                local v = coroutine.yield()
                return fast_json.encode({ yielded = v })
            end,
        })
        local out
        local co = coroutine.create(function()
            out = fast_json.encode({ 1, y, 3 })
        end)
        assert(coroutine.resume(co))
        assert.equals('{"other":2}', fast_json.encode({ other = 2 }))
        assert(coroutine.resume(co, 42))
        assert.equals('[1,{"yielded":42},3]', out)
    end)

    it("round-trips nested Discord message/embed/component payloads", function()
        local payload = {
            id = "600000000000000001",
            content = "Hello benchmark world! Привіт 🌍",
            tts = false,
            pinned = true,
            flags = 0,
            embeds = {
                {
                    title = "Embed",
                    color = 0x5865F2,
                    fields = {
                        { name = "F1", value = "V1", inline = true },
                        { name = "F2", value = "V2", inline = false },
                    },
                },
            },
            components = {
                {
                    type = 1,
                    components = {
                        { type = 2, style = 1, label = "Click", custom_id = "btn_1" },
                    },
                },
            },
        }
        local encoded = fast_json.encode(payload)
        local decoded, _, err = fast_json.decode(encoded)
        assert.is_nil(err)
        assert.same(payload, decoded)
    end)

    it("rejects malformed JSON, enforces nesting depth, and detects cycles", function()
        local malformed = {
            "",
            "   ",
            "01",
            "+1",
            "1.",
            "1e",
            '{"a":1,}',
            "[1,2,]",
            '{"a" 1}',
            '"unterminated',
            '"bad\ncontrol"',
            '"\\x"',
            '"\\u123g"',
            "tru",
            "fals",
            "nul",
        }
        for _, bad in ipairs(malformed) do
            local val, _, err = fast_json.decode(bad)
            assert.is_nil(val)
            assert.is_string(err)
        end

        local deep_ok = string.rep("[", 512) .. "1" .. string.rep("]", 512)
        local _, _, err_ok = fast_json.decode(deep_ok)
        assert.is_nil(err_ok)

        local deep_bad = string.rep("[", 513) .. "1" .. string.rep("]", 513)
        local val_bad, _, err_bad = fast_json.decode(deep_bad)
        assert.is_nil(val_bad)
        assert.is_string(err_bad)

        local cyclic = {}
        cyclic.self = cyclic
        assert.has_error(function()
            fast_json.encode(cyclic)
        end)
    end)
end)
