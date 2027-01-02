if _G.NGOS_RECOVERY_MODE then
    _G.NGOS_RECOVERY_MODE = nil
    package.path = package.path .. ";/?.lua;/ngos/system/?.lua;/ngos/lib/?.lua"
    local okSec, secRec = pcall(dofile, "/ngos/system/security.lua")
    if okSec and secRec and secRec.isEnabled and secRec.isEnabled() then
        -- Block Ctrl+Alt+C / interrupts from bypassing the password prompt
        while true do
            local okAuth, authed = pcall(secRec.bootLogin)
            if okAuth and authed then
                break
            end
        end
    end
    local okComp, compRec = pcall(require, "component")
    if okComp and compRec.isAvailable("gpu") then
        local g = compRec.gpu
        local gw, gh = g.getResolution()
        g.setBackground(0x000000)
        g.setForeground(0xFFFFFF)
        g.fill(1, 1, gw, gh, " ")
    end
    print("NgOS Recovery Mode (OpenOS Shell)")
    print("Type 'reboot' to return to NgOS Fast Boot,")
    print("or '/ngos/system/kernel.lua' to start NgOS now.")
    return
end

_G.unpack = _G.unpack or table.unpack

package.path = package.path .. ";/?.lua;/ngos/system/?.lua;/ngos/lib/?.lua"

local computer = require("computer")
local component = require("component")
local fs = require("filesystem")
local okCfg, cfg = pcall(require, "cfg")
if not okCfg then cfg = dofile("/ngos/lib/cfg.lua") end
local realEvent = require("event")

local gpu = component.gpu
local w, h = gpu.getResolution()

_G.ngos = {}

local RESERVE_BYTES = 8192
local LOW_MEM_THRESHOLD = 16384
local LOW_MEM_CONFIRM_TICKS = 12
local CRASH_LOG_DIR = "/var/log"
local CRASH_LOG_PATH = "/var/log/ngos_crashes.tbl"
local MAX_CRASH_LOGS = 20
local MAX_CRASH_MSG_LEN = 512
local MSG_OOM = "Out of memory"
local MSG_LOW_MEM = "App stopped: low memory"
local emergencyReserve = string.rep(" ", RESERVE_BYTES)

local function restoreReserve()
    if not emergencyReserve then
        pcall(function()
            emergencyReserve = string.rep(" ", RESERVE_BYTES)
        end)
    end
end

local function loadOSVersion()
    if fs.exists("/etc/os.info") then
        local f = io.open("/etc/os.info", "r")
        if f then
            local content = f:read("*a")
            f:close()
            local data = cfg.decode(content)
            local ok = (data ~= nil)
            if ok and type(data) == "table" and data.version then
                return tostring(data.version)
            end
        end
    end
    return "Dev Build"
end

_G.ngos.version = loadOSVersion()
_G.ngos.crashLogPath = CRASH_LOG_PATH

local themeLib = dofile("/ngos/system/theme.lua")
themeLib.load()
_G.ngos.themeLib = themeLib
_G.ngos.theme = themeLib.colors

local sec = dofile("/ngos/system/security.lua")
sec.checkIntegrity()
sec.bootLogin()

local processes = {}
local pidCounter = 1
local activeProcess = nil
local isTaskSwitcherOpen = false
local desktopRoutine = nil
local overlayDirty = true
local inCrashScreen = false
local lowMemTicks = 0
local pendingSysBgError = nil

