-- lib/core/fast_json.lua
-- LuaJIT-friendly pure-Lua JSON encoder and decoder (zero Lua pattern matching
-- on hot paths, single-slice fast path for unescaped strings, optional
-- string.buffer acceleration with reentrancy/coroutine-safe buffer checkout).
-- Re-exports the exact null sentinel from luvit's json (or dkjson) so
-- equality checks against require("json").null stay intact.
-- Note: decode() returns plain Lua tables without attaching __jsontype
-- metatables, so decode("{}") round-trips through encode() as "[]".

local ok_base, base_json = pcall(require, "json")
if not ok_base then
    base_json = require("dkjson")
end

local ok_buf, string_buffer = pcall(require, "string.buffer")

local NULL = base_json.null
local byte = string.byte
local char = string.char
local sub = string.sub
local gsub = string.gsub
local concat = table.concat
local format = string.format
local floor = math.floor
local huge = math.huge
local pairs = pairs
local type = type
local tostring = tostring
local tonumber = tonumber
local getmetatable = getmetatable
local rawequal = rawequal
local pcall = pcall
local error = error

local MAX_DEPTH = 512
local DECPOINT = tostring(0.5):match("[^0-9]") or "."
local NEED_DECPOINT_FIX = DECPOINT ~= "."

-- Escape lookup table for bytes 0..31, quote (34), and backslash (92).
local ESCAPE_CHAR = {
    [8] = "\\b",
    [9] = "\\t",
    [10] = "\\n",
    [12] = "\\f",
    [13] = "\\r",
    [34] = '\\"',
    [92] = "\\\\",
}
for b = 0, 31 do
    if not ESCAPE_CHAR[b] then
        ESCAPE_CHAR[b] = format("\\u%04x", b)
    end
end

local function find_escape(s, len)
    for i = 1, len do
        local b = byte(s, i)
        if b < 32 or b == 34 or b == 92 then
            return i
        end
    end
    return nil
end

local function encode_number(v)
    if v ~= v or v == huge or v == -huge then
        return "null"
    end
    if v == 0 then
        return "0"
    end
    if v % 1 == 0 and v >= -9007199254740992 and v <= 9007199254740992 then
        return format("%.0f", v)
    end
    local s = tostring(v)
    if NEED_DECPOINT_FIX then
        s = gsub(s, DECPOINT, ".", 1)
    end
    return s
end

local function table_meta(v)
    local mt = getmetatable(v)
    if type(mt) == "table" then
        return mt
    end
    return nil
end

local function call_custom_tojson(v, mt, seen, depth)
    if seen[v] then
        error("reference cycle", 0)
    end
    seen[v] = true
    local tmp_buf = {}
    local state = {
        buffer = tmp_buf,
        bufferlen = 0,
        tables = seen,
        level = depth,
    }
    local ok, ret, err = pcall(mt.__tojson, v, state)
    seen[v] = nil
    if not ok then
        error(ret, 0)
    end
    if not ret then
        error(err or "custom encoder failed", 0)
    end
    if type(ret) == "string" then
        return ret
    end
    local blen = state.bufferlen or #tmp_buf
    if blen > 0 then
        return concat(tmp_buf, "", 1, blen)
    end
    return ""
end

local function encode_key(k)
    local tk = type(k)
    if tk == "string" then
        return k
    elseif tk == "number" then
        return encode_number(k)
    end
    error("invalid table key type '" .. tk .. "' for JSON", 0)
end

local function inspect_table(t, mt)
    local max_idx = 0
    local count = 0
    local all_int = true
    for k in pairs(t) do
        count = count + 1
        if all_int then
            if type(k) == "number" and k > 0 and k % 1 == 0 and k <= 2147483647 then
                if k > max_idx then
                    max_idx = k
                end
            else
                all_int = false
            end
        end
    end
    if count == 0 then
        if mt and mt.__jsontype == "object" then
            return false, 0
        end
        return true, 0
    end
    if all_int and (max_idx <= count * 2 or max_idx <= 10) then
        return true, max_idx
    end
    return false, count
end

