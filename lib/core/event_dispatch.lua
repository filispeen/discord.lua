-- lib/core/event_dispatch.lua
-- Bounded coroutine pool for running event callbacks without allocating a new
-- coroutine and closure per event. Callbacks that yield stay suspended in
-- their own coroutine until they finish; only completed workers return to pool.

local coroutine_create = coroutine.create
local coroutine_resume = coroutine.resume
local coroutine_yield = coroutine.yield
local pcall = pcall
local unpack = rawget(table, "unpack") or unpack

local MAX_POOL = 64
local pool = {}
local pool_size = 0

local M = {}

local function run_step(kind, callback, a1, a2, report)
    local ok, err
    if kind == 0 then
        ok, err = pcall(callback)
    elseif kind == 1 then
        ok, err = pcall(callback, a1)
    elseif kind == 2 then
        ok, err = pcall(callback, a1, a2)
    else
        ok, err = pcall(callback, unpack(a1, 1, a1.n))
    end
    if not ok and report then
        report(err)
    end
end

-- Arguments and error state live inside run_step's frame so nothing is pinned
-- on the coroutine stack while parked in coroutine_yield().
local function worker_loop(kind, callback, a1, a2, report)
    local co = coroutine.running()
    run_step(kind, callback, a1, a2, report)
    while pool_size < MAX_POOL do
        pool_size = pool_size + 1
        pool[pool_size] = co
        run_step(coroutine_yield())
    end
end

local function acquire_and_resume(kind, callback, a1, a2, report)
    local co
    if pool_size > 0 then
        co = pool[pool_size]
        pool[pool_size] = nil
        pool_size = pool_size - 1
    else
        co = coroutine_create(worker_loop)
    end
    local ok, err = coroutine_resume(co, kind, callback, a1, a2, report)
    if not ok and report then
        report(err)
    end
end

function M.run0(callback, report)
    acquire_and_resume(0, callback, nil, nil, report)
end

function M.run1(callback, a1, report)
    acquire_and_resume(1, callback, a1, nil, report)
end

function M.run2(callback, a1, a2, report)
    acquire_and_resume(2, callback, a1, a2, report)
end

function M.run(callback, args, report)
    acquire_and_resume(3, callback, args, nil, report)
end

return M