local function getAppName(path)
    local parts = {}
    for part in tostring(path or ""):gmatch("[^/]+") do
        table.insert(parts, part)
    end

    local fileName = parts[#parts] or "Unknown"

    if fileName == "app.lua" and #parts >= 2 then
        return parts[#parts - 1]
    end

    return fileName:gsub("%.lua$", "")
end

local function findProcessByPid(pid)
    for _, p in ipairs(processes) do
        if p.pid == pid then
            return p
        end
    end
    return nil
end

local function cleanupProcess(proc)
    if not proc or proc.cleaned then return end
    proc.cleaned = true
    proc.alive = false

    if proc.onCloseHooks then
        for _, fn in ipairs(proc.onCloseHooks) do
            pcall(fn)
        end
        proc.onCloseHooks = {}
    end

    if proc.timers then
        for id in pairs(proc.timers) do
            pcall(realEvent.cancel, id)
        end
        proc.timers = {}
    end

    if proc.listeners then
        for _, entry in ipairs(proc.listeners) do
            pcall(realEvent.ignore, entry.name, entry.wrapped)
        end
        proc.listeners = {}
    end
end

local function runHooks(list)
    if not list then return end
    for _, fn in ipairs(list) do
        pcall(fn)
    end
end

local function killProcess(proc)
    if not proc then return end
    cleanupProcess(proc)
    for i, p in ipairs(processes) do
        if p == proc then
            table.remove(processes, i)
            break
        end
    end
    if activeProcess == proc then
        activeProcess = nil
    end
    overlayDirty = true
end

local function clearScreen()
    pcall(function()
        gpu.setBackground(_G.ngos.theme.bg)
        gpu.fill(1, 1, w, h, " ")
    end)
end

local function recordCrash(heading, msg, meta)
    local okLog = pcall(function()
        meta = meta or {}
        if not fs.exists(CRASH_LOG_DIR) then
            fs.makeDirectory(CRASH_LOG_DIR)
        end

        local list = {}
        if fs.exists(CRASH_LOG_PATH) then
            local rf = io.open(CRASH_LOG_PATH, "r")
            if rf then
                local raw = rf:read("*a")
                rf:close()
                local decoded = cfg.decode(raw)
                if type(decoded) == "table" then
                    list = decoded
                end
            end
        end

        local errText = tostring(msg or MSG_OOM):gsub("\r", "")
        if #errText > MAX_CRASH_MSG_LEN then
            errText = errText:sub(1, MAX_CRASH_MSG_LEN - 3) .. "..."
        end

        local okDate, timeStr = pcall(os.date, "%H:%M:%S")
        local okDay, dayStr = pcall(os.date, "%d/%m/%y")
        local totalMem = computer.totalMemory() or 0
        local freeMem = computer.freeMemory() or 0
        local entry = {
            id = ((list[1] and tonumber(list[1].id)) or 0) + 1,
            app = tostring(meta.app or "System"),
            path = meta.path and tostring(meta.path) or nil,
            kind = tostring(meta.kind or "crash"),
            title = tostring(heading or "Error"),
            error = errText,
            time = (okDate and type(timeStr) == "string") and timeStr or "??:??:??",
            day = (okDay and type(dayStr) == "string") and dayStr or "",
            uptime = math.floor(computer.uptime() or 0),
            ramFreeKB = math.floor(freeMem / 1024),
            ramTotalKB = math.floor(totalMem / 1024),
            osVer = tostring(_G.ngos.version or "Unknown"),
            count = 1
        }

        local latest = list[1]
        if type(latest) == "table" and
           latest.app == entry.app and
           latest.kind == entry.kind and
           latest.error == entry.error then
            latest.count = (tonumber(latest.count) or 1) + 1
            latest.time = entry.time
            latest.day = entry.day
            latest.uptime = entry.uptime
            latest.ramFreeKB = entry.ramFreeKB
            latest.ramTotalKB = entry.ramTotalKB
            latest.osVer = entry.osVer
        else
            table.insert(list, 1, entry)
            while #list > MAX_CRASH_LOGS do
                table.remove(list)
            end
        end

        local tmpPath = CRASH_LOG_PATH .. ".tmp"
        local wf = io.open(tmpPath, "w")
        if wf then
            wf:write(cfg.encode(list))
            wf:close()
            if fs.exists(CRASH_LOG_PATH) then
                fs.remove(CRASH_LOG_PATH)
            end
            if not fs.rename(tmpPath, CRASH_LOG_PATH) then
                fs.remove(tmpPath)
            end
        end
    end)
    return okLog
end

local function showCrashScreen(heading, err, meta)
    if inCrashScreen then return end
    inCrashScreen = true
    emergencyReserve = nil

    local okMsg, msg = pcall(tostring, err)
    if not okMsg or not msg or msg == "" then
        msg = MSG_OOM
    end

    local savedLog = recordCrash(heading, msg, meta)

    pcall(function()
        w, h = gpu.getResolution()
        local errBg = (_G.ngos.theme and _G.ngos.theme.err) or 0xCC0000
        local errFg = (_G.ngos.theme and _G.ngos.theme.white) or 0xFFFFFF
        gpu.setBackground(errBg)
        gpu.fill(1, 1, w, h, " ")
        gpu.setForeground(errFg)
        gpu.set(2, 2, tostring(heading or "Error"))

        local maxW = math.max(10, w - 4)
        local row = 4
        local pos = 1
        while pos <= #msg and row <= h - 3 do
            local chunk = msg:sub(pos, pos + maxW - 1)
            local nl = chunk:find("\n", 1, true)
            if nl then
                chunk = chunk:sub(1, nl - 1)
                pos = pos + nl
            else
                pos = pos + maxW
            end
            gpu.set(2, row, chunk)
            row = row + 1
        end

        if h >= 3 then
            local hint = savedLog
                and "Logged to crash log. Tap or press any key..."
                or "Tap screen or press any key to continue..."
            gpu.set(2, h - 1, hint)
        end
    end)

    local deadline = computer.uptime() + 3
    while computer.uptime() < deadline do
        local okPull, ev = pcall(computer.pullSignal, 0.25)
        if okPull and (ev == "touch" or ev == "key_down") then
            break
        end
    end

    inCrashScreen = false
end

local function makeAppEvent(proc)
    local proxy = {}

    local function wrap(fn)
        return function(...)
            if not proc.alive then return end
            local ok, err = pcall(fn, ...)
            if not ok and proc.alive then
                proc.bgError = err
                proc.alive = false
                pcall(computer.pushSignal, "ngos_bg_crash", proc.pid)
            end
        end
    end

    function proxy.timer(interval, fn, times)
        if not proc.alive or type(fn) ~= "function" then return nil end
        local remaining = (times == nil) and 1 or times
        local id
        local wrapped = function(...)
            if not proc.alive then
                if id then
                    proc.timers[id] = nil
                    pcall(realEvent.cancel, id)
                end
                return
            end
            if remaining ~= math.huge then
                remaining = remaining - 1
                if remaining <= 0 and id then
                    proc.timers[id] = nil
                end
            end
            local ok, err = pcall(fn, ...)
            if not ok and proc.alive then
                proc.bgError = err
                proc.alive = false
                pcall(computer.pushSignal, "ngos_bg_crash", proc.pid)
            end
        end
        id = realEvent.timer(interval, wrapped, times)
        if id then
            proc.timers[id] = true
        end
        return id
    end

    function proxy.cancel(id)
        if id ~= nil then
            proc.timers[id] = nil
        end
        return realEvent.cancel(id)
    end

    function proxy.listen(name, fn)
        if not proc.alive or type(fn) ~= "function" then return false end
        for _, entry in ipairs(proc.listeners) do
            if entry.name == name and entry.orig == fn then
                return false
            end
        end
        local wrapped = wrap(fn)
        local ok = realEvent.listen(name, wrapped)
        if ok then
            table.insert(proc.listeners, { name = name, orig = fn, wrapped = wrapped })
        end
        return ok
    end

    function proxy.ignore(name, fn)
        for i, entry in ipairs(proc.listeners) do
            if entry.name == name and entry.orig == fn then
                table.remove(proc.listeners, i)
                return realEvent.ignore(name, entry.wrapped)
            end
        end
        return realEvent.ignore(name, fn)
    end

    return setmetatable(proxy, {
        __index = function(_, k)
            return realEvent[k]
        end,
        __newindex = function(t, k, v)
            if k == "onError" then return end
            rawset(t, k, v)
        end
    })
end

local prevOnError = realEvent.onError
realEvent.onError = function(message)
    if inCrashScreen then return end
    pendingSysBgError = message
    pcall(computer.pushSignal, "ngos_sys_bg_crash")
end

local function formatRamText()
    local total = computer.totalMemory() or 0
    local free = computer.freeMemory() or 0
    if total <= 0 then
        return "RAM " .. tostring(math.floor(free / 1024)) .. "K free", 1
    end
    local usedKB = math.floor(math.max(0, total - free) / 1024)
    local totalKB = math.floor(total / 1024)
    local freeRatio = free / total
    return string.format("RAM %d/%dK", usedKB, totalKB), freeRatio
end

local recoverDesktop

local function refreshCurrent()
    clearScreen()
    if activeProcess then
        local ok, err = coroutine.resume(activeProcess.routine, "refresh")
        if not ok or coroutine.status(activeProcess.routine) == "dead" then
            if not ok then
                local appName = getAppName(activeProcess.path)
                local appPath = activeProcess.path
                killProcess(activeProcess)
                showCrashScreen("App Crashed (" .. appName .. ")", err, { kind = "crash", app = appName, path = appPath })
            else
                killProcess(activeProcess)
            end
            recoverDesktop()
            return
        end
    elseif desktopRoutine then
        coroutine.resume(desktopRoutine, "refresh")
    end
    overlayDirty = true
end

local function drawOverlay()
    local T = _G.ngos.theme

    if activeProcess then
        gpu.setBackground(T.warn)
        gpu.setForeground(T.black)
        gpu.set(w - 1, 1, "_")

        gpu.setBackground(T.err)
        gpu.setForeground(T.white)
        gpu.set(w, 1, "X")
    elseif #processes > 0 and not isTaskSwitcherOpen then
        gpu.setBackground(T.accent)
        gpu.setForeground(T.white)
        gpu.set(w, 1, "^")
    end

    if isTaskSwitcherOpen then
        local boxW = math.min(24, w)
        local boxH = #processes + 3
        local startX = math.max(1, math.floor((w - boxW) / 2))
        local startY = math.max(1, math.floor((h - boxH) / 2))

        gpu.setBackground(T.header)
        gpu.fill(startX, startY, boxW, boxH, " ")

        gpu.setBackground(T.accent)
        gpu.setForeground(T.bg)
        local title = " Running Apps"
        gpu.set(startX, startY, title .. string.rep(" ", math.max(0, boxW - #title - 1)))

        gpu.setBackground(T.err)
        gpu.setForeground(T.white)
        gpu.set(startX + boxW - 1, startY, "X")

        for i, proc in ipairs(processes) do
            local lineY = startY + i
            gpu.setBackground(T.header)
            gpu.setForeground(T.text)

            local name = getAppName(proc.path)
            if #name > boxW - 3 then name = name:sub(1, math.max(1, boxW - 3)) end
            gpu.set(startX + 1, lineY, name)

            gpu.setForeground(T.warn)
            gpu.set(startX + boxW - 2, lineY, "x")
        end

        local ramText, freeRatio = formatRamText()
        if #ramText > boxW - 2 then
            ramText = ramText:sub(1, math.max(1, boxW - 2))
        end
        gpu.setBackground(T.header)
        gpu.setForeground(freeRatio < 0.10 and T.err or (freeRatio < 0.25 and T.warn or T.gray))
        local ramY = startY + boxH - 1
        local ramX = startX + math.max(1, math.floor((boxW - #ramText) / 2))
        gpu.set(ramX, ramY, ramText)
    end
    overlayDirty = false
end

local function loadDesktop()
    local path = "/ngos/bin/desktop.lua"
    if not fs.exists(path) then
        return nil
    end

    local env = setmetatable({
        _G = _G
    }, {
        __index = _G
    })

    local fn, err = loadfile(path, "t", env)

    if not fn then
        gpu.set(1, math.min(20, h), "Load Error: " .. tostring(err))
        return nil
    end

    return coroutine.create(fn)
end

recoverDesktop = function()
    clearScreen()
    if not desktopRoutine or coroutine.status(desktopRoutine) == "dead" then
        desktopRoutine = loadDesktop()
        if desktopRoutine then
            local ok, err = coroutine.resume(desktopRoutine)
            if not ok then
                showCrashScreen("Desktop Error", err, { kind = "desktop", app = "Desktop", path = "/ngos/bin/desktop.lua" })
            end
        end
    else
        local ok, err = coroutine.resume(desktopRoutine, "refresh")
        if not ok then
            showCrashScreen("Desktop Error", err, { kind = "desktop", app = "Desktop", path = "/ngos/bin/desktop.lua" })
            desktopRoutine = loadDesktop()
            if desktopRoutine then
                coroutine.resume(desktopRoutine)
            end
        end
    end
    overlayDirty = true
    restoreReserve()
end

local function launchApp(path)
    local myPid = pidCounter
    pidCounter = pidCounter + 1

    local proc = {
        pid = myPid,
        routine = nil,
        path = path,
        alive = true,
        cleaned = false,
        timers = {},
        listeners = {},
        onCloseHooks = {},
        onBgHooks = {},
        onFgHooks = {},
        bgError = nil
    }

    local eventProxy = makeAppEvent(proc)
    local appRequire = function(mod)
        if mod == "event" then
            return eventProxy
        end
        return require(mod)
    end

    local appNgos = setmetatable({
        onClose = function(fn)
            if type(fn) == "function" then
                table.insert(proc.onCloseHooks, fn)
            end
        end,
        onBackground = function(fn)
            if type(fn) == "function" then
                table.insert(proc.onBgHooks, fn)
            end
        end,
        onForeground = function(fn)
            if type(fn) == "function" then
                table.insert(proc.onFgHooks, fn)
            end
        end
    }, {
        __index = _G.ngos,
        __newindex = _G.ngos
    })

    local env = setmetatable({
        _G = _G,
        require = appRequire,
        os = os,
        io = io,
        table = table,
        math = math,
        string = string,
        component = component,
        computer = computer,
        ngos = appNgos
    }, {
        __index = _G
    })

    local fn, err = loadfile(path, "t", env)

    if not fn then
        cleanupProcess(proc)
        return nil, err
    end

    proc.routine = coroutine.create(fn)
    table.insert(processes, proc)
    return proc
end

desktopRoutine = loadDesktop()
clearScreen()

if desktopRoutine then
    local ok, err = coroutine.resume(desktopRoutine)
    if not ok then
        showCrashScreen("Desktop Error", err, { kind = "desktop", app = "Desktop", path = "/ngos/bin/desktop.lua" })
    end
end

local function stepKernel()
    -- OpenComputers strips collectgarbage() and runs GC automatically every ~10 yields.
    -- Require LOW_MEM_CONFIRM_TICKS consecutive low readings before killing an app so
    -- uncollected garbage has a chance to sweep first.
    local freeMem = computer.freeMemory()
    if freeMem and freeMem < LOW_MEM_THRESHOLD then
        lowMemTicks = lowMemTicks + 1
        if lowMemTicks >= LOW_MEM_CONFIRM_TICKS then
            lowMemTicks = 0
            local culprit = activeProcess or processes[#processes]
            if culprit then
                local appName = getAppName(culprit.path)
                local appPath = culprit.path
                killProcess(culprit)
                showCrashScreen(MSG_LOW_MEM, appName .. " exceeded available memory.", { kind = "low_mem", app = appName, path = appPath })
                if activeProcess then
                    refreshCurrent()
                else
                    recoverDesktop()
                end
                restoreReserve()
                return
            end
        end
    else
        lowMemTicks = 0
    end

    if overlayDirty then
        drawOverlay()
    end

    local timeout = (activeProcess or lowMemTicks > 0) and 0.05 or 1.0
    if realEvent.nextTimeout then
        local nextT = realEvent.nextTimeout() - computer.uptime()
        if nextT < 0 then nextT = 0 end
        if nextT < timeout then timeout = nextT end
    end
    local eventData = { computer.pullSignal(timeout) }
    local ev = eventData[1]
    local handled = false

    if ev == "ngos_bg_crash" then
        local proc = findProcessByPid(eventData[2])
        if proc then
            local appName = getAppName(proc.path)
            local appPath = proc.path
            local err = proc.bgError or "Background callback error"
            killProcess(proc)
            showCrashScreen("App Crashed (" .. appName .. ")", err, { kind = "bg_crash", app = appName, path = appPath })
            if activeProcess then
                refreshCurrent()
            else
                recoverDesktop()
            end
            restoreReserve()
        end
        handled = true

    elseif ev == "ngos_sys_bg_crash" then
        local err = pendingSysBgError or "System callback error"
        pendingSysBgError = nil
        if activeProcess then
            local appName = getAppName(activeProcess.path)
            local appPath = activeProcess.path
            killProcess(activeProcess)
            showCrashScreen("Background Error (" .. appName .. ")", err, { kind = "sys_bg", app = appName, path = appPath })
        else
            showCrashScreen("Background Error", err, { kind = "sys_bg", app = "System" })
        end
        if activeProcess then
            refreshCurrent()
        else
            recoverDesktop()
        end
        restoreReserve()
        handled = true

    elseif ev == "screen_resized" then
        w, h = gpu.getResolution()
        overlayDirty = true

    elseif ev == "touch" then
        local x, y = eventData[3], eventData[4]

        if isTaskSwitcherOpen then
            local boxW = math.min(24, w)
            local boxH = #processes + 3
            local startX = math.max(1, math.floor((w - boxW) / 2))
            local startY = math.max(1, math.floor((h - boxH) / 2))

            if x >= startX and x <= startX + boxW - 1 and y >= startY and y <= startY + boxH - 1 then
                if y == startY and x >= startX + boxW - 1 then
                    isTaskSwitcherOpen = false
                    refreshCurrent()
                else
                    local row = y - startY
                    if row > 0 and row <= #processes then
                        local proc = processes[row]
                        if x >= startX + boxW - 2 then
                            killProcess(proc)
                            if #processes == 0 then
                                isTaskSwitcherOpen = false
                            end
                            refreshCurrent()
                        else
                            isTaskSwitcherOpen = false
                            if activeProcess and activeProcess ~= proc then
                                runHooks(activeProcess.onBgHooks)
                            end
                            activeProcess = proc
                            runHooks(proc.onFgHooks)
                            refreshCurrent()
                        end
                    end
                end
                handled = true
            else
                isTaskSwitcherOpen = false
                refreshCurrent()
                handled = true
            end

        elseif y == 1 then
            if x == w and activeProcess then
                killProcess(activeProcess)
                recoverDesktop()
                handled = true

            elseif x == w - 1 and activeProcess then
                local prev = activeProcess
                activeProcess = nil
                runHooks(prev.onBgHooks)
                recoverDesktop()
                handled = true

            elseif x == w and not activeProcess and #processes > 0 then
                isTaskSwitcherOpen = true
                overlayDirty = true
                handled = true
            end
        end

    elseif ev == "ngos_launch" then
        isTaskSwitcherOpen = false
        local proc, launchErr = launchApp(eventData[2])
        if proc then
            if activeProcess and activeProcess ~= proc then
                runHooks(activeProcess.onBgHooks)
            end
            activeProcess = proc
            clearScreen()

            local ok, err = coroutine.resume(activeProcess.routine)
            if not ok then
                local appName = getAppName(activeProcess.path)
                local appPath = activeProcess.path
                killProcess(activeProcess)
                showCrashScreen("Launch Error (" .. appName .. ")", err, { kind = "launch", app = appName, path = appPath })
                recoverDesktop()
            end
            overlayDirty = true
        elseif launchErr then
            local appPath = eventData[2]
            showCrashScreen("Load Error", launchErr, { kind = "load", app = getAppName(appPath), path = appPath })
            recoverDesktop()
        end
        handled = true
    end

    if not handled and (activeProcess or ev ~= nil) then
        if activeProcess then
            local ok, err = coroutine.resume(activeProcess.routine, table.unpack(eventData))

            if not ok or coroutine.status(activeProcess.routine) == "dead" then
                if not ok then
                    local appName = getAppName(activeProcess.path)
                    local appPath = activeProcess.path
                    killProcess(activeProcess)
                    showCrashScreen("App Crashed (" .. appName .. ")", err, { kind = "crash", app = appName, path = appPath })
                else
                    killProcess(activeProcess)
                end
                recoverDesktop()
            else
                overlayDirty = true
            end
        else
            if desktopRoutine then
                local ok, err = coroutine.resume(desktopRoutine, table.unpack(eventData))
                if not ok then
                    showCrashScreen("Desktop Error", err, { kind = "desktop", app = "Desktop", path = "/ngos/bin/desktop.lua" })
                    recoverDesktop()
                end
                overlayDirty = true
            end
        end
    end
end

while true do
    local ok, err = pcall(stepKernel)
    if not ok then
        emergencyReserve = nil
        local meta = { kind = "kernel", app = "Kernel" }
        if activeProcess then
            meta.path = activeProcess.path
            meta.app = getAppName(activeProcess.path)
            killProcess(activeProcess)
        end
        showCrashScreen("Kernel Error", err, meta)
        pcall(recoverDesktop)
    end
end