-- Encoder implementation using string.buffer when available.
-- Uses checkout/checkin so reentrant calls (via __tojson) and concurrent
-- coroutines never clobber an in-flight buffer.
local encode_fast_buf
if ok_buf and string_buffer and string_buffer.new then
    local shared_buf = string_buffer.new()

    local function put_string(buf, s)
        local len = #s
        local first = find_escape(s, len)
        if not first then
            buf:put('"', s, '"')
            return
        end
        buf:put('"')
        local start = 1
        local i = first
        while i <= len do
            local b = byte(s, i)
            if b < 32 or b == 34 or b == 92 then
                if i > start then
                    buf:put(sub(s, start, i - 1))
                end
                buf:put(ESCAPE_CHAR[b])
                start = i + 1
            end
            i = i + 1
        end
        if start <= len then
            buf:put(sub(s, start, len))
        end
        buf:put('"')
    end

    local function put_value(buf, v, seen, depth)
        local tv = type(v)
        if tv == "string" then
            put_string(buf, v)
        elseif tv == "number" then
            buf:put(encode_number(v))
        elseif tv == "boolean" then
            buf:put(v and "true" or "false")
        elseif tv == "nil" then
            buf:put("null")
        elseif tv == "table" then
            if rawequal(v, NULL) then
                buf:put("null")
                return
            end
            local mt = table_meta(v)
            if mt and mt.__tojson then
                buf:put(call_custom_tojson(v, mt, seen, depth))
                return
            end
            if depth >= MAX_DEPTH then
                error("JSON nesting depth exceeded", 0)
            end
            if seen[v] then
                error("reference cycle", 0)
            end
            seen[v] = true
            local is_arr, count = inspect_table(v, mt)
            if is_arr then
                if count == 0 then
                    buf:put("[]")
                else
                    buf:put("[")
                    for i = 1, count do
                        if i > 1 then buf:put(",") end
                        put_value(buf, v[i], seen, depth + 1)
                    end
                    buf:put("]")
                end
            else
                buf:put("{")
                local first = true
                for k, val in pairs(v) do
                    if not first then
                        buf:put(",")
                    else
                        first = false
                    end
                    put_string(buf, encode_key(k))
                    buf:put(":")
                    put_value(buf, val, seen, depth + 1)
                end
                buf:put("}")
            end
            seen[v] = nil
        else
            local mt = table_meta(v)
            if mt and mt.__tojson then
                buf:put(call_custom_tojson(v, mt, seen, depth))
                return
            end
            error("type '" .. tv .. "' is not supported by JSON", 0)
        end
    end

    encode_fast_buf = function(value)
        local buf = shared_buf
        local borrowed = buf ~= nil
        if borrowed then
            shared_buf = nil
            buf:reset()
        else
            buf = string_buffer.new()
        end
        local seen = {}
        local ok, err = pcall(put_value, buf, value, seen, 0)
        if not ok then
            buf:reset()
            if borrowed then
                shared_buf = buf
            end
            error(err, 0)
        end
        local result = buf:get()
        if borrowed then
            shared_buf = buf
        end
        return result
    end
end

-- Fallback encoder using a flat array and table.concat.
local function write_string(out, n, s)
    local len = #s
    local first = find_escape(s, len)
    if not first then
        out[n + 1] = '"'
        out[n + 2] = s
        out[n + 3] = '"'
        return n + 3
    end
    n = n + 1
    out[n] = '"'
    local start = 1
    local i = first
    while i <= len do
        local b = byte(s, i)
        if b < 32 or b == 34 or b == 92 then
            if i > start then
                n = n + 1
                out[n] = sub(s, start, i - 1)
            end
            n = n + 1
            out[n] = ESCAPE_CHAR[b]
            start = i + 1
        end
        i = i + 1
    end
    if start <= len then
        n = n + 1
        out[n] = sub(s, start, len)
    end
    n = n + 1
    out[n] = '"'
    return n
end

