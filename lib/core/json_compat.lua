-- lib/core/json_compat.lua
-- Resolves a JSON encode/decode module across different environments.
--
-- Public Contract:
--   require("./json_compat") -> table with .encode(value, state?), .decode(str, pos?, nullval?), .null
--
-- Delegates to ./fast_json, which uses a LuaJIT-friendly byte-indexed
-- encoder/decoder while re-exporting the exact null sentinel from luvit's
-- bundled "json" (or "dkjson" fallback) and delegating encode(..., state)
-- calls to preserve full dkjson option compatibility.
-- Avoid tail-calling require() so spec_helper's caller-frame relative path
-- resolver sees lib/core/json_compat.lua rather than its caller.
local fast_json = require("./fast_json")
return fast_json
