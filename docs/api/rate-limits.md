# Rate limits and HTTP transport

`Client:_create_http()` (`lib/models/client.lua`) automatically creates a `ratelimiter.Manager.new()` and attaches it to `HttpClient` (`lib/http/client.lua`). Note that any custom `ratelimiter` passed to `Bot.new` or `Client.new` is currently overwritten during `Client:_create_http()`.

`lib/http/ratelimiter.lua` exports `Bucket`, `Manager`, and `DEFAULTS`.

## `Bucket`

### `Bucket.new()`

Creates a bucket initialized from `DEFAULTS` (`rate_limit = 1`, `time_remaining = 1`, `reset_after = 1`, `remaining = 1`, `limit = 1`), with `reset_at = 0` and an expiry timestamp at least `300` seconds out.

### `bucket:isAvailable([now])` / `bucket:consume([now])`

Check availability or consume one remaining request. `consume` returns `true` when it decremented `remaining`, otherwise `false`.

### `bucket:update(headers)`

Reads `x-ratelimit-remaining`/`X-RateLimit-Remaining`, `x-ratelimit-limit`/`X-RateLimit-Limit`, and `x-ratelimit-reset-after`/`X-RateLimit-Reset-After` from a headers table and resets the bucket expiry (`HttpClient` lowercases response headers before calling this; direct callers passing other casings are ignored). It does not read `Retry-After`; per-route `429` backoff is applied separately via `set_backoff`.

### `bucket:set_backoff(retry_after)`

Marks the bucket exhausted (`remaining = 0`) for `retry_after` seconds. `HttpClient` calls this through `Manager:set_bucket_backoff` on non-global, non-shared `429` responses.

### `bucket:isRateLimited([now])` / `bucket:getRetryAfter([now])`

Return the local rate-limited state or remaining retry seconds (`0` when available).

## `Manager`

### `Manager.new([opts])`

Creates a manager holding route-keyed buckets, `route_buckets` hash mappings, and global counters. `opts.global_limit` defaults to `50` requests per 1-second window; passing `false` or a number `<= 0` disables the preemptive global cap (reactive global `429` backoff still applies).

### `manager:get_bucket(path[, now])` / `manager:update_bucket(path, headers)` / `manager:set_bucket_backoff(path, retry_after)` / `manager:consume(path)` / `manager:is_rate_limited(path)` / `manager:get_retry_after(path)`

Manage per-route buckets. When a response includes `X-RateLimit-Bucket`, `update_bucket` maps `path` to that hash combined with the route's major parameters (`webhooks`, `channels`, `guilds`, `interactions`) so a limit on one resource does not block unrelated ones. `get_bucket` sweeps expired buckets every `60` seconds.

### `manager:acquire(path)`

Performs a single-lookup proactive check and consumes both a per-route and a global token if available. Returns `(true, 0)` on success, or `(false, wait_seconds)` when blocked.

### Global methods

`is_global_rate_limited([now])`, `get_global_retry_after([now])`, `consume_global([now])`, `update_global(headers)`, `get_all_buckets()`, and `set_global_remaining(remaining, limit, reset)` manage the separate global state. `update_global` applies `Retry-After` globally only when `X-RateLimit-Global: true`, `X-RateLimit-Scope: global`, or explicit `X-RateLimit-Global-Remaining` / `X-RateLimit-Global-Limit` headers are present, so per-route and shared `429` responses do not pause unrelated routes.

## `HttpClient` behavior

`HttpClient:request` (`lib/http/client.lua`) enforces proactive limiting and automatic retries:

- **Route bucketing**: `bucket_key(method, endpoint)` normalizes numeric IDs to `:id` while keeping major parameters (`channels`, `guilds`, `webhooks`), with fast paths for `/channels/{id}/messages` and `/channels/{id}/messages/{id}`.
- **Proactive waiting**: calls `rl:acquire(rate_key)` (or falls back to `is_rate_limited`/`consume`/`consume_global` for custom limiters) before sending each request. Waits yield on the active coroutine timer, so rate-limited calls must run inside a coroutine.
- **`429` recovery**: retries up to `3` times (`MAX_RETRIES = 3`). Global `429`s call `set_global_remaining(0, nil, retry_after)`; non-global, non-shared `429`s call `set_bucket_backoff(rate_key, retry_after)`; `shared`-scope `429`s (or limiters without backoff hooks) sleep `retry_after` directly. Raises `RateLimited` after exhausting retries.
- **Transient retries**: retries transport errors and `5xx` responses up to `3` times with exponential backoff (`1s`, `2s`, `4s`).
- **Error mapping**: maps `401` to `HTTPException`, `403` to `Forbidden`, `404` to `NotFound`, `429` (after retries) to `RateLimited`, and other `4xx`/`5xx` statuses to `HTTPException`.

## HTTP transport

`lib/http/transport.lua` handles Discord REST calls unless a mock `coro-http` table is injected in `package.loaded["coro-http"]`:

- Pools HTTP/1.1 keep-alive connections and sets `TCP_NODELAY` on connect.
- Combines headers and body into a single write for bodies up to `65536` bytes (`MAX_SINGLE_WRITE_BODY`) to avoid Nagle/Delayed-ACK stalls.
- Caches DNS lookups for `300` seconds (`DNS_TTL_SECONDS`) and retries once with a fresh lookup if connecting to a cached address fails.
- Follows `302`/`307` redirects on `GET` up to `5` hops (`MAX_REDIRECTS`) and retries reused keep-alive sockets once on write failure (or EOF on `GET`/`HEAD`/`OPTIONS`).
