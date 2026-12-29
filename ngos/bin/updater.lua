local component = require("component")
local computer = require("computer")
local fs = require("filesystem")
local okCfg, cfg = pcall(require, "cfg")
if not okCfg then cfg = dofile("/ngos/lib/cfg.lua") end

local okHttp, http = pcall(require, "http")
if not okHttp then http = dofile("/ngos/lib/http.lua") end

local okSha, sha256 = pcall(require, "sha256")
if not okSha then sha256 = dofile("/ngos/lib/sha256.lua") end

local gpu = component.gpu
local w, h = gpu.getResolution()

local REPO_BASE = "https://raw.githubusercontent.com/NeuGoga/oc-ngos/main/"
local MANIFEST_URL = REPO_BASE .. "os_manifest.tbl"
local VERSION_FILE = "/etc/os.info"

local T = _G.ngos.theme

local function waitForInput()
    while true do
        local ev = coroutine.yield()
        if ev == "key_down" or ev == "touch" then
            return
        end
    end
end

local function normalizeHashInput(content)
    return (content or ""):gsub("\r", ""):gsub("%s+$", "")
end

local function header()
    w, h = gpu.getResolution()
    gpu.setBackground(T.bg)
    gpu.fill(1, 1, w, h, " ")
    gpu.setForeground(T.accent)
    gpu.set(2, 1, "NgOS System Updater")
    gpu.setForeground(T.gray)
    gpu.set(2, 2, string.rep("-", math.max(1, w - 4)))
end

header()

local currentVer = _G.ngos.version or "Unknown"

gpu.setForeground(T.text)
gpu.set(2, 4, "Current Version: " .. currentVer)
gpu.setForeground(T.gray)
gpu.set(2, 5, "Checking remote server...")

local respStr = http.get(MANIFEST_URL)
if not respStr then
    gpu.setForeground(T.err)
    gpu.set(2, 7, "Error: Could not connect to GitHub.")
    gpu.set(2, 8, "Press any key or tap to exit.")
    waitForInput()
    return
end

local okParse, manifest = pcall(cfg.decode, respStr)
if not okParse or type(manifest) ~= "table" or not manifest.version or type(manifest.files) ~= "table" then
    gpu.setForeground(T.err)
    gpu.set(2, 7, "Error: Invalid manifest data.")
    gpu.set(2, 8, "Press any key or tap to exit.")
    waitForInput()
    return
end

if manifest.version == currentVer then
    gpu.setForeground(T.accent)
    gpu.set(2, 7, "System is up to date!")
    gpu.setForeground(T.gray)
    gpu.set(2, 8, "Remote: v" .. tostring(manifest.version))

    gpu.setForeground(T.text)
    gpu.set(2, 10, "Force update anyway? (y/n): ")
    local confirmed = false
    while true do
        local ev, _, ch, code = coroutine.yield()
        if ev == "key_down" then
            if ch == 121 or ch == 89 then -- y / Y
                gpu.set(30, 10, "y")
                confirmed = true
                break
            elseif ch == 110 or ch == 78 or code == 1 or code == 28 then -- n / N / Esc / Enter
                gpu.set(30, 10, "n")
                break
            end
        elseif ev == "touch" then
            break
        end
    end
    if not confirmed then return end
else
    gpu.setForeground(T.accent)
    gpu.set(2, 7, "New version found: v" .. tostring(manifest.version))
    gpu.setForeground(T.text)
    gpu.set(2, 9, "Press any key or tap to install...")
    waitForInput()
end

header()
gpu.setForeground(T.accent)
gpu.set(2, 4, "Updating to v" .. tostring(manifest.version) .. "...")

local hashes = (type(manifest.hashes) == "table") and manifest.hashes or {}
local staged = {}
local errors = 0
local currentY = 6

local function cleanupStaged()
    for _, item in ipairs(staged) do
        if fs.exists(item.tmp) then
            fs.remove(item.tmp)
        end
    end
end

for localPath, remoteUrl in pairs(manifest.files) do
    gpu.setBackground(T.bg)
    gpu.fill(2, currentY, math.max(1, w - 3), 1, " ")
    gpu.setForeground(T.gray)
    gpu.set(3, currentY, "> " .. fs.name(localPath))

    local expectedHash = hashes[localPath]
    local url = (type(remoteUrl) == "table") and remoteUrl.url or remoteUrl
    if type(remoteUrl) == "table" and remoteUrl.sha256 then
        expectedHash = remoteUrl.sha256
    end

    local fileData = http.get(url)
    if not fileData then
        gpu.setForeground(0xFF0000)
        gpu.set(math.max(4, w - 10), currentY, "[ERR]")
        errors = errors + 1
    elseif expectedHash and expectedHash ~= "" and sha256.hex(normalizeHashInput(fileData)) ~= expectedHash then
        gpu.setForeground(0xFF0000)
        gpu.set(math.max(4, w - 10), currentY, "[BAD]")
        errors = errors + 1
    else
        local dir = fs.path(localPath)
        if not fs.exists(dir) then fs.makeDirectory(dir) end

        local tmpPath = localPath .. ".tmp"
        local f = io.open(tmpPath, "wb")
        if f then
            f:write(fileData)
            f:close()
            table.insert(staged, { tmp = tmpPath, dest = localPath })
            gpu.setForeground(0x00FF00)
            gpu.set(math.max(4, w - 10), currentY, "[OK]")
        else
            gpu.setForeground(0xFF0000)
            gpu.set(math.max(4, w - 10), currentY, "[IO]")
            errors = errors + 1
        end
    end

    currentY = currentY + 1
    if currentY > h - 5 then currentY = 6 end
end

if errors > 0 then
    cleanupStaged()
    gpu.setForeground(T.err)
    gpu.set(2, math.min(h - 3, currentY + 1), "Update aborted (" .. errors .. " error(s)). Live files untouched.")
    gpu.setForeground(T.text)
    gpu.set(2, math.min(h - 2, currentY + 2), "Press any key or tap to exit.")
    waitForInput()
    return
end

for _, item in ipairs(staged) do
    if fs.exists(item.dest) then
        local removed = fs.remove(item.dest)
        if not removed then
            cleanupStaged()
            gpu.setForeground(T.err)
            gpu.set(2, math.min(h - 3, currentY + 1), "Failed to replace " .. fs.name(item.dest))
            waitForInput()
            return
        end
    end
    local renamed = fs.rename(item.tmp, item.dest)
    if not renamed then
        cleanupStaged()
        gpu.setForeground(T.err)
        gpu.set(2, math.min(h - 3, currentY + 1), "Failed to install " .. fs.name(item.dest))
        waitForInput()
        return
    end
end

local infoData = {
    name = "NgOS",
    version = manifest.version,
    channel = "Stable",
    updated = os.time()
}

local f = io.open(VERSION_FILE, "w")
if f then
    f:write(cfg.encode(infoData))
    f:close()
end

gpu.setForeground(0x00FF00)
gpu.set(2, math.min(h - 4, currentY + 1), "Update Complete!")

if fs.exists("/ngos/bin/gen_digest.lua") then
    gpu.setForeground(T.gray)
    gpu.set(2, math.min(h - 3, currentY + 2), "Updating Security Digest...")
    dofile("/ngos/bin/gen_digest.lua")
end

gpu.setForeground(T.text)
gpu.set(2, math.min(h - 1, currentY + 4), "System will reboot in 3 seconds.")
os.sleep(3)
computer.shutdown(true)