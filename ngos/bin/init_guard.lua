-- NgOS Init Guard & Fast Boot (opt-in /init.lua manager)
-- Usage:
--   /ngos/bin/init_guard.lua status
--   /ngos/bin/init_guard.lua install    (BSOD guard around stock OpenOS /init.lua)
--   /ngos/bin/init_guard.lua fastboot   (trimmed /ngos/system/boot.lua + recovery key)
--   /ngos/bin/init_guard.lua uninstall  (restore original OpenOS /init.lua)
--
-- Always backs up the original OpenOS /init.lua to /init.lua.ngos_bak before
-- replacing it, never overwrites an existing backup, and syntax-checks with
-- load() before writing.
local fs = require("filesystem")

local INIT_PATH = "/init.lua"
local BACKUP_PATH = "/init.lua.ngos_bak"
local MARKER_GUARD = "-- NgOS Init Guard"
local MARKER_FAST = "-- NgOS Fast Boot"

local GUARD_WRAPPER = [=[-- NgOS Init Guard
do
  local _component = component
  local _computer = computer
  local addr = _computer.getBootAddress()
  local invoke = _component.invoke

  local function readAll(file)
    local h = invoke(addr, "open", file, "r")
    if not h then return nil, "cannot open " .. tostring(file) end
    local parts = {}
    while true do
      local chunk = invoke(addr, "read", h, math.huge)
      if not chunk then break end
      parts[#parts + 1] = chunk
    end
    invoke(addr, "close", h)
    return table.concat(parts)
  end

  local function bsod(err)
    local gpuAddr = _component.list("gpu")()
    local screenAddr = _component.list("screen")()
    if gpuAddr and screenAddr then
      pcall(invoke, gpuAddr, "bind", screenAddr)
      local ok, w, h = pcall(invoke, gpuAddr, "getResolution")
      if ok and w and h then
        local depth = 1
        pcall(function() depth = invoke(gpuAddr, "maxDepth") end)
        pcall(invoke, gpuAddr, "setBackground", depth >= 4 and 0x0000AA or 0x000000)
        pcall(invoke, gpuAddr, "setForeground", 0xFFFFFF)
        pcall(invoke, gpuAddr, "fill", 1, 1, w, h, " ")
        pcall(invoke, gpuAddr, "set", 2, 2, "NgOS / OpenOS - SYSTEM CRASH")
        pcall(invoke, gpuAddr, "set", 2, 3, string.rep("-", math.max(1, w - 4)))
        local msg = tostring(err or "Unknown boot error")
        local maxW = math.max(10, w - 4)
        local row, pos = 5, 1
        while pos <= #msg and row <= h - 4 do
          local chunk = msg:sub(pos, pos + maxW - 1)
          local nl = chunk:find("\n", 1, true)
          if nl then
            chunk = chunk:sub(1, nl - 1)
            pos = pos + nl
          else
            pos = pos + maxW
          end
          pcall(invoke, gpuAddr, "set", 2, row, chunk)
          row = row + 1
        end
        pcall(invoke, gpuAddr, "set", 2, h - 1, "Press any key or tap to reboot...")
      end
    end
    while true do
      local ev = _computer.pullSignal()
      if ev == "key_down" or ev == "touch" then
        _computer.shutdown(true)
      end
    end
  end

  local ok, err = xpcall(function()
    local src, rerr = readAll("/init.lua.ngos_bak")
    if not src then error(rerr or "Missing /init.lua.ngos_bak", 0) end
    local fn, lerr = load(src, "=/init.lua.ngos_bak", "bt", _G)
    if not fn then error(lerr or "Failed to load /init.lua.ngos_bak", 0) end
    return fn()
  end, function(msg)
    return tostring(msg)
  end)

  if not ok then
    bsod(err)
  end
end
]=]

local FASTBOOT_WRAPPER = [=[-- NgOS Fast Boot
do
  local _component = component
  local _computer = computer
  local _unicode = unicode
  local _process = process
  local addr = _computer.getBootAddress()
  local invoke = _component.invoke

  local function readAll(file)
    local h = invoke(addr, "open", file, "r")
    if not h then return nil, "cannot open " .. tostring(file) end
    local parts = {}
    while true do
      local chunk = invoke(addr, "read", h, math.huge)
      if not chunk then break end
      parts[#parts + 1] = chunk
    end
    invoke(addr, "close", h)
    return table.concat(parts)
  end

  local function raw_loadfile(file)
    local src, err = readAll(file)
    if not src then return nil, err end
    return load(src, "=" .. tostring(file), "bt", _G)
  end

  local function runRecovery()
    _G.component = _component
    _G.computer = _computer
    _G.unicode = _unicode
    _G.process = _process
    _G.NGOS_RECOVERY_MODE = true
    local fn, err = raw_loadfile("/init.lua.ngos_bak")
    if not fn then error(err or "Missing /init.lua.ngos_bak", 0) end
    return fn()
  end

  local function bsod(err)
    local gpuAddr = _component.list("gpu")()
    local screenAddr = _component.list("screen")()
    if gpuAddr and screenAddr then
      pcall(invoke, gpuAddr, "bind", screenAddr)
      local ok, w, h = pcall(invoke, gpuAddr, "getResolution")
      if ok and w and h then
        local depth = 1
        pcall(function() depth = invoke(gpuAddr, "maxDepth") end)
        pcall(invoke, gpuAddr, "setBackground", depth >= 4 and 0x0000AA or 0x000000)
        pcall(invoke, gpuAddr, "setForeground", 0xFFFFFF)
        pcall(invoke, gpuAddr, "fill", 1, 1, w, h, " ")
        pcall(invoke, gpuAddr, "set", 2, 2, "NgOS Fast Boot - SYSTEM CRASH")
        pcall(invoke, gpuAddr, "set", 2, 3, string.rep("-", math.max(1, w - 4)))
        local msg = tostring(err or "Unknown boot error")
        local maxW = math.max(10, w - 4)
        local row, pos = 5, 1
        while pos <= #msg and row <= h - 4 do
          local chunk = msg:sub(pos, pos + maxW - 1)
          local nl = chunk:find("\n", 1, true)
          if nl then
            chunk = chunk:sub(1, nl - 1)
            pos = pos + nl
          else
            pos = pos + maxW
          end
          pcall(invoke, gpuAddr, "set", 2, row, chunk)
          row = row + 1
        end
        pcall(invoke, gpuAddr, "set", 2, h - 1, "[R] Reboot   [S] OpenOS Recovery Shell")
      end
    end
    while true do
      local ev, _, ch, code = _computer.pullSignal()
      if ev == "key_down" then
        if ch == 115 or ch == 83 or code == 31 then
          return "recovery"
        elseif ch == 114 or ch == 82 or code == 19 then
          _computer.shutdown(true)
        end
      end
    end
  end

  local wantRecovery = false
  local gpuAddr = _component.list("gpu")()
  local screenAddr = _component.list("screen")()
  if gpuAddr and screenAddr then
    pcall(invoke, gpuAddr, "bind", screenAddr)
    local ok, w, h = pcall(invoke, gpuAddr, "getResolution")
    if ok and w and h then
      pcall(invoke, gpuAddr, "setBackground", 0x000000)
      pcall(invoke, gpuAddr, "setForeground", 0xAAAAAA)
      pcall(invoke, gpuAddr, "fill", 1, 1, w, h, " ")
      pcall(invoke, gpuAddr, "set", 1, 1, "NgOS Fast Boot - Press [S] or [Shift] for OpenOS Recovery...")
    end
  end

  local deadline = _computer.uptime() + 1.5
  local lastSec = -1
  while _computer.uptime() < deadline do
    local remain = deadline - _computer.uptime()
    if remain <= 0 then break end
    local secLeft = math.ceil(remain)
    if gpuAddr and screenAddr and secLeft ~= lastSec then
      lastSec = secLeft
      pcall(invoke, gpuAddr, "set", 1, 2, "Starting NgOS in " .. tostring(secLeft) .. "s...  ")
    end
    local ev, _, ch, code = _computer.pullSignal(math.min(remain, 0.25))
    if ev == "key_down" or ev == "key_up" then
      if ch == 115 or ch == 83 or code == 31 or code == 42 or code == 54 then
        wantRecovery = true
        break
      end
    end
  end

  if wantRecovery then
    local ok, err = xpcall(runRecovery, function(msg) return tostring(msg) end)
    if not ok then bsod(err) end
    return
  end

  while true do
    local ok, err = xpcall(function()
      local bootFn, bErr = raw_loadfile("/ngos/system/boot.lua")
      if not bootFn then error(bErr or "Missing /ngos/system/boot.lua", 0) end
      bootFn(raw_loadfile)

      local kernelFn, kErr = raw_loadfile("/ngos/system/kernel.lua")
      if not kernelFn then error(kErr or "Missing /ngos/system/kernel.lua", 0) end
      return kernelFn()
    end, function(msg)
      return tostring(msg)
    end)

    if ok then
      _computer.shutdown(true)
    end

    local action = bsod(err)
    if action == "recovery" then
      local rok, rerr = xpcall(runRecovery, function(msg) return tostring(msg) end)
      if not rok then
        bsod(rerr)
      end
      return
    end
  end
end
]=]

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function getMode()
    local current = readFile(INIT_PATH)
    if not current then return "missing" end
    if current:sub(1, #MARKER_FAST) == MARKER_FAST then return "fastboot" end
    if current:sub(1, #MARKER_GUARD) == MARKER_GUARD then return "guard" end
    return "stock"
end

local args = { ... }
local cmd = (args[1] or "status"):lower()
local quiet = (args[2] == "quiet")
local function say(msg)
    if not quiet then
        print(msg)
    end
end

local function installWrapperQuiet(wrapper, modeName)
    if not fs.exists(INIT_PATH) then
        return false, "Error: " .. INIT_PATH .. " not found."
    end
    local compiled, compileErr = load(wrapper, "=/init.lua", "t")
    if not compiled then
        return false, "Syntax error: " .. tostring(compileErr)
    end
    if not fs.exists(BACKUP_PATH) then
        local orig = readFile(INIT_PATH)
        if not orig then
            return false, "Could not read " .. INIT_PATH
        end
        local fb = io.open(BACKUP_PATH, "wb")
        if not fb then
            return false, "Could not create backup"
        end
        fb:write(orig)
        fb:close()
    end
    local tmp = INIT_PATH .. ".ngos_tmp"
    local ft = io.open(tmp, "wb")
    if not ft then
        return false, "Could not write temp file"
    end
    ft:write(wrapper)
    ft:close()
    local removed = fs.remove(INIT_PATH)
    if not removed then
        fs.remove(tmp)
        return false, "Could not replace " .. INIT_PATH
    end
    local renamed = fs.rename(tmp, INIT_PATH)
    if not renamed then
        fs.rename(BACKUP_PATH, INIT_PATH)
        return false, "Could not finalize " .. INIT_PATH .. " (restored)"
    end
    return true, modeName .. " enabled! Reboot to apply."
end

if cmd == "status" then
    local mode = getMode()
    if mode == "fastboot" then
        say("NgOS Init Mode: FAST BOOT (backup: " .. BACKUP_PATH .. ")")
    elseif mode == "guard" then
        say("NgOS Init Mode: INIT GUARD (backup: " .. BACKUP_PATH .. ")")
    else
        say("NgOS Init Mode: STOCK OpenOS (not installed)")
    end
    return true, mode
end

if cmd == "install" then
    if getMode() == "guard" then
        say("NgOS Init Guard is already installed.")
        return true, "Init Guard already enabled."
    end
    local ok, msg = installWrapperQuiet(GUARD_WRAPPER, "Init Guard")
    say(msg)
    return ok, msg
end

if cmd == "fastboot" then
    if not fs.exists("/ngos/system/boot.lua") then
        local msg = "Missing /ngos/system/boot.lua. Update NgOS first."
        say("Error: " .. msg)
        return false, msg
    end
    if not fs.exists("/ngos/system/kernel.lua") then
        local msg = "Missing /ngos/system/kernel.lua."
        say("Error: " .. msg)
        return false, msg
    end
    local ok, msg = installWrapperQuiet(FASTBOOT_WRAPPER, "Fast Boot")
    say(msg)
    return ok, msg
end

if cmd == "uninstall" then
    if not fs.exists(BACKUP_PATH) then
        local msg = "Backup " .. BACKUP_PATH .. " not found."
        say("Error: " .. msg)
        return false, msg
    end
    local orig = readFile(BACKUP_PATH)
    if not orig then
        local msg = "Could not read " .. BACKUP_PATH
        say("Error: " .. msg)
        return false, msg
    end
    local compiled, compileErr = load(orig, "=/init.lua", "bt")
    if not compiled then
        local msg = "Backup syntax error: " .. tostring(compileErr)
        say("Error: " .. msg)
        return false, msg
    end
    local tmp = INIT_PATH .. ".ngos_tmp"
    local ft = io.open(tmp, "wb")
    if not ft then
        local msg = "Could not write temp file"
        say("Error: " .. msg)
        return false, msg
    end
    ft:write(orig)
    ft:close()
    if fs.exists(INIT_PATH) then fs.remove(INIT_PATH) end
    if fs.rename(tmp, INIT_PATH) then
        fs.remove(BACKUP_PATH)
        local msg = "Stock OpenOS restored. Reboot to apply."
        say(msg)
        return true, msg
    else
        local msg = "Failed to restore " .. INIT_PATH
        say("Error: " .. msg)
        return false, msg
    end
end

say("Usage: /ngos/bin/init_guard.lua <status|install|fastboot|uninstall>")
return false, "Invalid command"
