require("spec_helper")

local Guild = require("./models/guild")
local HttpClient = require("./http/client")

describe("Guild:search_messages", function()
    it("parses 200 OK search responses with nested messages, threads, and metadata", function()
        local calls = {}
        local http = {
            get = function(_self, endpoint)
                calls[#calls + 1] = endpoint
                return {
                    total_results = 2,
                    doing_deep_historical_index = true,
                    documents_indexed = 42,
                    messages = {
                        {
                            { id = "m1", channel_id = "c1", content = "first hit", author = { id = "u1", username = "a" } },
                        },
                        {
                            { id = "m2", channel_id = "c2", content = "second hit", author = { id = "u2", username = "b" } },
                        },
                    },
                    threads = {
                        { id = "t1", guild_id = "g1", name = "bug-report", type = 11 },
                    },
                    members = {
                        { id = "t1", user_id = "u1" },
                    },
                }
            end,
        }
        local guild = Guild.new({ id = "g1", name = "Test Guild" }, http)

        local result = guild:search_messages({
            content = "hit",
            channel_id = { "c1", "c2" },
            limit = 25,
        })

        assert.equals(1, #calls)
        assert.is_truthy(calls[1]:find("channel_id=c1&channel_id=c2", 1, true))
        assert.is_false(result.indexing)
        assert.equals(2, result.total_results)
        assert.is_true(result.doing_deep_historical_index)
        assert.equals(42, result.documents_indexed)
        assert.equals(2, #result.messages)
        assert.equals("m1", result.messages[1].id)
        assert.equals("m2", result.messages[2].id)
        assert.equals(2, #result.groups)
        assert.equals("m1", result.groups[1][1].id)
        assert.equals("m2", result.groups[2][1].id)
        assert.equals(1, #result.threads)
        assert.equals("t1", result.threads[1].id)
        assert.equals(guild, result.threads[1].guild)
        assert.equals(http, result.threads[1].http)
        assert.equals(1, #result.members)
        assert.equals("u1", result.members[1].user_id)
    end)

    it("retries on 202 indexing payload using http:sleep and returns 200 OK once ready", function()
        local sleeps = {}
        local attempt = 0
        local http = {
            sleep = function(_self, seconds)
                sleeps[#sleeps + 1] = seconds
            end,
            get = function()
                attempt = attempt + 1
                if attempt == 1 then
                    return {
                        message = "Index not yet available. Try again later",
                        code = 110000,
                        documents_indexed = 5,
                        retry_after = 2,
                    }
                end
                return {
                    total_results = 1,
                    doing_deep_historical_index = false,
                    messages = { { { id = "m10", channel_id = "c1", content = "ready" } } },
                }
            end,
        }
        local guild = Guild.new({ id = "g1", name = "Test Guild" }, http)

        local result = guild:search_messages({ content = "ready" })

        assert.equals(2, attempt)
        assert.same({ 2 }, sleeps)
        assert.is_false(result.indexing)
        assert.equals(1, #result.messages)
        assert.equals("m10", result.messages[1].id)
    end)

    it("uses fallback _sleep and enforces positive delay when retry_after is 0", function()
        local sleeps = {}
        local attempt = 0
        local http = {
            _sleep = function(seconds)
                sleeps[#sleeps + 1] = seconds
            end,
            get = function()
                attempt = attempt + 1
                if attempt == 1 then
                    return {
                        code = 110000,
                        documents_indexed = 0,
                        retry_after = 0,
                    }
                end
                return {
                    total_results = 0,
                    messages = {},
                }
            end,
        }
        local guild = Guild.new({ id = "g1", name = "Test Guild" }, http)
        local result = guild:search_messages({ content = "empty" })

        assert.equals(2, attempt)
        assert.equals(1, #sleeps)
        assert.is_true(sleeps[1] > 0)
        assert.is_false(result.indexing)
    end)

    it("returns indexing = true when wait_for_index is false or retries are exhausted", function()
        local calls = 0
        local sleeps = {}
        local http = {
            sleep = function(_self, seconds)
                sleeps[#sleeps + 1] = seconds
            end,
            get = function()
                calls = calls + 1
                return {
                    code = 110000,
                    documents_indexed = 12,
                    retry_after = 3,
                }
            end,
        }
        local guild = Guild.new({ id = "g1", name = "Test Guild" }, http)

        local no_wait = guild:search_messages({ content = "x", wait_for_index = false })
        assert.equals(1, calls)
        assert.equals(0, #sleeps)
        assert.is_true(no_wait.indexing)
        assert.equals(12, no_wait.documents_indexed)
        assert.equals(3, no_wait.retry_after)
        assert.equals(0, no_wait.total_results)
        assert.same({}, no_wait.messages)
        assert.same({}, no_wait.groups)
        assert.same({}, no_wait.threads)
        assert.same({}, no_wait.members)

        calls = 0
        sleeps = {}
        local exhausted = guild:search_messages({ content = "x", max_index_retries = 2 })
        assert.equals(3, calls)
        assert.same({ 3, 3 }, sleeps)
        assert.is_true(exhausted.indexing)
        assert.same({}, exhausted.messages)
    end)

    it("preserves repeated query parameter order in HttpClient encode_endpoint", function()
        local captured_url
        local original = package.loaded["coro-http"]
        package.loaded["coro-http"] = {
            request = function(_method, url)
                captured_url = url
                return { code = 200 }, '{"total_results":0,"messages":[]}'
            end,
        }

        local http = HttpClient.new("tok", {})
        http._sleep = function() end
        local guild = Guild.new({ id = "g1", name = "Guild" }, http)
        guild:search_messages({ channel_id = { "3", "1", "2" }, content = "a,b" })

        package.loaded["coro-http"] = original

        assert.is_truthy(captured_url:find("channel_id=3&channel_id=1&channel_id=2", 1, true))
        assert.is_truthy(captured_url:find("content=a%2Cb", 1, true))
    end)

    it("rejects invalid max_index_retries, non-table responses, and non-finite retry_after", function()
        local sleeps = {}
        local attempt = 0
        local http = {
            sleep = function(_self, seconds)
                sleeps[#sleeps + 1] = seconds
            end,
            get = function()
                attempt = attempt + 1
                if attempt == 1 then
                    return { code = 110000, retry_after = math.huge }
                end
                return { total_results = 0, messages = {} }
            end,
        }
        local guild = Guild.new({ id = "g1", name = "Guild" }, http)

        assert.has_error(function()
            guild:search_messages({ max_index_retries = "3" })
        end)
        assert.has_error(function()
            guild:search_messages({ max_index_retries = -1 })
        end)
        assert.has_error(function()
            guild:search_messages({ max_index_retries = math.huge })
        end)
        assert.has_error(function()
            guild:search_messages("bad")
        end)

        local res = guild:search_messages({ content = "hi" })
        assert.same({ 1 }, sleeps)
        assert.is_false(res.indexing)

        local json = require("./core/json_compat")
        local null_guild = Guild.new({ id = "g1", name = "Guild" }, {
            get = function()
                return { total_results = json.null, messages = json.null, threads = json.null, members = json.null }
            end,
        })
        local null_res = null_guild:search_messages({ content = "hi" })
        assert.equals(0, null_res.total_results)
        assert.same({}, null_res.messages)
        assert.same({}, null_res.members)

        local null_retry_guild = Guild.new({ id = "g1", name = "Guild" }, {
            get = function()
                return { retry_after = json.null, total_results = 0 }
            end,
        })
        local null_retry_res = null_retry_guild:search_messages({ content = "hi" })
        assert.is_false(null_retry_res.indexing)
        assert.equals(0, null_retry_res.total_results)

        local bad_guild = Guild.new({ id = "g1", name = "Guild" }, {
            get = function() return nil end,
        })
        assert.has_error(function()
            bad_guild:search_messages({ content = "hi" })
        end)
    end)
end)
