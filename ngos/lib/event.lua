-- NgOS Native Event & Timer Library
-- Drop-in replacement for OpenOS event.lua + full_event.lua under Fast Boot.
-- Improvements:
--   1. No per-signal handler table copy when nothing matches or is due.
--   2. Ctrl+Alt+C emits "interrupted" instead of killing NgOS back to OpenOS.
--   3. Exposes nextTimeout() so the kernel sleeps until the exact next timer.
--   4. Single compact module (no package.delay / full_event.lua overhead).
--   5. No silent writes to /tmp/event.log.

local computer = require("computer")
local keyboard = require("keyboard")

local event = {}
local handlers = {}
local lastInterrupt = -math.huge

event.handlers = handlers

local _pullSignal = computer.pullSignal
setmetatable(handlers, {
  __call = function(_, ...)
    return _pullSignal(...)
  end
})

function event.onError(message)
  -- Default no-op unless overridden by kernel.lua (avoids silent /tmp/event.log writes)
end

function event.register(key, callback, interval, times, opt_handlers)
  checkArg(2, callback, "function")
  local handler = {
    key = key,
    times = times or 1,
    callback = callback,
    interval = interval or math.huge,
  }
  handler.timeout = computer.uptime() + handler.interval
  opt_handlers = opt_handlers or handlers

  local id = 0
  repeat
    id = id + 1
  until not opt_handlers[id]

  opt_handlers[id] = handler
  return id
end

function event.nextTimeout(maxDeadline)
  local closest = maxDeadline or math.huge
  for _, handler in pairs(handlers) do
    local t = handler.timeout
    if t < closest then
      closest = t
    end
  end
  return closest
end

local function dispatchSignal(event_data, signal, now)
  -- Collect only handlers that match this signal or whose timer has expired.
  -- Avoids cloning the entire handlers table on every signal when idle.
  local due
  for id, handler in pairs(handlers) do
    local key = handler.key
    if key == nil or key == signal or now >= handler.timeout then
      if not due then
        due = {}
      end
      due[#due + 1] = id
      due[#due + 1] = handler
    end
  end
  if not due then
    return
  end

  local n = #due
  for i = 1, n, 2 do
    local id = due[i]
    local handler = due[i + 1]
    if handlers[id] == handler then
      handler.times = handler.times - 1
      handler.timeout = handler.timeout + handler.interval
      if handler.timeout < now and handler.interval < math.huge then
        handler.timeout = now + handler.interval
      end
      if handler.times <= 0 then
        handlers[id] = nil
      end
      local ok, res = pcall(handler.callback, table.unpack(event_data, 1, event_data.n))
      if not ok then
        pcall(event.onError, res)
      elseif res == false and handlers[id] == handler then
        handlers[id] = nil
      end
    end
  end
end

computer.pullSignal = function(seconds)
  checkArg(1, seconds, "number", "nil")
  seconds = seconds or math.huge
  local uptime = computer.uptime
  local deadline = uptime() + seconds

  repeat
    local now = uptime()
    if now - lastInterrupt > 1 and keyboard.isControlDown() and keyboard.isKeyDown(keyboard.keys.c) then
      lastInterrupt = now
      -- Keep NgOS alive: always push "interrupted" instead of invoking process.signal
      computer.pushSignal("interrupted", lastInterrupt)
    end

    local closest = event.nextTimeout(deadline)
    local wait = closest - uptime()
    if wait < 0 then
      wait = 0
    end

    local event_data = table.pack(_pullSignal(wait))
    local signal = event_data[1]
    dispatchSignal(event_data, signal, uptime())

    if signal ~= nil then
      return table.unpack(event_data, 1, event_data.n)
    end
  until uptime() >= deadline
end

local function createPlainFilter(name, ...)
  local filter = table.pack(...)
  if name == nil and filter.n == 0 then
    return nil
  end

  return function(...)
    local signal = table.pack(...)
    if name and not (type(signal[1]) == "string" and signal[1]:match(name)) then
      return false
    end
    for i = 1, filter.n do
      if filter[i] ~= nil and filter[i] ~= signal[i + 1] then
        return false
      end
    end
    return true
  end
end

local function createMultipleFilter(...)
  local filter = table.pack(...)
  if filter.n == 0 then
    return nil
  end

  return function(...)
    local signal = table.pack(...)
    if type(signal[1]) ~= "string" then
      return false
    end
    for i = 1, filter.n do
      if filter[i] ~= nil and signal[1]:match(filter[i]) then
        return true
      end
    end
    return false
  end
end

function event.listen(name, callback)
  checkArg(1, name, "string")
  checkArg(2, callback, "function")
  for _, handler in pairs(handlers) do
    if handler.key == name and handler.callback == callback then
      return false
    end
  end
  return event.register(name, callback, math.huge, math.huge)
end

function event.ignore(name, callback)
  checkArg(1, name, "string")
  checkArg(2, callback, "function")
  for id, handler in pairs(handlers) do
    if handler.key == name and handler.callback == callback then
      handlers[id] = nil
      return true
    end
  end
  return false
end

function event.timer(interval, callback, times)
  checkArg(1, interval, "number")
  checkArg(2, callback, "function")
  checkArg(3, times, "number", "nil")
  return event.register(false, callback, interval, times)
end

function event.cancel(timerId)
  checkArg(1, timerId, "number")
  if handlers[timerId] then
    handlers[timerId] = nil
    return true
  end
  return false
end

function event.pullFiltered(...)
  local args = table.pack(...)
  local seconds, filter = math.huge, nil

  if type(args[1]) == "function" then
    filter = args[1]
  else
    checkArg(1, args[1], "number", "nil")
    checkArg(2, args[2], "function", "nil")
    seconds = args[1]
    filter = args[2]
  end

  local deadline = computer.uptime() + (seconds or math.huge)
  repeat
    local waitTime = deadline - computer.uptime()
    if waitTime < 0 then
      break
    end
    local signal = table.pack(computer.pullSignal(waitTime))
    if signal.n > 0 then
      if not (seconds or filter) or filter == nil or filter(table.unpack(signal, 1, signal.n)) then
        return table.unpack(signal, 1, signal.n)
      end
    end
  until signal.n == 0
end

function event.pull(...)
  local args = table.pack(...)
  if type(args[1]) == "string" then
    return event.pullFiltered(createPlainFilter(...))
  else
    checkArg(1, args[1], "number", "nil")
    checkArg(2, args[2], "string", "nil")
    return event.pullFiltered(args[1], createPlainFilter(select(2, ...)))
  end
end

function event.pullMultiple(...)
  local seconds
  local args
  local first = ...
  if select("#", ...) > 0 and type(first) == "number" then
    seconds = first
    args = table.pack(select(2, ...))
    for i = 1, args.n do
      checkArg(i + 1, args[i], "string", "nil")
    end
  else
    args = table.pack(...)
    for i = 1, args.n do
      checkArg(i, args[i], "string", "nil")
    end
  end
  return event.pullFiltered(seconds, createMultipleFilter(table.unpack(args, 1, args.n)))
end

event.push = computer.pushSignal

return event
