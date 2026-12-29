local component = require("component")
local fs = require("filesystem")
local okCfg, cfg = pcall(require, "cfg")
if not okCfg then cfg = dofile("/ngos/lib/cfg.lua") end

local okHttp, http = pcall(require, "http")
if not okHttp then http = dofile("/ngos/lib/http.lua") end

local okSha, sha256 = pcall(require, "sha256")
if not okSha then sha256 = dofile("/ngos/lib/sha256.lua") end

local gpu = component.gpu
local w, h = gpu.getResolution()
local T = _G.ngos.theme

local STORE_MANIFEST_URL = "https://raw.githubusercontent.com/NeuGoga/oc-ngos-apps/main/apps.tbl"
local INSTALLED_FILE = "/etc/installed.tbl"

local availableApps = {}
local installedApps = {}

local selectedSection = "available"
local selectedIndex = 1

local scrollOffsetAvailable = 0
local scrollOffsetInstalled = 0

local statusMessage = "Fetching app list..."
local hitboxes = {}

local function safeUnserialize(str)
    if type(str) ~= "string" or str == "" then return nil end
    local ok, data = pcall(cfg.decode, str)
    if ok then return data end
    return nil
end

local function normalizeHashInput(content)
    return (content or ""):gsub("\r", ""):gsub("%s+$", "")
end