local function write_value(out, n, v, seen, depth)
    local tv = type(v)
    if tv == "string" then
        return write_string(out, n, v)
    elseif tv == "number" then
        n = n + 1
        out[n] = encode_number(v)
        return n
    elseif tv == "boolean" then
        n = n + 1
        out[n] = v and "true" or "false"
        return n
    elseif tv == "nil" then
        n = n + 1
        out[n] = "null"
        return n
    elseif tv == "table" then
        if rawequal(v, NULL) then
            n = n + 1
            out[n] = "null"
            return n
        end
        local mt = table_meta(v)
        if mt and mt.__tojson then
            n = n + 1
            out[n] = call_custom_tojson(v, mt, seen, depth)
            return n
        end
        if depth >= MAX_DEPTH then
            error("JSON nesting depth exceeded", 0)
        end
        if seen[v] then
            error("reference cycle", 0)
        end
        seen[v] = true
        local is_arr, count = inspect_table(v, mt)
        if is_arr then
            if count == 0 then
                n = n + 1
                out[n] = "[]"
            else
                n = n + 1
                out[n] = "["
                for i = 1, count do
                    if i > 1 then
                        n = n + 1
                        out[n] = ","
                    end
                    n = write_value(out, n, v[i], seen, depth + 1)
                end
                n = n + 1
                out[n] = "]"
            end
        else
            n = n + 1
            out[n] = "{"
            local first = true
            for k, val in pairs(v) do
                if not first then
                    n = n + 1
                    out[n] = ","
                else
                    first = false
                end
                n = write_string(out, n, encode_key(k))
                n = n + 1
                out[n] = ":"
                n = write_value(out, n, val, seen, depth + 1)
            end
            n = n + 1
            out[n] = "}"
        end
        seen[v] = nil
        return n
    else
        local mt = table_meta(v)
        if mt and mt.__tojson then
            n = n + 1
            out[n] = call_custom_tojson(v, mt, seen, depth)
            return n
        end
        error("type '" .. tv .. "' is not supported by JSON", 0)
    end
end

local function encode_fast_arr(value)
    local out = {}
    local n = write_value(out, 0, value, {}, 0)
    return concat(out, "", 1, n)
end

local encode_fast = encode_fast_buf or encode_fast_arr

local function encode(value, state)
    if state ~= nil then
        return base_json.encode(value, state)
    end
    return encode_fast(value)
end

-- Decoder helpers
local function codepoint_to_utf8(cp)
    if cp <= 0x7F then
        return char(cp)
    elseif cp <= 0x7FF then
        return char(0xC0 + floor(cp / 64), 0x80 + (cp % 64))
    elseif cp <= 0xFFFF then
        return char(
            0xE0 + floor(cp / 4096),
            0x80 + (floor(cp / 64) % 64),
            0x80 + (cp % 64)
        )
    else
        return char(
            0xF0 + floor(cp / 262144),
            0x80 + (floor(cp / 4096) % 64),
            0x80 + (floor(cp / 64) % 64),
            0x80 + (cp % 64)
        )
    end
end

local function parse_hex4(str, pos)
    local val = 0
    for i = 0, 3 do
        local b = byte(str, pos + i)
        if not b then return nil end
        local d
        if b >= 48 and b <= 57 then
            d = b - 48
        elseif b >= 65 and b <= 70 then
            d = b - 55
        elseif b >= 97 and b <= 102 then
            d = b - 87
        else
            return nil
        end
        val = val * 16 + d
    end
    return val
end

local ESCAPE_DECODE = {
    [34] = '"',
    [47] = "/",
    [92] = "\\",
    [98] = "\b",
    [102] = "\f",
    [110] = "\n",
    [114] = "\r",
    [116] = "\t",
}

local function skip_ws(str, pos, len)
    while pos <= len do
        local b = byte(str, pos)
        if b ~= 32 and b ~= 9 and b ~= 10 and b ~= 13 then
            break
        end
        pos = pos + 1
    end
    return pos
end

local function decode_error(pos, msg)
    error({ pos = pos, msg = msg }, 0)
end

