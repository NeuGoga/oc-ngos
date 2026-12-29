local component = require("component")
local fs = require("filesystem")
local okCfg, cfg = pcall(require, "cfg")
if not okCfg then cfg = dofile("/ngos/lib/cfg.lua") end

local gpu = component.gpu
local w, h = gpu.getResolution()

local okSha, sha256 = pcall(require, "sha256")
if not okSha then
    sha256 = dofile("/ngos/lib/sha256.lua")
end

local DIGEST_FILE = "/etc/system.digest"

local criticalFiles = {
    "/home/.shrc",
    "/ngos/system/boot.lua",
    "/ngos/system/kernel.lua",
    "/ngos/system/security.lua",
    "/ngos/system/theme.lua",
    "/ngos/bin/desktop.lua",
    "/ngos/bin/store.lua",
    "/ngos/bin/settings.lua",
    "/ngos/bin/updater.lua",
    "/ngos/bin/gen_digest.lua",
    "/ngos/lib/sha256.lua",
    "/ngos/lib/http.lua",
    "/ngos/lib/event.lua",
    "/ngos/lib/cfg.lua",
    "/ngos/bin/watchdog.lua",
    "/ngos/bin/init_guard.lua"
}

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

gpu.setBackground(0x000000)
gpu.fill(1, 1, w, h, " ")
writeLine("NgOS Security Manager", 0xFFFFFF)
writeLine("Generating System Digest...", 0xFFFFFF)
writeLine("============================", 0xFFFFFF)

local digest = {}

for _, path in ipairs(criticalFiles) do
    local label = "Hashing " .. fs.name(path) .. "... "
    local status, color = "MISSING", 0xFF0000

    if fs.exists(path) then
        local f = io.open(path, "rb")
        local content = f and f:read("*a") or nil
        if f then f:close() end

        if content then
            local cleanContent = content:gsub("\r", ""):gsub("%s+$", "")
            digest[path] = sha256.hex(cleanContent)
            status, color = "OK", 0x00FF00
        else
            status, color = "READ ERROR", 0xFF0000
        end
    end

    gpu.setForeground(0xFFFFFF)
    gpu.set(1, row, label)
    gpu.setForeground(color)
    gpu.set(1 + #label, row, status)
    nextRow()
end

nextRow()
local f = io.open(DIGEST_FILE, "w")
if f then
    f:write(cfg.encode(digest))
    f:close()
    writeLine("Digest saved to " .. DIGEST_FILE, 0x00FF00)
else
    writeLine("Failed to write " .. DIGEST_FILE, 0xFF0000)
end
gpu.setForeground(0xFFFFFF)
os.sleep(1.5)