local function fileSha256(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local content = f:read("*a")
    f:close()
    return sha256.hex(normalizeHashInput(content))
end

local function isSafeRelativePath(relPath)
    if type(relPath) ~= "string" or relPath == "" then return false end
    if relPath:sub(1, 1) == "/" then return false end
    if relPath:find("..", 1, true) then return false end
    return true
end

local function isSafeSystemPath(sysPath)
    if type(sysPath) ~= "string" or sysPath == "" then return false end
    if sysPath:sub(1, 1) ~= "/" then return false end
    if sysPath:find("..", 1, true) then return false end
    local blocked = { "/ngos/", "/etc/", "/boot/", "/init.lua", "/ngos", "/etc", "/boot" }
    for _, prefix in ipairs(blocked) do
        if sysPath == prefix or sysPath:sub(1, #prefix) == prefix then
            return false
        end
    end
    return true
end

local function copyAppEntry(app, version, systemFiles)
    local entry = {
        id = app.id,
        name = app.name,
        desc = app.desc,
        manifest = app.manifest,
        version = version or app.version
    }
    if systemFiles and #systemFiles > 0 then
        entry.systemFiles = systemFiles
    end
    return entry
end

local function fetchManifest(app)
    if not app or not app.manifest or app.manifest == "" then
        return nil, "Error: No manifest URL."
    end
    local manifestData = http.get(app.manifest)
    if not manifestData then
        return nil, "Error: Failed to fetch manifest."
    end
    local appManifest = safeUnserialize(manifestData)
    if type(appManifest) ~= "table" or type(appManifest.files) ~= "table" then
        return nil, "Error: Invalid app manifest."
    end
    return appManifest, nil
end

local function collectManifestEntries(appDir, appManifest)
    local entries = {}
    local systemFiles = {}

    for localPath, fileInfo in pairs(appManifest.files) do
        if not isSafeRelativePath(localPath) or type(fileInfo) ~= "table" or type(fileInfo.url) ~= "string" then
            return nil, nil, "Invalid file path in manifest."
        end
        table.insert(entries, {
            fullPath = appDir .. "/" .. localPath,
            label = localPath,
            info = fileInfo,
            isSystem = false
        })
    end

    if type(appManifest.system) == "table" then
        for sysPath, fileInfo in pairs(appManifest.system) do
            if not isSafeSystemPath(sysPath) or type(fileInfo) ~= "table" or type(fileInfo.url) ~= "string" then
                return nil, nil, "Blocked unsafe system path: " .. tostring(sysPath)
            end
            table.insert(entries, {
                fullPath = sysPath,
                label = sysPath,
                info = fileInfo,
                isSystem = true
            })
            table.insert(systemFiles, sysPath)
        end
        table.sort(systemFiles)
    end

    return entries, systemFiles, nil
end

local function downloadAndStage(filesToFetch)
    local staged = {}
    local function cleanupStaged()
        for _, item in ipairs(staged) do
            if fs.exists(item.tmp) then
                fs.remove(item.tmp)
            end
        end
    end

    for _, item in ipairs(filesToFetch) do
        local name = fs.name(item.label)
        statusMessage = "Downloading " .. name .. "..."
        redrawAll()

        local fileData = http.get(item.info.url)
        if not fileData then
            cleanupStaged()
            return false, "Failed to download " .. name
        end

        if sha256 and item.info.sha256 and item.info.sha256 ~= "" then
            if sha256.hex(normalizeHashInput(fileData)) ~= item.info.sha256 then
                cleanupStaged()
                return false, "Hash mismatch on " .. name .. "!"
            end
        end

        local dir = fs.path(item.fullPath)
        if not fs.exists(dir) then fs.makeDirectory(dir) end

        local tmpPath = item.fullPath .. ".tmp"
        local f = io.open(tmpPath, "wb")
        if not f then
            cleanupStaged()
            return false, "Failed to write " .. name
        end
        f:write(fileData)
        f:close()

        table.insert(staged, { tmp = tmpPath, dest = item.fullPath, name = name })
    end

    for _, item in ipairs(staged) do
        if fs.exists(item.dest) then
            local removed = fs.remove(item.dest)
            if not removed then
                cleanupStaged()
                return false, "Replace failed: " .. tostring(item.name)
            end
        end
        local renamed = fs.rename(item.tmp, item.dest)
        if not renamed then
            cleanupStaged()
            return false, "Rename failed: " .. tostring(item.name)
        end
    end

    return true, nil
end

local function loadInstalledData()
    if not fs.exists(INSTALLED_FILE) then return {} end
    local f = io.open(INSTALLED_FILE, "r")
    if not f then return {} end
    local raw = f:read("*a")
    f:close()
    local data = safeUnserialize(raw)
    return (type(data) == "table") and data or {}
end

local function saveInstalledData(data)
    local f = io.open(INSTALLED_FILE, "w")
    if not f then return false end
    f:write(cfg.encode(data))
    f:close()
    return true
end

local function selectAppByName(section, name)
    local list = (section == "installed") and installedApps or availableApps
    for i, item in ipairs(list) do
        if item.name == name then
            selectedSection = section
            selectedIndex = i
            return
        end
    end
    if selectedIndex > #list then
        selectedIndex = math.max(1, #list)
    end
end

local function updateInstalledApps()
    local installedData = loadInstalledData()
    installedApps = {}
    for name, info in pairs(installedData) do
        if type(info) == "table" and fs.exists("/apps/" .. name .. "/app.lua") then
            table.insert(installedApps, info)
        end
    end
    table.sort(installedApps, function(a, b)
        return tostring(a.name or ""):lower() < tostring(b.name or ""):lower()
    end)
end

local function loadAvailableApps()
    local resp = http.get(STORE_MANIFEST_URL)
    if not resp then
        statusMessage = "Failed to fetch app list."
        return
    end
    local remoteApps = safeUnserialize(resp)
    if type(remoteApps) ~= "table" then
        statusMessage = "Error: Invalid app list."
        return
    end
    local installedData = loadInstalledData()

    availableApps = {}
    for _, app in ipairs(remoteApps) do
        if type(app) == "table" and app.name and not installedData[app.name] then
            table.insert(availableApps, app)
        end
    end
    statusMessage = "Loaded " .. #availableApps .. " available apps."
end

local function verifyApp(app)
    statusMessage = tostring(app.name or "Unknown") .. ": Verifying..."
    redrawAll()

    local appManifest, err = fetchManifest(app)
    if not appManifest then
        statusMessage = err
        return false, statusMessage
    end

    local appDir = "/apps/" .. app.name
    local entries, _, collectErr = collectManifestEntries(appDir, appManifest)
    if not entries then
        statusMessage = collectErr
        return false, statusMessage
    end

    for _, item in ipairs(entries) do
        if not fs.exists(item.fullPath) then
            statusMessage = "Missing file: " .. tostring(item.label)
            return false, statusMessage
        end

        if item.info.sha256 and item.info.sha256 ~= "" then
            if fileSha256(item.fullPath) ~= item.info.sha256 then
                statusMessage = "Hash mismatch: " .. tostring(item.label)
                return false, statusMessage
            end
        end
    end

    statusMessage = tostring(app.name or "App") .. ": Verified OK!"
    return true, statusMessage
end

local function installApp(app)
    statusMessage = "Fetching manifest for " .. app.name .. "..."
    redrawAll()

    local appManifest, err = fetchManifest(app)
    if not appManifest then
        statusMessage = err
        redrawAll()
        return false
    end

    local appDir = "/apps/" .. app.name
    if not fs.exists(appDir) then fs.makeDirectory(appDir) end

    local entries, systemFiles, collectErr = collectManifestEntries(appDir, appManifest)
    if not entries then
        statusMessage = collectErr
        redrawAll()
        return false
    end

    local ok, dlErr = downloadAndStage(entries)
    if not ok then
        statusMessage = dlErr
        redrawAll()
        return false
    end

    local installedData = loadInstalledData()
    installedData[app.name] = copyAppEntry(app, appManifest.version, systemFiles)
    saveInstalledData(installedData)

    statusMessage = app.name .. " installed" .. (appManifest.version and (" (v" .. tostring(appManifest.version) .. ")!") or "!")
    updateInstalledApps()
    loadAvailableApps()
    selectAppByName("installed", app.name)
    redrawAll()
    return true
end

local function updateApp(app)
    statusMessage = "Checking updates for " .. tostring(app.name or "App") .. "..."
    redrawAll()

    local appManifest, err = fetchManifest(app)
    if not appManifest then
        statusMessage = err
        redrawAll()
        return false
    end

    local appDir = "/apps/" .. app.name
    if not fs.exists(appDir) then fs.makeDirectory(appDir) end

    local entries, systemFiles, collectErr = collectManifestEntries(appDir, appManifest)
    if not entries then
        statusMessage = collectErr
        redrawAll()
        return false
    end

    local installedData = loadInstalledData()
    local currentEntry = installedData[app.name]
    local localVer = currentEntry and currentEntry.version or app.version
    local remoteVer = appManifest.version

    local filesToFetch = {}
    for _, item in ipairs(entries) do
        local needsUpdate = false
        if not fs.exists(item.fullPath) then
            needsUpdate = true
        elseif item.info.sha256 and item.info.sha256 ~= "" then
            if fileSha256(item.fullPath) ~= item.info.sha256 then
                needsUpdate = true
            end
        elseif remoteVer and localVer ~= remoteVer then
            needsUpdate = true
        end

        if needsUpdate then
            table.insert(filesToFetch, item)
        end
    end

    if #filesToFetch == 0 then
        if currentEntry and (currentEntry.version ~= remoteVer or #systemFiles > 0) then
            installedData[app.name] = copyAppEntry(app, remoteVer, systemFiles)
            saveInstalledData(installedData)
            updateInstalledApps()
            selectAppByName("installed", app.name)
        end
        local verLabel = remoteVer and (" (v" .. tostring(remoteVer) .. ")") or ""
        statusMessage = tostring(app.name) .. " is up to date" .. verLabel .. "."
        redrawAll()
        return true
    end

    local ok, dlErr = downloadAndStage(filesToFetch)
    if not ok then
        statusMessage = dlErr
        redrawAll()
        return false
    end

    installedData[app.name] = copyAppEntry(app, remoteVer, systemFiles)
    saveInstalledData(installedData)

    local count = #filesToFetch
    local fileWord = (count == 1) and "file" or "files"
    if localVer and remoteVer and localVer ~= remoteVer then
        statusMessage = "Updated " .. app.name .. " (v" .. tostring(localVer) .. " -> v" .. tostring(remoteVer) .. ", " .. count .. " " .. fileWord .. ")."
    elseif remoteVer then
        statusMessage = "Updated " .. app.name .. " to v" .. tostring(remoteVer) .. " (" .. count .. " " .. fileWord .. ")."
    else
        statusMessage = "Updated " .. app.name .. " (" .. count .. " " .. fileWord .. ")."
    end

    updateInstalledApps()
    loadAvailableApps()
    selectAppByName("installed", app.name)
    redrawAll()
    return true
end

local function uninstallApp(app)
    local installedData = loadInstalledData()
    local entry = installedData[app.name]

    if entry and type(entry.systemFiles) == "table" then
        for _, sysPath in ipairs(entry.systemFiles) do
            if isSafeSystemPath(sysPath) and fs.exists(sysPath) then
                fs.remove(sysPath)
            end
        end
    end

    local appDir = "/apps/" .. app.name
    if fs.exists(appDir) then
        fs.remove(appDir)
    end

    installedData[app.name] = nil
    saveInstalledData(installedData)

    statusMessage = app.name .. " uninstalled."
    updateInstalledApps()
    loadAvailableApps()
    if selectedSection == "installed" and selectedIndex > #installedApps then
        selectedIndex = math.max(1, #installedApps)
    end
    redrawAll()
end

local function drawButton(x, y, width, text, bg, fg, action)
    gpu.setBackground(bg)
    gpu.setForeground(fg)

    local label = text
    if #label > width then label = label:sub(1, width) end
    local padding = math.max(0, math.floor((width - #label) / 2))
    local btnStr = string.rep(" ", padding) .. label .. string.rep(" ", width - #label - padding)

    gpu.set(x, y, btnStr)

    table.insert(hitboxes, { x1 = x, x2 = x + width - 1, y1 = y, y2 = y, action = action })
    return x + width + 1
end

local function clipText(text, maxLen)
    if maxLen <= 0 then return "" end
    if #text <= maxLen then return text end
    if maxLen <= 2 then return text:sub(1, maxLen) end
    return text:sub(1, maxLen - 2) .. ".."
end

local function wrapText(text, maxWidth)
    local lines = {}
    if maxWidth <= 1 then return { text } end
    for paragraph in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
        if paragraph == "" then
            table.insert(lines, "")
        else
            local current = ""
            for word in paragraph:gmatch("%S+") do
                if #word > maxWidth then
                    if current ~= "" then
                        table.insert(lines, current)
                        current = ""
                    end
                    local pos = 1
                    while pos <= #word do
                        table.insert(lines, word:sub(pos, pos + maxWidth - 1))
                        pos = pos + maxWidth
                    end
                elseif current == "" then
                    current = word
                elseif #current + 1 + #word <= maxWidth then
                    current = current .. " " .. word
                else
                    table.insert(lines, current)
                    current = word
                end
            end
            if current ~= "" then
                table.insert(lines, current)
            end
        end
    end
    return lines
end

function redrawAll()
    w, h = gpu.getResolution()
    statusMessage = tostring(statusMessage or "")
    hitboxes = {}

    gpu.setBackground(T.bg)
    gpu.fill(1, 1, w, h, " ")

    gpu.setBackground(T.header)
    gpu.fill(1, 1, w, 1, " ")
    gpu.setForeground(T.headerText)
    gpu.set(2, 1, "NgOS App Store")

    local listWidth = math.floor(w / 3)
    local middleLineY = math.floor(h / 2)
    local availableAppsListHeight = math.max(1, middleLineY - 3)
    local installedAppsListHeight = math.max(1, h - middleLineY - 2)

    gpu.setBackground(T.gray)
    gpu.fill(1, 2, listWidth, math.max(1, middleLineY - 2), " ")
    gpu.setForeground(T.white)
    gpu.set(2, 2, clipText(" Available Apps:", listWidth - 2))

    local currentList = availableApps
    local maxScroll = math.max(0, #currentList - availableAppsListHeight)
    scrollOffsetAvailable = math.min(scrollOffsetAvailable, maxScroll)

    for i = 1, availableAppsListHeight do
        local appIndex = i + scrollOffsetAvailable
        local y = 2 + i
        if currentList[appIndex] then
            local app = currentList[appIndex]
            local label = clipText(tostring(app.name or ""), listWidth - 2)
            gpu.setBackground((selectedSection == "available" and selectedIndex == appIndex) and T.accent or T.gray)
            gpu.setForeground((selectedSection == "available" and selectedIndex == appIndex) and T.bg or T.white)
            gpu.set(1, y, " " .. label .. string.rep(" ", math.max(0, listWidth - #label - 1)))
            table.insert(hitboxes, {
                x1 = 1, x2 = listWidth, y1 = y, y2 = y,
                action = function() selectedSection = "available"; selectedIndex = appIndex; redrawAll() end
            })
        else
            gpu.setBackground(T.gray)
            gpu.set(1, y, string.rep(" ", listWidth))
        end
    end

    if #currentList > availableAppsListHeight then
        local arrowX = math.max(1, listWidth - 3)
        drawButton(arrowX, 2, 2, "^", T.gray, T.white, function()
            scrollOffsetAvailable = math.max(0, scrollOffsetAvailable - 1)
            redrawAll()
        end)
        drawButton(arrowX, middleLineY - 2, 2, "v", T.gray, T.white, function()
            scrollOffsetAvailable = math.min(maxScroll, scrollOffsetAvailable + 1)
            redrawAll()
        end)
    end

    gpu.setBackground(T.header)
    gpu.fill(1, middleLineY, listWidth, 1, " ")
    gpu.setForeground(T.headerText)
    gpu.set(2, middleLineY, clipText(" Installed Apps:", listWidth - 2))

    gpu.setBackground(T.gray)
    gpu.fill(1, middleLineY + 1, listWidth, math.max(1, h - (middleLineY + 1) - 1), " ")

    currentList = installedApps
    maxScroll = math.max(0, #currentList - installedAppsListHeight)
    scrollOffsetInstalled = math.min(scrollOffsetInstalled, maxScroll)

    for i = 1, installedAppsListHeight do
        local appIndex = i + scrollOffsetInstalled
        local y = middleLineY + 1 + i
        if currentList[appIndex] then
            local app = currentList[appIndex]
            local label = clipText(tostring(app.name or ""), listWidth - 2)
            gpu.setBackground((selectedSection == "installed" and selectedIndex == appIndex) and T.accent or T.gray)
            gpu.setForeground((selectedSection == "installed" and selectedIndex == appIndex) and T.bg or T.white)
            gpu.set(1, y, " " .. label .. string.rep(" ", math.max(0, listWidth - #label - 1)))
            table.insert(hitboxes, {
                x1 = 1, x2 = listWidth, y1 = y, y2 = y,
                action = function() selectedSection = "installed"; selectedIndex = appIndex; redrawAll() end
            })
        else
            gpu.setBackground(T.gray)
            gpu.set(1, y, string.rep(" ", listWidth))
        end
    end

    if #currentList > installedAppsListHeight then
        local arrowX = math.max(1, listWidth - 3)
        drawButton(arrowX, middleLineY + 1, 2, "^", T.gray, T.white, function()
            scrollOffsetInstalled = math.max(0, scrollOffsetInstalled - 1)
            redrawAll()
        end)
        drawButton(arrowX, h - 2, 2, "v", T.gray, T.white, function()
            scrollOffsetInstalled = math.min(maxScroll, scrollOffsetInstalled + 1)
            redrawAll()
        end)
    end

    local detailsX = listWidth + 2
    local detailsW = math.max(10, w - detailsX)
    local activeApp = (selectedSection == "available") and availableApps[selectedIndex] or installedApps[selectedIndex]

    if activeApp then
        gpu.setBackground(T.bg)
        gpu.setForeground(T.accent)
        gpu.set(detailsX, 3, clipText(tostring(activeApp.name or ""), detailsW))

        local isActuallyInstalled = fs.exists("/apps/" .. activeApp.name .. "/app.lua")
        gpu.setForeground(T.gray)
        if selectedSection == "installed" or isActuallyInstalled then
            local verStr = activeApp.version and ("v" .. tostring(activeApp.version)) or "(Local)"
            gpu.set(detailsX, 4, clipText("Version: " .. verStr, detailsW))
        else
            gpu.set(detailsX, 4, clipText("Version: " .. (activeApp.version and ("v" .. tostring(activeApp.version)) or "Latest"), detailsW))
        end

        gpu.setForeground(T.text)
        local descY = 6
        local maxDescY = math.max(descY, h - 6)
        local wrappedLines = wrapText(activeApp.desc or "No description.", detailsW)
        for _, line in ipairs(wrappedLines) do
            if descY > maxDescY then break end
            gpu.set(detailsX, descY, line)
            descY = descY + 1
        end

        local buttonY = math.min(h - 2, math.max(descY + 2, middleLineY + 3))

        if selectedSection == "installed" or isActuallyInstalled then
            local btnW = 12
            local bx = detailsX
            local by = buttonY
            local function placeBtn(label, bg, fg, action)
                if bx + btnW - 1 > w - 1 then
                    bx = detailsX
                    by = by + 2
                end
                drawButton(bx, by, btnW, label, bg, fg, action)
                bx = bx + btnW + 2
            end

            placeBtn("Update", T.accent, T.bg, function()
                updateApp(activeApp)
            end)
            placeBtn("Verify", T.header, T.text, function()
                local _, msg = verifyApp(activeApp)
                if msg then statusMessage = msg end
                redrawAll()
            end)
            placeBtn("Uninstall", T.err, T.white, function()
                uninstallApp(activeApp)
            end)
        else
            drawButton(detailsX, buttonY, 14, "Install", T.accent, T.bg, function() installApp(activeApp) end)
        end
    end

    gpu.setBackground(T.header)
    gpu.fill(1, h, w, 1, " ")
    gpu.setForeground(T.text)
    gpu.set(2, h, clipText(statusMessage, w - 2))
end

redrawAll()
loadAvailableApps()
updateInstalledApps()
redrawAll()

while true do
    local eventData = { coroutine.yield() }
    local ev = eventData[1]

    if ev == "touch" then
        local x, y = eventData[3], eventData[4]
        for _, box in ipairs(hitboxes) do
            if x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2 then
                gpu.setBackground(T.warn)
                gpu.set(box.x1, box.y1, string.rep(" ", box.x2 - box.x1 + 1))
                os.sleep(0.05)

                box.action()
                break
            end
        end

    elseif ev == "refresh" or ev == "screen_resized" then
        loadAvailableApps()
        updateInstalledApps()
        redrawAll()
    end
end