local function decode_string(str, pos, len)
    local start = pos + 1
    local i = start
    -- Fast path: scan until quote, backslash, or unescaped control byte.
    while i <= len do
        local b = byte(str, i)
        if b == 34 then
            return sub(str, start, i - 1), i + 1
        elseif b == 92 then
            break
        elseif b < 32 then
            decode_error(i, "unescaped control character in string")
        end
        i = i + 1
    end
    if i > len then
        decode_error(len + 1, "unterminated string")
    end

    -- Slow path: string contains escape sequences.
    local parts = {}
    local pcount = 0
    if i > start then
        pcount = 1
        parts[1] = sub(str, start, i - 1)
    end
    while i <= len do
        local b = byte(str, i)
        if b == 34 then
            return concat(parts, "", 1, pcount), i + 1
        elseif b == 92 then
            i = i + 1
            if i > len then
                decode_error(i, "unterminated escape sequence")
            end
            local esc = byte(str, i)
            local mapped = ESCAPE_DECODE[esc]
            if mapped then
                pcount = pcount + 1
                parts[pcount] = mapped
                i = i + 1
            elseif esc == 117 then -- 'u'
                local cp = parse_hex4(str, i + 1)
                if not cp then
                    decode_error(i, "invalid unicode escape sequence")
                end
                i = i + 5
                if cp >= 0xD800 and cp <= 0xDBFF then
                    if byte(str, i) == 92 and byte(str, i + 1) == 117 then
                        local low = parse_hex4(str, i + 2)
                        if low and low >= 0xDC00 and low <= 0xDFFF then
                            cp = 0x10000 + (cp - 0xD800) * 1024 + (low - 0xDC00)
                            i = i + 6
                        else
                            cp = 0xFFFD
                        end
                    else
                        cp = 0xFFFD
                    end
                elseif cp >= 0xDC00 and cp <= 0xDFFF then
                    cp = 0xFFFD
                end
                pcount = pcount + 1
                parts[pcount] = codepoint_to_utf8(cp)
            else
                decode_error(i, "invalid escape sequence")
            end
        elseif b < 32 then
            decode_error(i, "unescaped control character in string")
        else
            local seg_start = i
            i = i + 1
            while i <= len do
                local sb = byte(str, i)
                if sb == 34 or sb == 92 or sb < 32 then
                    break
                end
                i = i + 1
            end
            pcount = pcount + 1
            parts[pcount] = sub(str, seg_start, i - 1)
        end
    end
    decode_error(len + 1, "unterminated string")
end

local function decode_number(str, pos, len)
    local start = pos
    local neg = false
    local b = byte(str, pos)
    if b == 45 then -- '-'
        neg = true
        pos = pos + 1
        b = byte(str, pos)
    end
    if not b then
        decode_error(start, "invalid number")
    end

    local is_int = true
    local acc = 0
    local digits = 0
    if b == 48 then -- '0'
        pos = pos + 1
        digits = 1
        local nb = byte(str, pos)
        if nb and nb >= 48 and nb <= 57 then
            decode_error(start, "leading zero in number")
        end
    elseif b >= 49 and b <= 57 then -- '1'..'9'
        while pos <= len do
            local d = byte(str, pos)
            if d < 48 or d > 57 then break end
            if digits < 15 then
                acc = acc * 10 + (d - 48)
            end
            digits = digits + 1
            pos = pos + 1
        end
    else
        decode_error(start, "invalid number")
    end

    local cur = byte(str, pos)
    if cur == 46 then -- '.'
        is_int = false
        pos = pos + 1
        local frac_start = pos
        while pos <= len do
            local d = byte(str, pos)
            if d < 48 or d > 57 then break end
            pos = pos + 1
        end
        if pos == frac_start then
            decode_error(start, "invalid number")
        end
        cur = byte(str, pos)
    end

    if cur == 69 or cur == 101 then -- 'E' or 'e'
        is_int = false
        pos = pos + 1
        cur = byte(str, pos)
        if cur == 43 or cur == 45 then -- '+' or '-'
            pos = pos + 1
        end
        local exp_start = pos
        while pos <= len do
            local d = byte(str, pos)
            if d < 48 or d > 57 then break end
            pos = pos + 1
        end
        if pos == exp_start then
            decode_error(start, "invalid number")
        end
    end

    if is_int and digits <= 15 then
        return neg and -acc or acc, pos
    end
    local num_str = sub(str, start, pos - 1)
    if NEED_DECPOINT_FIX then
        num_str = gsub(num_str, "%.", DECPOINT, 1)
    end
    local num = tonumber(num_str)
    if not num then
        decode_error(start, "invalid number")
    end
    return num, pos
