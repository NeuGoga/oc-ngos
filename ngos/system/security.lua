local fs = require("filesystem")
local serialization = require("serialization")
local computer = require("computer")
local component = require("component")
local term = require("term")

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
    local ok, data = pcall(serialization.unserialize, str)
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
    f:write(serialization.serialize(data))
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

function security.checkIntegrity()
    gpu.setBackground(0x000000)
    local w, h = gpu.getResolution()
    gpu.fill(1, 1, w, h, " ")
    term.setCursor(1, 1)

    gpu.setForeground(0xFFFFFF)
    print("NgOS Boot Guard")
    print("Verifying System Files...")

    if not fs.exists(SIGNATURES_FILE) then
        gpu.setForeground(0xFFAA00)
        print("Warning: " .. SIGNATURES_FILE .. " is missing.")
        io.write("Press Enter to continue anyway... ")
        io.read()
        return false
    end

    local fSig = io.open(SIGNATURES_FILE, "r")
    local sigRaw = fSig and fSig:read("*a") or nil
    if fSig then fSig:close() end

    local signatures = safeUnserialize(sigRaw)
    if not signatures then
        gpu.setForeground(0xFF0000)
        print("Error: Invalid " .. SIGNATURES_FILE)
        io.write("Press Enter to continue anyway... ")
        io.read()
        return false
    end

    local errors = 0

    for path, expectedHash in pairs(signatures) do
        io.write(" " .. fs.name(path) .. " ")

        if not fs.exists(path) then
            gpu.setForeground(0xFF0000)
            print("[MISSING]")
            errors = errors + 1
        else
            local f = io.open(path, "rb")
            local content = f and f:read("*a") or nil
            if f then f:close() end

            if not content then
                gpu.setForeground(0xFF0000)
                print("[READ ERROR]")
                errors = errors + 1
            else
                local cleanContent = content:gsub("\r", ""):gsub("%s+$", "")
                local actualHash = sha256.hex(cleanContent)
                if actualHash == expectedHash then
                    gpu.setForeground(0x00FF00)
                    print("[OK]")
                else
                    gpu.setForeground(0xFF0000)
                    print("[MODIFIED/MISMATCH]")
                    errors = errors + 1
                end
            end
        end
        gpu.setForeground(0xFFFFFF)
    end

    if errors > 0 then
        print("\n" .. errors .. " integrity violation(s) found.")
        print("System may be compromised.")
        io.write("Press Enter to continue anyway... ")
        io.read()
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
        term.setCursor(ix, iy)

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
        term.setCursor(ix, iy)
        local p1 = readPassword(ix, iy)

        local ix2, iy2 = drawBox("Security Setup", "Confirm Password:", false)
        term.setCursor(ix2, iy2)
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
        term.setCursor(ix, iy)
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