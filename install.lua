local component = require("component")
local internet = require("internet")
local fs = require("filesystem")
local serialization = require("serialization")
local computer = require("computer")
local term = require("term")

local gpu = component.gpu

local REPO_BASE = "https://raw.githubusercontent.com/NeuGoga/oc-ngos/main/"
local MANIFEST_URL = REPO_BASE .. "os_manifest.tbl"

local function httpGet(url)
    local req_success, response = pcall(internet.request, url)
    if not req_success or not response then return nil end

    local chunks = {}
    while true do
        local chunk_success, chunk = pcall(response)
        if not chunk_success then return nil end
        if not chunk then break end
        table.insert(chunks, chunk)
    end
    return table.concat(chunks)
end

gpu.setBackground(0x000000)
gpu.setForeground(0x00FFFF)
term.clear()
term.setCursor(1, 1)

print("Installing NgOS (OpenComputers)...")
print("==================================")

local dirs = {
    "/ngos/system",
    "/ngos/bin",
    "/ngos/lib",
    "/apps",
    "/apps/Store",
    "/apps/Settings",
    "/etc",
    "/media"
}

for _, d in ipairs(dirs) do
    if not fs.exists(d) then fs.makeDirectory(d) end
end

gpu.setForeground(0xAAAAAA)
io.write("Fetching file list... ")

local respStr = httpGet(MANIFEST_URL)
if not respStr then
    gpu.setForeground(0xFF0000)
    print("FAILED")
    print("Check internet card and connection.")
    return
end

local okParse, manifest = pcall(serialization.unserialize, respStr)
if not okParse or type(manifest) ~= "table" or type(manifest.files) ~= "table" then
    gpu.setForeground(0xFF0000)
    print("INVALID MANIFEST")
    return
end

gpu.setForeground(0x00FF00)
print("OK")

print("Downloading System Files:")
local staged = {}
local errors = 0

local function cleanupStaged()
    for _, item in ipairs(staged) do
        if fs.exists(item.tmp) then fs.remove(item.tmp) end
    end
end

for localPath, remoteUrl in pairs(manifest.files) do
    gpu.setForeground(0xFFFFFF)
    io.write(" > " .. fs.name(localPath) .. " ")

    local url = (type(remoteUrl) == "table") and remoteUrl.url or remoteUrl
    local fileData = httpGet(url)
    if fileData then
        local dir = fs.path(localPath)
        if not fs.exists(dir) then fs.makeDirectory(dir) end

        local tmpPath = localPath .. ".tmp"
        local f = io.open(tmpPath, "wb")
        if f then
            f:write(fileData)
            f:close()
            table.insert(staged, { tmp = tmpPath, dest = localPath })
            gpu.setForeground(0x00FF00)
            print("OK")
        else
            gpu.setForeground(0xFF0000)
            print("IO ERR")
            errors = errors + 1
        end
    else
        gpu.setForeground(0xFF0000)
        print("ERR")
        errors = errors + 1
    end
end

if errors > 0 then
    cleanupStaged()
    gpu.setForeground(0xFF0000)
    print("\nInstallation aborted (" .. errors .. " download error(s)).")
    return
end

-- Verify downloaded file hashes if the manifest provides them
if type(manifest.hashes) == "table" and fs.exists("/ngos/lib/sha256.lua.tmp") then
    local okSha, sha256 = pcall(dofile, "/ngos/lib/sha256.lua.tmp")
    if okSha and sha256 and sha256.hex then
        for _, item in ipairs(staged) do
            local expected = manifest.hashes[item.dest]
            if expected and expected ~= "" then
                local f = io.open(item.tmp, "rb")
                local raw = f and f:read("*a") or ""
                if f then f:close() end
                local clean = raw:gsub("\r", ""):gsub("%s+$", "")
                if sha256.hex(clean) ~= expected then
                    cleanupStaged()
                    gpu.setForeground(0xFF0000)
                    print("\nHash mismatch on " .. fs.name(item.dest) .. ". Aborting.")
                    return
                end
            end
        end
    end
end

for _, item in ipairs(staged) do
    if fs.exists(item.dest) then fs.remove(item.dest) end
    local okRename = fs.rename(item.tmp, item.dest)
    if not okRename then
        cleanupStaged()
        gpu.setForeground(0xFF0000)
        print("\nFailed to finalize " .. fs.name(item.dest))
        return
    end
end

gpu.setForeground(0xAAAAAA)
print("Configuring System...")

local info = {
    name = "NgOS",
    version = manifest.version or "1.0.0",
    channel = "Stable",
    installDate = os.time()
}
local f = io.open("/etc/os.info", "w")
if f then
    f:write(serialization.serialize(info))
    f:close()
end

gpu.setForeground(0xAAAAAA)
print("Setting up Default Theme...")

local defaultTheme = {
    name = "dark",
    quality = "low"
}
local fTheme = io.open("/etc/theme.cfg", "w")
if fTheme then
    fTheme:write(serialization.serialize(defaultTheme))
    fTheme:close()
end

local function createLauncher(path, target)
    local lf = io.open(path, "w")
    if lf then
        lf:write('dofile("' .. target .. '")')
        lf:close()
    end
end
createLauncher("/apps/Store/app.lua", "/ngos/bin/store.lua")
createLauncher("/apps/Settings/app.lua", "/ngos/bin/settings.lua")

local autoBoot = io.open("/home/.shrc", "w")
if autoBoot then
    autoBoot:write("/ngos/system/kernel.lua\n")
    autoBoot:close()
end

local installerPath = os.getenv("_") or "/install.lua"
if fs.exists(installerPath) then fs.remove(installerPath) end

gpu.setForeground(0x00FFFF)
print("\nInstallation Complete!")
print("Rebooting in 3 seconds...")
os.sleep(3)
computer.shutdown(true)