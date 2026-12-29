local component = require("component")
local computer = require("computer")
local fs = require("filesystem")

local gpu = component.gpu
local w, h = gpu.getResolution()

local sec = dofile("/ngos/system/security.lua")
local themeLib = _G.ngos.themeLib

local currentStyle = themeLib.currentName or "dark"
local currentQuality = themeLib.currentQuality or "low"
local fastBootMsg = nil
local fastBootMsgErr = false

local hitboxes = {}
local draw

local function getBootMode()
    local f = io.open("/init.lua", "rb")
    if not f then return "stock" end
    local head = f:read(32) or ""
    f:close()
    if head:sub(1, 17) == "-- NgOS Fast Boot" then return "fastboot" end
    if head:sub(1, 18) == "-- NgOS Init Guard" then return "guard" end
    return "stock"
end

local function runInitGuard(cmd)
    if not fs.exists("/ngos/bin/init_guard.lua") then
        fastBootMsg = "init_guard.lua missing!"
        fastBootMsgErr = true
        return
    end
    local fn, err = loadfile("/ngos/bin/init_guard.lua")
    if not fn then
        fastBootMsg = "Load error: " .. tostring(err)
        fastBootMsgErr = true
        return
    end
    local ok, res, msg = pcall(fn, cmd, "quiet")
    if not ok then
        fastBootMsg = tostring(res)
        fastBootMsgErr = true
    elseif not res then
        fastBootMsg = tostring(msg or "Failed")
        fastBootMsgErr = true
    else
        fastBootMsg = tostring(msg or "Updated! Reboot to apply.")
        fastBootMsgErr = false
    end
end

local function changeTheme(newStyle, newQuality)
    themeLib.save(newStyle, newQuality)
    currentStyle = themeLib.currentName
    currentQuality = themeLib.currentQuality
    draw()
end

local function drawButton(x, y, text, isSelected, onClick, overrideBg)
    local T = _G.ngos.theme
    local bg = overrideBg or (isSelected and T.accent or T.header)
    local fg = isSelected and T.bg or T.text

    gpu.setBackground(bg)
    gpu.setForeground(fg)
    local btnText = " " .. text .. " "
    gpu.set(x, y, btnText)

    table.insert(hitboxes, {
        x1 = x, x2 = x + #btnText - 1,
        y1 = y, y2 = y,
        action = onClick
    })
    return x + #btnText + 1
end

