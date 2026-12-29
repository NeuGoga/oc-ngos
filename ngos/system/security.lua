local fs = require("filesystem")
local okCfg, cfgLib = pcall(require, "cfg")
if not okCfg then cfgLib = dofile("/ngos/lib/cfg.lua") end
local computer = require("computer")
local component = require("component")

local gpu = component.gpu

local okSha, sha256 = pcall(require, "sha256")
if not okSha then
    sha256 = dofile("/ngos/lib/sha256.lua")
end

local CONFIG_FILE = "/etc/security.cfg"
local SIGNATURES_FILE = "/etc/signatures.tbl"

local security = {}

local function safeUnserialize(str)
    if type(str) ~= "string" or str == "" then return nil end
    local ok, data = pcall(cfgLib.decode, str)
    if ok and type(data) == "table" then return data end
    return nil
end

local function loadConfig()
    if fs.exists(CONFIG_FILE) then
        local f = io.open(CONFIG_FILE, "r")
        if f then
            local raw = f:read("*a")
            f:close()
            local data = safeUnserialize(raw)
            if data then return data end
        end
    end
    return { enabled = false, hash = nil, salt = nil }
end

local function saveConfig(data)
    local f = io.open(CONFIG_FILE, "w")
    if not f then return false end
    f:write(cfgLib.encode(data))
    f:close()
    return true
end

