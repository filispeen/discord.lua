-- spec/http/ratelimiter_spec.lua
-- Tests for the HTTP rate limiter. Also guards against the module failing
-- to load at all: M.Bucket and M.Manager used to be referenced without
-- ever being initialized as tables, which crashed require() unconditionally.

require("spec_helper")

local ratelimiter = require("./http/ratelimiter")

describe("ratelimiter", function()
    it("loads without error and exports Bucket, Manager, DEFAULTS", function()
        assert.is_not_nil(ratelimiter.Bucket)
        assert.is_not_nil(ratelimiter.Manager)
        assert.is_not_nil(ratelimiter.DEFAULTS)
    end)

    describe("Bucket", function()
        it("creates a bucket with default limits", function()
            local bucket = ratelimiter.Bucket.new()
            assert.equals(ratelimiter.DEFAULTS.rate_limit, bucket.remaining)
        end)

        it("is available when remaining is above zero", function()
            local bucket = ratelimiter.Bucket.new()
            assert.is_true(bucket:isAvailable())
        end)

        it("consume decrements remaining and returns true", function()
            local bucket = ratelimiter.Bucket.new()
            local ok = bucket:consume()
            assert.is_true(ok)
            assert.equals(0, bucket.remaining)
        end)

        it("consume returns false once remaining is exhausted", function()
            local bucket = ratelimiter.Bucket.new()
            bucket:consume()
            local ok = bucket:consume()
            assert.is_false(ok)
        end)

        it("isRateLimited is true once remaining hits zero", function()
            local bucket = ratelimiter.Bucket.new()
            bucket:consume()
            assert.is_true(bucket:isRateLimited())
        end)

        it("updates remaining and limit from response headers", function()
            local bucket = ratelimiter.Bucket.new()
            bucket:update({
                ["X-RateLimit-Remaining"] = "5",
                ["X-RateLimit-Limit"] = "10",
                ["X-RateLimit-Reset-After"] = "2.5",
            })

            assert.equals(5, bucket.remaining)
            assert.equals(10, bucket.limit)
            assert.equals(2.5, bucket.reset_after)
        end)

        it("getRetryAfter returns 0 when not rate limited", function()
            local bucket = ratelimiter.Bucket.new()
            assert.equals(0, bucket:getRetryAfter())
        end)

        it("releases an exhausted bucket when its reset time passes", function()
            local bucket = ratelimiter.Bucket.new()
            bucket:update({ ["x-ratelimit-remaining"] = "0", ["x-ratelimit-reset-after"] = "0" })
            assert.is_true(bucket:isAvailable())
        end)
    end)

    describe("Manager", function()
        it("creates buckets on demand per path", function()
            local manager = ratelimiter.Manager.new()
            local bucket = manager:get_bucket("/channels/1/messages")

            assert.is_not_nil(bucket)
            assert.equals(bucket, manager:get_bucket("/channels/1/messages"))
        end)

        it("initializes global remaining time and updates from lowercase headers", function()
            local manager = ratelimiter.Manager.new()
            assert.equals(0, manager.global_time_remaining)
            local bucket = manager:get_bucket("GET:/channels/:major/messages")
            manager:update_bucket("GET:/channels/:major/messages", {
                ["x-ratelimit-remaining"] = "0",
                ["x-ratelimit-reset-after"] = "4",
            })
            assert.equals(0, bucket.remaining)
            assert.is_true(manager:is_rate_limited("GET:/channels/:major/messages"))
        end)

        it("is_rate_limited reflects the underlying bucket state", function()
            local manager = ratelimiter.Manager.new()
            local bucket = manager:get_bucket("/channels/1/messages")
            bucket:consume()

            assert.is_true(manager:is_rate_limited("/channels/1/messages"))
        end)

        it("consume_global decrements the global remaining count", function()
            local manager = ratelimiter.Manager.new()
            local ok = manager:consume_global()

            assert.is_true(ok)
            assert.equals(49, manager.global_remaining)
        end)

        it("refills the global bucket after its cooldown", function()
            local manager = ratelimiter.Manager.new()
            manager:set_global_remaining(0, 10, 1)
            manager.global_reset = os.time() - 1
            assert.is_false(manager:is_global_rate_limited())
            assert.equals(10, manager.global_remaining)
        end)

        it("update_global sets remaining, limit, and retry-after", function()
            local manager = ratelimiter.Manager.new()
            manager:update_global({
                ["X-RateLimit-Global-Remaining"] = "3",
                ["X-RateLimit-Global-Limit"] = "10",
                ["Retry-After"] = "1.2",
            })

            assert.equals(3, manager.global_remaining)
            assert.equals(10, manager.global_limit)
            assert.equals(1.2, manager.global_time_remaining)
        end)

        it("does not pause the global limiter on per-route Retry-After headers", function()
            local manager = ratelimiter.Manager.new()
            manager:update_global({
                ["x-ratelimit-scope"] = "user",
                ["retry-after"] = "5",
            })

            assert.equals(50, manager.global_remaining)
            assert.is_false(manager:is_global_rate_limited())
        end)

        it("pauses the global limiter when x-ratelimit-global is true", function()
            local manager = ratelimiter.Manager.new()
            manager:update_global({
                ["x-ratelimit-global"] = "true",
                ["retry-after"] = "2.5",
            })

            assert.equals(0, manager.global_remaining)
            assert.is_true(manager:is_global_rate_limited())
        end)

        it("scopes X-RateLimit-Bucket hashes per major parameter so channels do not collide", function()
            local manager = ratelimiter.Manager.new()
            manager:update_bucket("POST:/channels/111/messages", {
                ["x-ratelimit-bucket"] = "shared-route-hash",
                ["x-ratelimit-remaining"] = "0",
                ["x-ratelimit-limit"] = "5",
                ["x-ratelimit-reset-after"] = "10",
            })
            manager:update_bucket("POST:/channels/222/messages", {
                ["x-ratelimit-bucket"] = "shared-route-hash",
                ["x-ratelimit-remaining"] = "4",
                ["x-ratelimit-limit"] = "5",
                ["x-ratelimit-reset-after"] = "10",
            })

            assert.is_true(manager:is_rate_limited("POST:/channels/111/messages"))
            assert.is_false(manager:is_rate_limited("POST:/channels/222/messages"))
        end)

        it("falls back cleanly when X-RateLimit-Reset-After is absent", function()
            local bucket = ratelimiter.Bucket.new()
            bucket:update({
                ["x-ratelimit-remaining"] = "0",
                ["x-ratelimit-limit"] = "5",
            })

            assert.equals(5, bucket.reset_after)
            assert.is_true(bucket:isRateLimited())
        end)

        it("anchors the global 1s window at the first request instead of the last", function()
            local manager = ratelimiter.Manager.new({ global_limit = 2 })
            assert.is_true(manager:consume_global(100.0))
            assert.equals(100.0, manager.global_window_start)
            assert.is_true(manager:consume_global(100.6))
            assert.is_true(manager:is_global_rate_limited(100.6))
            assert.is_true(math.abs(manager:get_global_retry_after(100.6) - 0.4) < 0.001)
            assert.is_false(manager:is_global_rate_limited(101.0))
            assert.equals(2, manager.global_remaining)
        end)

        it("supports disabling preemptive global limit while honoring server 429s", function()
            local manager = ratelimiter.Manager.new({ global_limit = false })
            assert.equals(0, manager.global_limit)
            assert.is_true(manager:consume_global(100.0))
            assert.is_false(manager:is_global_rate_limited(100.0))

            manager:update_global({
                ["x-ratelimit-global"] = "true",
                ["retry-after"] = "1.5",
            })
            assert.is_true(manager:is_global_rate_limited())
        end)

        it("acquires a bucket and global token in one call and sweeps lazily", function()
            local manager = ratelimiter.Manager.new({ global_limit = 5 })
            local ok, wait = manager:acquire("POST:/channels/999/messages")
            assert.is_true(ok)
            assert.equals(0, wait)

            local ok2, wait2 = manager:acquire("POST:/channels/999/messages")
            assert.is_false(ok2)
            assert.is_true(wait2 > 0)

            local bucket = manager:get_bucket("POST:/channels/888/messages")
            bucket.expires_at = 1
            manager._next_sweep_at = 100
            manager:get_bucket("POST:/channels/777/messages", 50)
            assert.is_not_nil(manager.buckets["POST:/channels/888/messages"])
            manager:get_bucket("POST:/channels/777/messages", 101)
            assert.is_nil(manager.buckets["POST:/channels/888/messages"])
        end)

        it("does not leak bucket tokens when global consumption is blocked and normalizes negative global_limit", function()
            local neg = ratelimiter.Manager.new({ global_limit = -5 })
            assert.equals(0, neg.global_limit)

            local manager = ratelimiter.Manager.new({ global_limit = 5 })
            local bucket = manager:get_bucket("POST:/channels/555/messages")
            bucket.limit = 5
            bucket.remaining = 5
            manager.global_remaining = 0
            manager.global_time_remaining = 0
            manager.global_reset = os.time() + 10

            local ok, wait = manager:acquire("POST:/channels/555/messages")
            assert.is_false(ok)
            assert.is_true(wait > 0)
            assert.equals(5, bucket.remaining)
        end)
    end)
end)
