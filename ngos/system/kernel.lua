_G.unpack = _G.unpack or table.unpack

package.path = package.path .. ";/?.lua;/ngos/system/?.lua;/ngos/lib/?.lua"

local computer = require("computer")
local component = require("component")
local fs = require("filesystem")
local serialization = require("serialization")

local gpu = component.gpu
local w, h = gpu.getResolution()

_G.ngos = {}

local function loadOSVersion()
    if fs.exists("/etc/os.info") then
        local f = io.open("/etc/os.info", "r")
        if f then
            local content = f:read("*a")
            f:close()
            local ok, data = pcall(serialization.unserialize, content)
            if ok and type(data) == "table" and data.version then
                return tostring(data.version)
            end
        end
    end
    return "Dev Build"
end

_G.ngos.version = loadOSVersion()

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

local function getAppName(path)
    local parts = {}
    for part in path:gmatch("[^/]+") do
        table.insert(parts, part)
    end

    local fileName = parts[#parts] or "Unknown"

    if fileName == "app.lua" and #parts >= 2 then
        return parts[#parts - 1]
    end

    return fileName:gsub("%.lua$", "")
end

local function killProcess(proc)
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
    gpu.setBackground(_G.ngos.theme.bg)
    gpu.fill(1, 1, w, h, " ")
end

local function refreshCurrent()
    clearScreen()
    if activeProcess then
        coroutine.resume(activeProcess.routine, "refresh")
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
        local boxH = #processes + 2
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

local function launchApp(path)
    local myPid = pidCounter
    pidCounter = pidCounter + 1

    local env = setmetatable({
        _G = _G,
        require = require,
        os = os,
        io = io,
        table = table,
        math = math,
        string = string,
        component = component,
        computer = computer,
        ngos = _G.ngos
    }, {
        __index = _G
    })

    local fn, err = loadfile(path, "t", env)

    if not fn then
        return nil, err
    end

    local proc = {
        pid = myPid,
        routine = coroutine.create(fn),
        path = path
    }
    table.insert(processes, proc)
    return proc
end

desktopRoutine = loadDesktop()

clearScreen()

if desktopRoutine then
    local ok, err = coroutine.resume(desktopRoutine)
    if not ok then
        gpu.set(1, 1, "Desktop Error: " .. tostring(err))
    end
end

while true do
    if overlayDirty then
        drawOverlay()
    end

    local timeout = activeProcess and 0.05 or 1.0
    local eventData = { computer.pullSignal(timeout) }
    local ev = eventData[1]
    local handled = false

    if ev == "screen_resized" then
        w, h = gpu.getResolution()
        overlayDirty = true
    elseif ev == "touch" then
        local x, y = eventData[3], eventData[4]

        if isTaskSwitcherOpen then
            local boxW = math.min(24, w)
            local boxH = #processes + 2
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
                            activeProcess = proc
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
                clearScreen()
                if desktopRoutine then
                    coroutine.resume(desktopRoutine, "refresh")
                end
                overlayDirty = true
                handled = true

            elseif x == w - 1 and activeProcess then
                activeProcess = nil
                clearScreen()
                if desktopRoutine then
                    coroutine.resume(desktopRoutine, "refresh")
                end
                overlayDirty = true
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
            activeProcess = proc
            clearScreen()

            local ok, err = coroutine.resume(activeProcess.routine)
            if not ok then
                gpu.setBackground(_G.ngos.theme.err)
                gpu.fill(1, 1, w, h, " ")
                gpu.setForeground(_G.ngos.theme.white)
                gpu.set(1, 1, "Launch Error: " .. tostring(err))
                os.sleep(3)
                killProcess(activeProcess)
                clearScreen()
                if desktopRoutine then
                    coroutine.resume(desktopRoutine, "refresh")
                end
            end
            overlayDirty = true
        elseif launchErr then
            gpu.setBackground(_G.ngos.theme.err)
            gpu.fill(1, 1, w, h, " ")
            gpu.setForeground(_G.ngos.theme.white)
            gpu.set(1, 1, "Load Error: " .. tostring(launchErr))
            os.sleep(2)
            clearScreen()
            if desktopRoutine then
                coroutine.resume(desktopRoutine, "refresh")
            end
            overlayDirty = true
        end
        handled = true
    end

    if not handled and (activeProcess or ev ~= nil) then
        if activeProcess then
            local ok, err = coroutine.resume(activeProcess.routine, table.unpack(eventData))

            if not ok or coroutine.status(activeProcess.routine) == "dead" then
                if not ok then
                    gpu.setBackground(themeLib.colors.err)
                    gpu.fill(1, 1, w, h, " ")
                    gpu.setForeground(themeLib.colors.white)
                    gpu.set(1, 1, "App Crashed: " .. tostring(err))
                    os.sleep(3)
                end
                killProcess(activeProcess)
                clearScreen()
                if desktopRoutine then
                    coroutine.resume(desktopRoutine, "refresh")
                end
            end
            overlayDirty = true
        else
            if desktopRoutine then
                local ok, err = coroutine.resume(desktopRoutine, table.unpack(eventData))
                if not ok then
                    gpu.set(1, 1, "Desktop Error: " .. tostring(err))
                end
                overlayDirty = true
            end
        end
    end
end