end

local decode_value

local function decode_array(str, pos, len, nullval, depth)
    if depth >= MAX_DEPTH then
        decode_error(pos, "JSON nesting depth exceeded")
    end
    local arr = {}
    local idx = 0
    pos = skip_ws(str, pos + 1, len)
    if pos <= len and byte(str, pos) == 93 then -- ']'
        return arr, pos + 1
    end
    while true do
        local val
        val, pos = decode_value(str, pos, len, nullval, depth + 1)
        idx = idx + 1
        arr[idx] = val
        pos = skip_ws(str, pos, len)
        local b = byte(str, pos)
        if b == 44 then -- ','
            pos = skip_ws(str, pos + 1, len)
        elseif b == 93 then -- ']'
            return arr, pos + 1
        else
            decode_error(pos, "expected ',' or ']' in array")
        end
    end
end

local function decode_object(str, pos, len, nullval, depth)
    if depth >= MAX_DEPTH then
        decode_error(pos, "JSON nesting depth exceeded")
    end
    local obj = {}
    pos = skip_ws(str, pos + 1, len)
    if pos <= len and byte(str, pos) == 125 then -- '}'
        return obj, pos + 1
    end
    while true do
        if byte(str, pos) ~= 34 then -- '"'
            decode_error(pos, "expected string key in object")
        end
        local key
        key, pos = decode_string(str, pos, len)
        pos = skip_ws(str, pos, len)
        if byte(str, pos) ~= 58 then -- ':'
            decode_error(pos, "expected ':' after object key")
        end
        pos = skip_ws(str, pos + 1, len)
        local val
        val, pos = decode_value(str, pos, len, nullval, depth + 1)
        obj[key] = val
        pos = skip_ws(str, pos, len)
        local b = byte(str, pos)
        if b == 44 then -- ','
            pos = skip_ws(str, pos + 1, len)
        elseif b == 125 then -- '}'
            return obj, pos + 1
        else
            decode_error(pos, "expected ',' or '}' in object")
        end
    end
end

decode_value = function(str, pos, len, nullval, depth)
    pos = skip_ws(str, pos, len)
    if pos > len then
        decode_error(pos, "unexpected end of JSON input")
    end
    local b = byte(str, pos)
    if b == 34 then -- '"'
        return decode_string(str, pos, len)
    elseif b == 123 then -- '{'
        return decode_object(str, pos, len, nullval, depth)
    elseif b == 91 then -- '['
        return decode_array(str, pos, len, nullval, depth)
    elseif b == 45 or (b >= 48 and b <= 57) then -- '-' or '0'..'9'
        return decode_number(str, pos, len)
    elseif b == 116 then -- 't'
        if byte(str, pos + 1) == 114 and byte(str, pos + 2) == 117 and byte(str, pos + 3) == 101 then
            return true, pos + 4
        end
        decode_error(pos, "invalid literal")
    elseif b == 102 then -- 'f'
        if byte(str, pos + 1) == 97 and byte(str, pos + 2) == 108
            and byte(str, pos + 3) == 115 and byte(str, pos + 4) == 101 then
            return false, pos + 5
        end
        decode_error(pos, "invalid literal")
    elseif b == 110 then -- 'n'
        if byte(str, pos + 1) == 117 and byte(str, pos + 2) == 108 and byte(str, pos + 3) == 108 then
            return nullval, pos + 4
        end
        decode_error(pos, "invalid literal")
    else
        decode_error(pos, "unexpected character in JSON input")
    end
end

local function decode(str, pos, nullval)
    if type(str) ~= "string" then
        return nil, pos or 1, "expected string for JSON decode"
    end
    local len = #str
    pos = skip_ws(str, pos or 1, len)
    if pos > len then
        return nil, pos, "nothing"
    end
    local ok, val, next_pos = pcall(decode_value, str, pos, len, nullval, 0)
    if not ok then
        if type(val) == "table" and val.msg then
            return nil, val.pos, val.msg
        end
        return nil, pos, tostring(val)
    end
    return val, next_pos, nil
end

return {
    null = NULL,
    encode = encode,
    decode = decode,
}
