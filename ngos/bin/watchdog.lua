-- NgOS Kernel Watchdog
-- Optional supervisor that restarts NgOS or shows a full-screen blue screen
-- if /ngos/system/kernel.lua ever exits with an error.
local component = require("component")
local computer = require("computer")
local gpu = component.gpu

local KERNEL_PATH = "/ngos/system/kernel.lua"

local function drawBlueScreen(errText)
    local ok, w, h = pcall(gpu.getResolution)
    if not ok or not w or not h then return end

    local depth = 1
    pcall(function() depth = gpu.maxDepth() end)
    local bg = (depth >= 4) and 0x0000AA or 0x000000
    local fg = 0xFFFFFF

    pcall(function()
        gpu.setBackground(bg)
        gpu.setForeground(fg)
        gpu.fill(1, 1, w, h, " ")
        gpu.set(2, 2, "NgOS - FATAL SYSTEM ERROR")
        gpu.set(2, 3, string.rep("-", math.max(1, w - 4)))

        local msg = tostring(errText or "Unknown error")
        local maxW = math.max(10, w - 4)
        local row = 5
        local pos = 1
        while pos <= #msg and row <= h - 4 do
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

        gpu.set(2, math.max(row + 1, h - 2), "[R] Restart NgOS   [B] Reboot PC   [S] OpenOS Shell")
    end)
end

local function waitChoice()
    while true do
        local ok, ev, _, char, code = pcall(computer.pullSignal, 0.5)
        if ok and ev == "key_down" then
            local ch = (type(char) == "number" and char > 0) and string.lower(string.char(char)) or ""
            if ch == "r" or code == 19 then return "restart" end
            if ch == "b" or code == 48 then return "reboot" end
            if ch == "s" or code == 31 then return "shell" end
        elseif ok and ev == "touch" then
            return "restart"
        end
    end
end

while true do
    local ok, err = xpcall(function()
        dofile(KERNEL_PATH)
    end, function(msg)
        if debug and debug.traceback then
            return debug.traceback(tostring(msg), 2)
        end
        return tostring(msg)
    end)

    if ok then
        -- Kernel exited cleanly
        return
    end

    drawBlueScreen(err)
    local choice = waitChoice()
    if choice == "reboot" then
        computer.shutdown(true)
        return
    elseif choice == "shell" then
        pcall(function()
            gpu.setBackground(0x000000)
            gpu.setForeground(0xFFFFFF)
            local w, h = gpu.getResolution()
            gpu.fill(1, 1, w, h, " ")
        end)
        return
    end
    -- "restart" loops and launches kernel.lua again
end