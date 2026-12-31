-- spec/core/event_dispatch_spec.lua
-- Tests for the pooled coroutine event dispatcher.

require("spec_helper")

local event_dispatch = require("./core/event_dispatch")

describe("event_dispatch", function()
    it("reuses pooled worker coroutines for non-yielding callbacks", function()
        local seen = {}
        for _ = 1, 5 do
            event_dispatch.run0(function()
                seen[#seen + 1] = coroutine.running()
            end)
        end
        assert.equals(5, #seen)
        for i = 2, 5 do
            assert.equals(seen[1], seen[i])
        end
    end)

    it("supports 0, 1, 2, and N arguments and reports errors", function()
        local got = {}
        local errs = {}
        local function report(err) errs[#errs + 1] = tostring(err) end

        event_dispatch.run0(function() got.r0 = true end, report)
        event_dispatch.run1(function(a) got.r1 = a end, "one", report)
        event_dispatch.run2(function(a, b) got.r2 = { a, b } end, "a", "b", report)
        event_dispatch.run(function(a, b, c) got.rn = { a, b, c } end, { n = 3, 1, nil, 3 }, report)
        event_dispatch.run0(function() error("boom") end, report)

        assert.is_true(got.r0)
        assert.equals("one", got.r1)
        assert.same({ "a", "b" }, got.r2)
        assert.equals(1, got.rn[1])
        assert.is_nil(got.rn[2])
        assert.equals(3, got.rn[3])
        assert.equals(1, #errs)
        assert.is_truthy(errs[1]:find("boom", 1, true))
    end)

    it("keeps yielded coroutines isolated and reports late errors after resuming", function()
        local t1, t2
        local errs = {}
        local function report(err) errs[#errs + 1] = tostring(err) end

        event_dispatch.run1(function()
            t1 = coroutine.running()
            coroutine.yield()
            error("late1")
        end, "first", report)

        event_dispatch.run1(function()
            t2 = coroutine.running()
            coroutine.yield()
        end, "second", report)

        assert.is_not_nil(t1)
        assert.is_not_nil(t2)
        assert.not_equals(t1, t2)
        assert.is_true(coroutine.resume(t1))
        assert.is_true(coroutine.resume(t2))
        assert.equals(1, #errs)
        assert.is_truthy(errs[1]:find("late1", 1, true))
    end)

    it("removes matched Bot:wait_for listener without skipping subsequent listeners", function()
        local Bot = require("./commands/bot")
        local bot = Bot.new()
        local order = {}

        bot:wait_for("ping", {
            callback = function()
                order[#order + 1] = "wait_for"
            end,
        })
        bot:on("ping", function()
            order[#order + 1] = "after"
        end)

        bot:emit("ping")
        assert.same({ "wait_for", "after" }, order)

        order = {}
        bot:emit("ping")
        assert.same({ "after" }, order)
    end)

    it("runs Bot:dispatch_message(msg, true) inside a pooled coroutine that can yield", function()
        local Bot = require("./commands/bot")
        local bot = Bot.new({ prefix = "!", auto_sync_commands = false })
        local worker, resumed = nil, false

        bot:command("async_cmd", function()
            worker = coroutine.running()
            coroutine.yield()
            resumed = true
        end)

        local dispatched = bot:dispatch_message({
            content = "!async_cmd",
            author = { id = "1", bot = false },
        }, true)

        assert.is_true(dispatched)
        assert.is_not_nil(worker)
        assert.is_false(resumed)
        assert.is_true(coroutine.resume(worker))
        assert.is_true(resumed)
    end)
end)
