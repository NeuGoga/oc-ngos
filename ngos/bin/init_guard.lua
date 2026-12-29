-- NgOS Init Guard (opt-in /init.lua watchdog installer)
-- Usage:
--   /ngos/bin/init_guard.lua status
--   /ngos/bin/init_guard.lua install
--   /ngos/bin/init_guard.lua uninstall
--
-- Backs up the original OpenOS /init.lua to /init.lua.ngos_bak and wraps it
-- with a minimal raw-GPU blue screen so OpenOS crashes can reboot cleanly.
local fs = require("filesystem")

local INIT_PATH = "/init.lua"
local BACKUP_PATH = "/init.lua.ngos_bak"
local MARKER = "-- NgOS Init Guard"

local WRAPPER = [=[-- NgOS Init Guard
do
  local addr = computer.getBootAddress()
  local invoke = component.invoke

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
    local gpuAddr = component.list("gpu")()
    local screenAddr = component.list("screen")()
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
      local ev = computer.pullSignal()
      if ev == "key_down" or ev == "touch" then
        computer.shutdown(true)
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

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function isInstalled()
    local current = readFile(INIT_PATH)
    return current ~= nil and current:sub(1, #MARKER) == MARKER
end

local args = { ... }
local cmd = (args[1] or "status"):lower()

if cmd == "status" then
    if isInstalled() then
        print("NgOS Init Guard: INSTALLED (backup: " .. BACKUP_PATH .. ")")
    else
        print("NgOS Init Guard: NOT installed")
    end
    return
end

if cmd == "install" then
    if isInstalled() then
        print("NgOS Init Guard is already installed.")
        return
    end
    if not fs.exists(INIT_PATH) then
        print("Error: " .. INIT_PATH .. " not found.")
        return
    end

    -- Verify wrapper syntax before touching /init.lua
    local compiled, compileErr = load(WRAPPER, "=/init.lua", "t")
    if not compiled then
        print("Error: Wrapper failed syntax check: " .. tostring(compileErr))
        return
    end

    -- Save backup (do not overwrite an existing backup)
    if not fs.exists(BACKUP_PATH) then
        local orig = readFile(INIT_PATH)
        if not orig then
            print("Error: Could not read " .. INIT_PATH)
            return
        end
        local fb = io.open(BACKUP_PATH, "wb")
        if not fb then
            print("Error: Could not create backup " .. BACKUP_PATH)
            return
        end
        fb:write(orig)
        fb:close()
    end

    local tmp = INIT_PATH .. ".ngos_tmp"
    local ft = io.open(tmp, "wb")
    if not ft then
        print("Error: Could not write " .. tmp)
        return
    end
    ft:write(WRAPPER)
    ft:close()

    local removed = fs.remove(INIT_PATH)
    if not removed then
        fs.remove(tmp)
        print("Error: Could not replace " .. INIT_PATH)
        return
    end
    local renamed = fs.rename(tmp, INIT_PATH)
    if not renamed then
        fs.rename(BACKUP_PATH, INIT_PATH)
        print("Error: Could not finalize " .. INIT_PATH .. " (original restored)")
        return
    end

    print("NgOS Init Guard installed!")
    print("Original /init.lua backed up to " .. BACKUP_PATH)
    print("Reboot to activate. Run 'init_guard.lua uninstall' to revert.")
    return
end

if cmd == "uninstall" then
    if not fs.exists(BACKUP_PATH) then
        print("Error: Backup " .. BACKUP_PATH .. " not found.")
        return
    end
    local orig = readFile(BACKUP_PATH)
    if not orig then
        print("Error: Could not read " .. BACKUP_PATH)
        return
    end
    local compiled, compileErr = load(orig, "=/init.lua", "bt")
    if not compiled then
        print("Error: Backup failed syntax check: " .. tostring(compileErr))
        return
    end
    local tmp = INIT_PATH .. ".ngos_tmp"
    local ft = io.open(tmp, "wb")
    if not ft then
        print("Error: Could not write " .. tmp)
        return
    end
    ft:write(orig)
    ft:close()

    if fs.exists(INIT_PATH) then fs.remove(INIT_PATH) end
    if fs.rename(tmp, INIT_PATH) then
        fs.remove(BACKUP_PATH)
        print("NgOS Init Guard removed. Original /init.lua restored.")
    else
        print("Error: Failed to restore " .. INIT_PATH)
    end
    return
end

print("Usage: /ngos/bin/init_guard.lua <status|install|uninstall>")