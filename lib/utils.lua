local function parseUrl(url)
  local protocol, host, port, pathname = string.match(url, "^(wss?)://([^:/]+):?(%d*)(/?[^#]*)")
  if not protocol or not host or host == "" then
    return nil, "Invalid URL"
  end
  local tls
  if protocol == "ws" then
    port = tonumber(port) or 80
    tls = false
  elseif protocol == "wss" then
    port = tonumber(port) or 443
    tls = true
  else
    return nil, "Sorry, only ws:// or wss:// protocols supported"
  end
  if pathname == "" then
    pathname = "/"
  end
  return {
    host = host,
    port = port,
    tls = tls,
    pathname = pathname
  }
end

-- Wrap a suspended coroutine and surface failures with its traceback.
local function assertResume(thread, ...)
  if coroutine.status(thread) ~= "suspended" then
    return false
  end

  local success, err = coroutine.resume(thread, ...)
  if not success then
    error(debug.traceback(thread, err), 0)
  end

  return true
end

-- Coordinates shutdown between the read and write halves of a uv stream.
local function makeCloser(socket)
  local closer = {
    read = false,
    written = false,
    errored = false,
  }

  local closed = false

  local function close()
    if closed then return end
    closed = true
    if not closer.readClosed then
      closer.readClosed = true
      if closer.onClose then
        closer.onClose()
      end
    end
    if not socket:is_closing() then
      socket:close()
    end
  end

  closer.close = close

  function closer.check()
    if closer.errored or (closer.read and closer.written) then
      return close()
    end
  end

  return closer
end

local READ_HIGH_WATER = 16
local EOF_SENTINEL = {}

local function makeRead(socket, closer)
  local paused = true

  local queue = {}
  local err_queue = {}
  local tindex = 0
  local dindex = 0

  local function dispatch(chunk, err)
    if tindex > dindex then
      local thread = queue[dindex]
      queue[dindex] = nil
      dindex = dindex + 1
      assertResume(thread, chunk, err)
    else
      if chunk == nil then
        queue[dindex] = EOF_SENTINEL
        err_queue[dindex] = err
      else
        queue[dindex] = chunk
      end
      dindex = dindex + 1
      if chunk ~= nil and not paused and (dindex - tindex) >= READ_HIGH_WATER then
        paused = true
        assert(socket:read_stop())
      end
    end
  end

  closer.onClose = function()
    if not closer.read then
      closer.read = true
      return dispatch(nil, closer.errored)
    end
  end

  local function onRead(err, chunk)
    if err then
      closer.errored = err
      return closer.check()
    end
    if not chunk then
      if closer.read then return end
      closer.read = true
      dispatch(nil, nil)
      return closer.check()
    end
    return dispatch(chunk, nil)
  end

  local function read()
    if dindex > tindex then
      local item = queue[tindex]
      queue[tindex] = nil
      if item == EOF_SENTINEL then
        local err = err_queue[tindex]
        err_queue[tindex] = nil
        tindex = tindex + 1
        return nil, err
      end
      tindex = tindex + 1
      return item
    end
    if paused then
      paused = false
      assert(socket:read_start(onRead))
    end
    queue[tindex] = coroutine.running()
    tindex = tindex + 1
    return coroutine.yield()
  end

  return read
end

local function makeWrite(socket, closer)
  local hasYielded, hasReturned
  local success, err, cbErr

  local function wait()
    local thread = coroutine.running()
    hasYielded, hasReturned = nil, nil
    return function(callbackErr)
      if hasYielded then
        hasYielded = false
        if coroutine.status(thread) == "suspended" then
          assertResume(thread, callbackErr)
        end
      else
        cbErr = callbackErr
        hasReturned = true
      end
    end
  end

  local function write(chunk)
    if closer.written then
      return nil, "already shutdown"
    end

    if chunk == nil then
      closer.written = true
      closer.check()
      success, err = socket:shutdown(wait())
      if not success then
        return nil, err
      end
      if not hasReturned then
        hasYielded = true
        cbErr = coroutine.yield()
      end
      return not cbErr, cbErr
    end

    success, err = socket:write(chunk, wait())
    if not success then
      closer.errored = err
      closer.check()
      return nil, err
    end
    if not hasReturned then
      hasYielded = true
      cbErr = coroutine.yield()
    end
    return not cbErr, cbErr
  end

  return write
end

local function wrapRead(socket)
  local closer = makeCloser(socket)
  closer.written = true
  return makeRead(socket, closer), closer.close
end

local function wrapWrite(socket)
  local closer = makeCloser(socket)
  closer.read = true
  return makeWrite(socket, closer), closer.close
end

local function wrapStream(socket)
  assert(socket
    and socket.write
    and socket.shutdown
    and socket.read_start
    and socket.read_stop
    and socket.is_closing
    and socket.close, "socket does not appear to be a socket/uv_stream_t")

  local closer = makeCloser(socket)
  return makeRead(socket, closer), makeWrite(socket, closer), closer.close
end

return {
  parseUrl = parseUrl,
  wrapRead = wrapRead,
  wrapWrite = wrapWrite,
  wrapStream = wrapStream,
}