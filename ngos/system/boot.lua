-- NgOS Fast Boot (Hybrid / Trimmed OpenOS 1.8.9 core)
-- Loaded by /init.lua (opt-in via `/ngos/bin/init_guard.lua fastboot`).
-- Reuses mature OpenOS core libraries (package, buffer, filesystem, io,
-- component, devfs, process, os, keyboard) while skipping or lazy-loading the
-- heavy CLI stack (sh, shell, tty, vt100, term, text, transforms, rc).

local raw_loadfile = ...

_G._OSVERSION = "OpenOS 1.8.9 (NgOS)"

local component = component
local computer = computer
local unicode = unicode

-- Runlevel information (compatible with OpenOS apps/libs)
_G.runlevel = "S"
local shutdown = computer.shutdown
computer.runlevel = function() return _G.runlevel end
computer.shutdown = function(reboot)
  _G.runlevel = reboot and 6 or 0
  if os.sleep then
    computer.pushSignal("shutdown")
    os.sleep(0.1)
  end
  shutdown(reboot)
end

local w, h
local screen = component.list("screen", true)()
local gpu = screen and component.list("gpu", true)()
if gpu then
  gpu = component.proxy(gpu)
  if not gpu.getScreen() then
    gpu.bind(screen)
  end
  _G.boot_screen = gpu.getScreen()
  w, h = gpu.maxResolution()
  gpu.setResolution(w, h)
  gpu.setBackground(0x000000)
  gpu.setForeground(0xFFFFFF)
  gpu.fill(1, 1, w, h, " ")
end

local y = 1
local uptime = computer.uptime
local pull = computer.pullSignal
local last_sleep = uptime()
local function status(msg)
  if gpu then
    gpu.set(1, y, msg)
    if y == h then
      gpu.copy(1, 2, w, h - 1, 0, -1)
      gpu.fill(1, h, w, 1, " ")
    else
      y = y + 1
    end
  end
  if uptime() - last_sleep > 1 then
    local signal = table.pack(pull(0))
    if signal.n > 0 then
      computer.pushSignal(table.unpack(signal, 1, signal.n))
    end
    last_sleep = uptime()
  end
end

status("Booting NgOS (trimmed OpenOS 1.8.9 core)...")

local function boot_dofile(file)
  status("> " .. file)
  local program, reason = raw_loadfile(file)
  if program then
    local result = table.pack(pcall(program))
    if result[1] then
      return table.unpack(result, 2, result.n)
    else
      error(result[2])
    end
  else
    error(reason)
  end
end

local function boot_exists(path)
  return component.invoke(computer.getBootAddress(), "exists", path)
end

