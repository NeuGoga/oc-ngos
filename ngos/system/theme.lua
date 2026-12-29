local component = require("component")
local fs = require("filesystem")
local okCfg, cfgLib = pcall(require, "cfg")
if not okCfg then cfgLib = dofile("/ngos/lib/cfg.lua") end
local gpu = component.gpu

local theme = {}
theme.colors = {}

local palettes = {
    high = {
        dark = { bg = 0x1E1E2E, header = 0x11111B, headerText = 0xCBA6F7, accent = 0x89B4FA, text = 0xCDD6F4, warn = 0xF9E2AF, err = 0xF38BA8, black = 0x000000, white = 0xFFFFFF, gray = 0x45475A },
        light = { bg = 0xEFF1F5, header = 0xDCE0E8, headerText = 0x1E66F5, accent = 0x7287FD, text = 0x4C4F69, warn = 0xDF8E1D, err = 0xD20F39, black = 0x000000, white = 0xFFFFFF, gray = 0x9CA0B0 },
        hacker = { bg = 0x050505, header = 0x001100, headerText = 0x00FF00, accent = 0x00AA00, text = 0x00DD00, warn = 0xDDDD00, err = 0xFF0000, black = 0x000000, white = 0xFFFFFF, gray = 0x004400 }
    },
    low = {
        dark = { bg = 0x000000, header = 0x333333, headerText = 0x00FFFF, accent = 0x0000FF, text = 0xFFFFFF, warn = 0xFFFF00, err = 0xFF0000, black = 0x000000, white = 0xFFFFFF, gray = 0x555555 },
        light = { bg = 0xFFFFFF, header = 0xCCCCCC, headerText = 0x0000FF, accent = 0x3333FF, text = 0x000000, warn = 0xFF9900, err = 0xFF0000, black = 0x000000, white = 0xFFFFFF, gray = 0x999999 },
        hacker = { bg = 0x000000, header = 0x333333, headerText = 0x00FF00, accent = 0x008000, text = 0x00FF00, warn = 0xFFFF00, err = 0xFF0000, black = 0x000000, white = 0xFFFFFF, gray = 0x555555 }
    }
}

function theme.load()
    local cfg = { name = "dark", quality = "low" }
    if fs.exists("/etc/theme.cfg") then
        local f = io.open("/etc/theme.cfg", "r")
        if f then
            local raw = f:read("*a")
            f:close()
            local ok, data = pcall(cfgLib.decode, raw)
            if ok and type(data) == "table" then
                cfg = data
            end
        end
    end

    local screenDepth = gpu.maxDepth()
    local useHigh = (cfg.quality == "high") and (screenDepth > 4)
    local activeCategory = useHigh and palettes.high or palettes.low
    local activePalette = activeCategory[cfg.name] or activeCategory["dark"]

    for k in pairs(theme.colors) do theme.colors[k] = nil end
    for k, v in pairs(activePalette) do theme.colors[k] = v end

    theme.currentName = cfg.name or "dark"
    theme.currentQuality = cfg.quality or "low"
end

function theme.save(newName, newQuality)
    local f = io.open("/etc/theme.cfg", "w")
    if f then
        f:write(cfgLib.encode({ name = newName, quality = newQuality }))
        f:close()
    end
    theme.load()
end

return theme