draw = function()
    w, h = gpu.getResolution()
    hitboxes = {}
    local T = _G.ngos.theme

    gpu.setBackground(T.bg)
    gpu.fill(1, 1, w, h, " ")

    gpu.setBackground(T.bg)
    gpu.setForeground(T.accent)
    gpu.set(2, 1, "System Settings")

    gpu.setForeground(T.text)
    gpu.set(3, 3, "1. System Updates")
    drawButton(4, 4, "Check for Updates", false, function()
        if fs.exists("/ngos/bin/updater.lua") then
            dofile("/ngos/bin/updater.lua")
            draw()
        else
            gpu.setBackground(T.warn)
            gpu.setForeground(T.black)
            gpu.set(25, 4, " Updater not installed! ")
            os.sleep(1.5)
            draw()
        end
    end)

    local secStatus = sec.isEnabled() and "Enabled" or "Disabled"
    gpu.setBackground(T.bg)
    gpu.setForeground(T.text)
    gpu.set(3, 6, "2. Secure Boot (Status: " .. secStatus .. ")")

    local secText = sec.isEnabled() and "Disable Protection" or "Enable Protection"
    drawButton(4, 7, secText, false, function()
        if sec.isEnabled() then
            sec.disableProtection()
        else
            sec.enableProtection()
        end
        draw()
    end)

    local depth = gpu.maxDepth()
    local tierStr = (depth >= 8) and "Tier 3 (24-bit)" or (depth == 4 and "Tier 2 (16-color)" or "Tier 1 (B&W)")

    gpu.setBackground(T.bg)
    gpu.setForeground(T.text)
    gpu.set(3, 9, "3. Theme & Display [Hardware: " .. tierStr .. "]")

    gpu.set(4, 10, "Style:")
    local nx = 11
    nx = drawButton(nx, 10, "Dark", currentStyle == "dark", function() changeTheme("dark", currentQuality) end)
    nx = drawButton(nx, 10, "Light", currentStyle == "light", function() changeTheme("light", currentQuality) end)
    drawButton(nx, 10, "Hacker", currentStyle == "hacker", function() changeTheme("hacker", currentQuality) end)

    gpu.setBackground(T.bg)
    gpu.setForeground(T.text)
    gpu.set(4, 12, "Quality:")
    nx = drawButton(13, 12, "Low (16-color)", currentQuality == "low", function() changeTheme(currentStyle, "low") end)

    if depth >= 8 then
        drawButton(nx, 12, "High (24-bit)", currentQuality == "high", function() changeTheme(currentStyle, "high") end)
    else
        gpu.setBackground(T.bg)
        gpu.setForeground(T.gray)
        gpu.set(nx, 12, "[High (Requires T3 Screen)]")
    end

    local bootMode = getBootMode()
    local bootLabel = (bootMode == "fastboot") and "Enabled" or ((bootMode == "guard") and "Guard Only" or "Disabled")
    gpu.setBackground(T.bg)
    gpu.setForeground(T.text)
    gpu.set(3, 14, "4. Fast Boot (Status: " .. bootLabel .. ")")

    local compact = (w < 56)
    local bx = 4
    if bootMode == "fastboot" then
        bx = drawButton(bx, 15, compact and "Update" or "Update Fast Boot", true, function()
            runInitGuard("fastboot")
            draw()
        end)
        bx = drawButton(bx, 15, compact and "Disable" or "Disable Fast Boot", false, function()
            runInitGuard("uninstall")
            draw()
        end)
    else
        bx = drawButton(bx, 15, compact and "Enable" or "Enable Fast Boot", false, function()
            runInitGuard("fastboot")
            draw()
        end)
        if bootMode == "guard" then
            bx = drawButton(bx, 15, compact and "Restore" or "Restore Stock", false, function()
                runInitGuard("uninstall")
                draw()
            end)
        end
    end

    if fastBootMsg then
        gpu.setBackground(T.bg)
        gpu.setForeground(fastBootMsgErr and T.err or T.accent)
        local msgY = (h >= 16) and 16 or 14
        local msgX = (h >= 16) and 4 or math.max(35, w - #fastBootMsg + 1)
        if msgX <= w and msgY <= h then
            gpu.set(msgX, msgY, fastBootMsg:sub(1, math.max(1, w - msgX + 1)))
        end
    end

    local rebootLabel = compact and "Reboot" or "Reboot PC"
    local rebootW = #rebootLabel + 2
    local rebootX = (h >= 18) and 3 or math.max(bx, w - rebootW)
    local rebootY = (h >= 18) and 18 or 15
    drawButton(rebootX, rebootY, rebootLabel, false, function()
        gpu.setBackground(0x000000)
        gpu.fill(1, 1, w, h, " ")
        computer.shutdown(true)
    end, T.err)
end

draw()

while true do
    local eventData = { coroutine.yield() }
    local ev = eventData[1]

    if ev == "touch" then
        local x, y = eventData[3], eventData[4]

        for _, box in ipairs(hitboxes) do
            if x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2 then
                gpu.setBackground(_G.ngos.theme.warn)
                gpu.setForeground(_G.ngos.theme.black)
                gpu.set(box.x1, box.y1, string.rep(" ", box.x2 - box.x1 + 1))
                os.sleep(0.1)

                box.action()
                break
            end
        end
    elseif ev == "refresh" or ev == "screen_resized" then
        draw()
    end
end