local function read_rom_file(file)
  local addr = computer.getBootAddress()
  local handle = component.invoke(addr, "open", file, "r")
  if not handle then return nil end
  local parts = {}
  while true do
    local chunk = component.invoke(addr, "read", handle, math.maxinteger or math.huge)
    if not chunk then break end
    parts[#parts + 1] = chunk
  end
  component.invoke(addr, "close", handle)
  return table.concat(parts)
end

status("Initializing package management...")
local package = boot_dofile("/lib/package.lua")

do
  _G.component = nil
  _G.computer = nil
  _G.process = nil
  _G.unicode = nil
  _G.package = package

  package.loaded.component = component
  package.loaded.computer = computer
  package.loaded.unicode = unicode
  package.loaded.buffer = boot_dofile("/lib/buffer.lua")
  package.loaded.filesystem = boot_dofile("/lib/filesystem.lua")

  _G.io = boot_dofile("/lib/io.lua")
end

-- Patch 1: Intercept package.delay for /lib/core/full_filesystem.lua so the
-- top-level `local shell = require("shell")` does NOT drag the CLI stack into
-- RAM on the first fs.makeDirectory / fs.size / fs.remove / fs.rename / fs.copy.
do
  local orig_delay = package.delay
  local full_fs_loaded = false
  local function load_patched_full_fs()
    if full_fs_loaded then return end
    full_fs_loaded = true
    local src = read_rom_file("/lib/core/full_filesystem.lua")
    if src then
      local patched, n1 = src:gsub("local%s+shell%s*=%s*require%s*%(%s*[\"']shell[\"']%s*%)", "local shell = nil", 1)
      local n2 = 0
      if n1 > 0 then
        patched, n2 = patched:gsub(
          "os%.execute%s*=%s*function%s*%(%s*command%s*%)%s*if%s+not%s+command%s+then.-end.-end",
          "os.execute = function(command)\n  if not command then\n    return true\n  end\n  return require(\"shell\").execute(command)\nend",
          1
        )
      end
      if n1 > 0 and n2 > 0 then
        local fn, err = load(patched, "=/lib/core/full_filesystem.lua", "bt", _G)
        if fn then
          return fn()
        end
      end
    end
    return dofile("/lib/core/full_filesystem.lua")
  end

  package.delay = function(lib, file)
    if file == "/lib/core/full_filesystem.lua" then
      local mt = {}
      function mt.__index(tbl, key)
        mt.__index = nil
        load_patched_full_fs()
        return tbl[key]
      end
      if lib.internal then
        setmetatable(lib.internal, mt)
      end
      setmetatable(lib, mt)
      return
    end
    return orig_delay(lib, file)
  end
end

-- Patch 2: Avoid `require("shell").resolve(path)` inside io.open() unless
-- shell is already loaded (saves pulling sh/shell/tty/vt100/term on the very
-- first io.open("/etc/os.info", "r")).
do
  local fs = package.loaded.filesystem
  local buffer = package.loaded.buffer
  _G.io.open = function(path, mode)
    local resolved_path
    if package.loaded.shell then
      resolved_path = package.loaded.shell.resolve(path)
    elseif type(path) == "string" and path:sub(1, 1) == "/" then
      resolved_path = fs.canonical(path)
    else
      local pwd = (os.getenv and os.getenv("PWD")) or "/"
      resolved_path = fs.concat(pwd, path)
    end
    local stream, result = fs.open(resolved_path, mode)
    if stream then
      return buffer.new(mode, stream)
    else
      return nil, result
    end
  end
end

-- Patch 3: Lazy-bind tty when an app (e.g. Term) first calls require("tty").
package.preload["tty"] = function()
  package.preload["tty"] = nil
  local fn, err = loadfile("/lib/tty.lua")
  if not fn then error(err, 0) end
  local tty = fn("tty")
  if component.isAvailable("gpu") and component.isAvailable("screen") and not tty.gpu() then
    tty.bind(component.gpu)
  end
  return tty
end

-- Patch 4: Lazy-init tty-backed io.stdin/stdout/stderr only if actually used.
do
  local tty_io_ready = false
  local function ensure_tty_io()
    if tty_io_ready then return end
    tty_io_ready = true
    if boot_exists("/boot/03_io.lua") then
      boot_dofile("/boot/03_io.lua")
    end
  end

  local io_mt = getmetatable(_G.io) or {}
  io_mt.__index = function(_, k)
    if k == "stdin" or k == "stdout" or k == "stderr" then
      ensure_tty_io()
      if k == "stdin" then return _G.io.input() end
      if k == "stdout" then return _G.io.output() end
      return _G.io.error()
    end
    return nil
  end
  setmetatable(_G.io, io_mt)

  local orig_stream = _G.io.stream
  _G.io.stream = function(fd, file, mode)
    if file == nil and fd >= 0 and fd <= 2 then
      local cur = orig_stream(fd, nil, mode)
      if cur == nil then
        ensure_tty_io()
      end
    end
    return orig_stream(fd, file, mode)
  end
end

status("Initializing file system...")
require("filesystem").mount(computer.getBootAddress(), "/")

status("Running core boot scripts...")
-- Run 00_base.lua (defines loadfile/dofile/print) and 01_process.lua first,
-- because /lib/package.lua uses loadfile() when loading event & keyboard.
local pre_event_scripts = {
  "/boot/00_base.lua",
  "/boot/01_process.lua",
}
for i = 1, #pre_event_scripts do
  local path = pre_event_scripts[i]
  if boot_exists(path) then
    boot_dofile(path)
  end
end

-- Load native NgOS event engine before 02_os.lua / 04_component.lua
if boot_exists("/ngos/lib/event.lua") then
  status("> /ngos/lib/event.lua")
  package.loaded.event = boot_dofile("/ngos/lib/event.lua")
end

local post_event_scripts = {
  "/boot/02_os.lua",
  "/boot/04_component.lua",
  "/boot/10_devfs.lua",
  "/boot/92_keyboard.lua",
}
for i = 1, #post_event_scripts do
  local path = post_event_scripts[i]
  if boot_exists(path) then
    boot_dofile(path)
  end
end

-- Minimal replacement for /boot/90_filesystem.lua (no shell, no autorun)
do
  local event = require("event")
  local fs = require("filesystem")
  local tmp = computer.tmpAddress()

  local function onFsAdded(_, address, componentType)
    if componentType == "filesystem" and tmp ~= address then
      local proxy = fs.proxy(address)
      if proxy then
        local name = address:sub(1, 3)
        while fs.exists(fs.concat("/mnt", name)) and name:len() < address:len() do
          name = address:sub(1, name:len() + 1)
        end
        fs.mount(proxy, fs.concat("/mnt", name))
      end
    end
  end

  local function onFsRemoved(_, address, componentType)
    if componentType == "filesystem" then
      local loaded_shell = package.loaded.shell
      if loaded_shell then
        local cur = fs.get(loaded_shell.getWorkingDirectory())
        if cur and cur.address == address then
          loaded_shell.setWorkingDirectory("/")
        end
      end
      fs.umount(address)
    end
  end

  event.listen("component_added", onFsAdded)
  event.listen("component_removed", onFsRemoved)
  package.delay(fs, "/lib/core/full_filesystem.lua")
end

-- Minimal replacement for /boot/91_gpu.lua (binds gpu/screen without loading tty)
do
  local event = require("event")

  local function onGpuOrScreenAvailable(_, componentType)
    if (componentType == "screen" and component.isAvailable("gpu")) or
       (componentType == "gpu" and component.isAvailable("screen"))
    then
      local g, s = component.gpu, component.screen
      local screen_address = s.address
      if g.getScreen() ~= screen_address then
        g.bind(screen_address)
      end
      local depth = math.floor(2 ^ (g.getDepth()))
      os.setenv("TERM", "term-" .. depth .. "color")
      event.push("gpu_bound", g.address, screen_address)

      local loaded_tty = package.loaded.tty
      if loaded_tty and loaded_tty.gpu() ~= g then
        loaded_tty.bind(g)
        event.push("term_available")
      end
    end
  end

  event.listen("component_available", onGpuOrScreenAvailable)
end

-- Minimal replacement for /boot/93_term.lua (only updates tty if already loaded)
do
  local event = require("event")

  local function components_changed(ename, address, ctype)
    local tty = package.loaded.tty
    if not tty or not tty.window then return end
    local window = tty.window

    if ename == "component_available" or ename == "component_unavailable" then
      ctype = address
    end

    if ename == "component_removed" or ename == "component_unavailable" then
      if ctype == "gpu" and window.gpu and window.gpu.address == address then
        window.gpu = nil
        window.keyboard = nil
      elseif ctype == "keyboard" then
        window.keyboard = nil
      end
      if (ctype == "screen" or ctype == "gpu") and not tty.isAvailable() then
        event.push("term_unavailable")
      end
    elseif (ename == "component_added" or ename == "component_available") and ctype == "keyboard" then
      window.keyboard = nil
    end
  end

  event.listen("component_removed", components_changed)
  event.listen("component_added", components_changed)
  event.listen("component_available", components_changed)
  event.listen("component_unavailable", components_changed)
end

-- Minimal replacement for /boot/94_shell.lua (no hostname script exec)
do
  local fs = require("filesystem")
  if fs.exists("/etc/hostname") then
    local f = io.open("/etc/hostname", "r")
    if f then
      local hn = f:read("*l")
      f:close()
      if hn and hn ~= "" then
        os.setenv("HOSTNAME", (hn:gsub("%s+$", "")))
      end
    end
  end
  os.setenv("SHELL", "/bin/sh.lua")
end

status("Initializing components...")
for c, t in component.list() do
  computer.pushSignal("component_added", c, t)
end

status("Initializing system...")
computer.pushSignal("init")
require("event").pull(1, "init")
_G.runlevel = 1