local function generateSalt()
    local seed = math.floor((os.time() or 0) + (computer.uptime() or 0) * 1000 + (computer.freeMemory() or 0))
    math.randomseed(seed)
    local chars = "0123456789abcdef"
    local out = {}
    for i = 1, 16 do
        local idx = math.random(1, #chars)
        out[i] = chars:sub(idx, idx)
    end
    return table.concat(out)
end

local function hashPassword(password, salt)
    if salt and salt ~= "" then
        return sha256.hex(salt .. ":" .. password)
    end
    return sha256.hex(password)
end

local function verifyPassword(cfg, input)
    if not cfg or not cfg.hash then return false end
    if hashPassword(input, cfg.salt) == cfg.hash then
        -- Upgrade legacy unsalted hash transparently on valid password
        if not cfg.salt or cfg.salt == "" then
            cfg.salt = generateSalt()
            cfg.hash = hashPassword(input, cfg.salt)
            saveConfig(cfg)
        end
        return true
    end
    return false
end

local function drawBox(title, message, isError)
    gpu.setBackground(0x000000)
    local w, h = gpu.getResolution()
    gpu.fill(1, 1, w, h, " ")

    local bx, by = math.floor(w / 4), math.floor(h / 3)
    local bw, bh = math.max(24, math.floor(w / 2)), 6

    local boxColor = isError and 0xFF0000 or 0x00FFFF

    gpu.setBackground(boxColor)
    gpu.fill(bx, by, bw, bh, " ")

    gpu.setBackground(0x000000)
    gpu.fill(bx + 1, by + 1, bw - 2, bh - 2, " ")

    gpu.setForeground(boxColor)
    gpu.set(bx + 2, by, " " .. title .. " ")

    gpu.setForeground(0xFFFFFF)
    gpu.set(bx + 2, by + 2, message)

    return bx + 2, by + 4
end

local function readPassword(x, y)
    local input = ""
    while true do
        gpu.setBackground(0x000000)
        gpu.setForeground(0xFFFFFF)
        gpu.set(x, y, string.rep("*", #input) .. "  ")

        local evData = { computer.pullSignal() }
        if evData[1] == "key_down" then
            local char = evData[3]
            local code = evData[4]

            if code == 28 then
                return input
            elseif code == 14 then
                if #input > 0 then
                    input = input:sub(1, -2)
                end
            elseif type(char) == "number" and char >= 32 and char <= 126 then
                if #input < 20 then
                    input = input .. string.char(char)
                end
            end
        end
    end
end

function security.isEnabled()
    local cfg = loadConfig()
    return cfg.enabled == true
end

local function waitForContinue()
    while true do
        local ev, _, _, code = computer.pullSignal()
        if ev == "touch" or (ev == "key_down" and (code == 28 or code == 57)) then
            return
        end
    end
end

function security.checkIntegrity()
    gpu.setBackground(0x000000)
    local w, h = gpu.getResolution()
    gpu.fill(1, 1, w, h, " ")

    local row = 1
    local function nextRow()
        if row >= h then
            gpu.copy(1, 2, w, h - 1, 0, -1)
            gpu.fill(1, h, w, 1, " ")
            row = h
        else
            row = row + 1
        end
    end
    local function writeLine(text, color)
        gpu.setForeground(color or 0xFFFFFF)
        gpu.set(1, row, tostring(text))
        nextRow()
    end

    writeLine("NgOS Boot Guard", 0xFFFFFF)
    writeLine("Verifying System Files...", 0xFFFFFF)

    if not fs.exists(SIGNATURES_FILE) then
        writeLine("Warning: " .. SIGNATURES_FILE .. " is missing.", 0xFFAA00)
        writeLine("Press Enter or tap to continue anyway...", 0xFFFFFF)
        waitForContinue()
        return false
    end

    local fSig = io.open(SIGNATURES_FILE, "r")
    local sigRaw = fSig and fSig:read("*a") or nil
    if fSig then fSig:close() end

    local signatures = safeUnserialize(sigRaw)
    if not signatures then
        writeLine("Error: Invalid " .. SIGNATURES_FILE, 0xFF0000)
        writeLine("Press Enter or tap to continue anyway...", 0xFFFFFF)
        waitForContinue()
        return false
    end

    local errors = 0

    for path, expectedHash in pairs(signatures) do
        local label = " " .. fs.name(path) .. " "
        local status, color = "[OK]", 0x00FF00

        if not fs.exists(path) then
            status, color = "[MISSING]", 0xFF0000
            errors = errors + 1
        else
            local f = io.open(path, "rb")
            local content = f and f:read("*a") or nil
            if f then f:close() end

            if not content then
                status, color = "[READ ERROR]", 0xFF0000
                errors = errors + 1
            else
                local cleanContent = content:gsub("\r", ""):gsub("%s+$", "")
                local actualHash = sha256.hex(cleanContent)
                if actualHash ~= expectedHash then
                    status, color = "[MODIFIED/MISMATCH]", 0xFF0000
                    errors = errors + 1
                end
            end
        end

        gpu.setForeground(0xFFFFFF)
        gpu.set(1, row, label)
        gpu.setForeground(color)
        gpu.set(1 + #label, row, status)
        nextRow()
    end

    if errors > 0 then
        nextRow()
        writeLine(errors .. " integrity violation(s) found.", 0xFF0000)
        writeLine("System may be compromised.", 0xFF0000)
        writeLine("Press Enter or tap to continue anyway...", 0xFFFFFF)
        waitForContinue()
        return false
    end

    os.sleep(0.5)
    return true
end

function security.bootLogin()
    local cfg = loadConfig()
    if not cfg.enabled or not cfg.hash then return true end

    local fails = 0
    while true do
        local ix, iy = drawBox("Protected Boot", "Enter Password:", false)

        local input = readPassword(ix, iy)

        if verifyPassword(cfg, input) then
            return true
        else
            fails = fails + 1
            local delay = (fails >= 3) and math.min(30, (fails - 2) * 5) or 1
            local msg = (fails >= 3) and ("Incorrect. Wait " .. delay .. "s...") or "Incorrect Password."
            drawBox("Access Denied", msg, true)
            os.sleep(delay)
        end
    end
end

function security.enableProtection()
    local cfg = loadConfig()

    while true do
        local ix, iy = drawBox("Security Setup", "Create Password:", false)
        local p1 = readPassword(ix, iy)

        local ix2, iy2 = drawBox("Security Setup", "Confirm Password:", false)
        local p2 = readPassword(ix2, iy2)

        if p1 == p2 and #p1 > 0 then
            cfg.salt = generateSalt()
            cfg.hash = hashPassword(p1, cfg.salt)
            cfg.enabled = true
            saveConfig(cfg)
            drawBox("Success", "Protection Enabled.", false)
            os.sleep(1)
            return true
        else
            drawBox("Error", "Passwords did not match.", true)
            os.sleep(1)
        end
    end
end

function security.disableProtection()
    local cfg = loadConfig()
    if not cfg.enabled then return true end

    local attempts = 0
    while attempts < 3 do
        local ix, iy = drawBox("Security Check", "Enter current password:", false)
        local input = readPassword(ix, iy)

        if verifyPassword(cfg, input) then
            cfg.enabled = false
            cfg.hash = nil
            cfg.salt = nil
            saveConfig(cfg)
            drawBox("Success", "Protection Disabled.", false)
            os.sleep(1)
            return true
        else
            drawBox("Error", "Incorrect Password.", true)
            os.sleep(1)
            attempts = attempts + 1
        end
    end
    return false
end

return security