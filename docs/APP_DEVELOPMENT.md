# NgOS App Development Guide

This guide explains how NgOS runs apps and what APIs/patterns to use so your app stays responsive, plays nicely with multitasking, and survives close/reopen/crash cycles cleanly.

---

## 1. Where Apps Live
The desktop automatically discovers every folder under `/apps/` that contains an `app.lua` entry point:

```text
/apps/MyApp/app.lua
```

Your app name on the desktop and in the task switcher comes from the folder name (`MyApp`).

---

## 2. Coroutines & Event Loop (Important)
NgOS uses **cooperative multitasking**: each app runs inside its own Lua coroutine resumed by `ngos/system/kernel.lua`.

- **DO use `coroutine.yield()`** to wait for events.
  ```lua
  while true do
      local ev = { coroutine.yield() }
      local name = ev[1]
      if name == "touch" then
          local x, y = ev[3], ev[4]
          -- handle click
      elseif name == "key_down" then
          local char, code = ev[3], ev[4]
          -- handle key
      elseif name == "refresh" or name == "screen_resized" then
          -- redraw the whole screen
      end
  end
  ```
- **DON'T call `computer.pullSignal()` directly in your main loop.** Doing so steals signals from NgOS and blocks the `_` / `X` overlay buttons.
- **Avoid long blocking loops.** Always yield regularly inside heavy work so NgOS stays responsive.
- **Note on `coroutine.yield(timeout)`:** In NgOS, the kernel owns the `pullSignal` timeout (`0.05s` while an app is active, `1.0s` while idle on the desktop). Check `computer.uptime()` if you need exact frame or tick intervals—don't assume `coroutine.yield(0.1)` waits exactly `0.1s` or filters by event name.
- **Handle `"refresh"` and `"screen_resized"`:** NgOS sends `"refresh"` when restoring your app from the task switcher or closing overlays. Re-read `gpu.getResolution()` and redraw when either event arrives.

---

## 3. Screen Layout & Reserved Cells
NgOS draws window controls on **row 1, right edge**:
- `w - 1, 1` → `_` (Minimize)
- `w, 1` → `X` (Close)

Draw your app's header/title only up to column **`w - 2`** so it doesn't collide with `_` and `X`.

---

## 4. Theme Colors (`ngos.theme`)
Use the active theme palette instead of hardcoding colors (it adapts to `dark`, `light`, `hacker`, and Tier 2 / Tier 3 color depth):

```lua
local T = ngos.theme
-- Available keys:
-- T.bg, T.header, T.headerText, T.accent, T.text,
-- T.warn, T.err, T.black, T.white, T.gray
```

To fall back nicely when run in plain OpenOS outside NgOS:
```lua
local T = (_G.ngos and _G.ngos.theme) or {
    bg = 0x000000, header = 0x333333, headerText = 0x00FFFF,
    accent = 0x0000FF, text = 0xFFFFFF, warn = 0xFFFF00,
    err = 0xFF0000, black = 0x000000, white = 0xFFFFFF, gray = 0x555555
}
```

---

## 5. Background Timers & Listeners (`require("event")`)
When your app calls `require("event")`, NgOS returns a **per-app proxy** around OpenOS's `event` library:

- Every `event.timer(...)` and `event.listen(...)` callback is wrapped in `pcall`. If it throws an error, NgOS closes your app and shows the normal `App Crashed` screen instead of crashing the whole OS.
- **Minimize (`_`):** Timers and listeners **keep running** while your app is minimized in the task switcher.
- **Close (`X`) or Crash:** NgOS automatically cancels all timers and ignores all listeners registered by that app.
- Apps cannot overwrite `event.onError` through the proxy.

---

## 6. Graceful Cleanup (`ngos.onClose`)
If your app keeps state in shared `_G` (for example `_G.myapp`) or needs to save data / stop hardware when closed, register a cleanup hook with `ngos.onClose(fn)`:

```lua
local event = require("event")
local timerId = event.timer(1, function()
    -- periodic background work
end, math.huge)

if ngos and ngos.onClose then
    ngos.onClose(function()
        event.cancel(timerId)
        _G.myapp = nil
    end)
end
```

`ngos.onClose` is scoped per app, so multiple apps can register their own cleanup hooks without overwriting each other.

> **Important:** Because NgOS shares `_G` across apps, if you cache an object in `_G.myapp` (including a timer handle) and do **not** clear it in `ngos.onClose`, closing your app with `X` will cancel the underlying timer while `_G.myapp.timer` stays truthy—so reopening your app later won't restart the timer unless you clear it on close.

---

## 7. Memory & Stability Tips
- NgOS runs a low-memory watchdog in `kernel.lua`: if `computer.freeMemory()` stays below **16 KB** for two consecutive ticks, NgOS stops the active/most-recent app with a `"Low Memory"` screen to protect the OS.
- Avoid pulling huge tables in a single call (for example, `me.allItems()` or unfiltered `getItemsInNetworkById()` on massive ME networks)—prefer streaming iterators, capping results, and wrapping risky calls in `pcall`.
- Wrap `serialization.unserialize(...)` in `pcall` and validate `type(data) == "table"`.
- Keep global state clean (`local` everything you don't intentionally share).

---

## 8. Store Manifest Format (`manifest.tbl`)
Apps installed via the NgOS App Store use a Lua table manifest:

```lua
{
  version = "1.0.0",
  files = {
    ["app.lua"] = {
      url = "https://raw.githubusercontent.com/<user>/<repo>/main/MyApp/app.lua",
      sha256 = "<sha256>"
    },
    ["lib/helper.lua"] = {
      url = "https://raw.githubusercontent.com/<user>/<repo>/main/MyApp/lib/helper.lua",
      sha256 = "<sha256>"
    }
  },
  -- Optional: extra files installed outside /apps/<AppName>/ (e.g. CLI tools)
  system = {
    ["/usr/bin/myapp.lua"] = {
      url = "https://raw.githubusercontent.com/<user>/<repo>/main/MyApp/cli.lua",
      sha256 = "<sha256>"
    }
  }
}
```

- **Hash normalization:** SHA-256 is computed after stripping `\r` and trailing whitespace (`content:gsub("\r", ""):gsub("%s+$", "")`).
- **Path safety:** Relative paths in `files` cannot start with `/` or contain `..`. Paths in `system` must start with `/`, cannot contain `..`, and cannot target `/ngos/`, `/etc/`, `/boot/`, or `/init.lua`.
- The Store automatically stages updates to `.tmp`, verifies SHA-256 before replacing live files, and removes recorded `system` files on **Uninstall**.

---

## 9. Minimal Starter App
```lua
local component = require("component")
local computer = require("computer")
local event = require("event")

local gpu = component.gpu
local T = ngos.theme
local ticks = 0

local function draw()
    local w, h = gpu.getResolution()
    gpu.setBackground(T.bg)
    gpu.fill(1, 1, w, h, " ")

    gpu.setBackground(T.header)
    gpu.fill(1, 1, w - 2, 1, " ")
    gpu.setForeground(T.headerText)
    gpu.set(2, 1, "MyApp")

    gpu.setBackground(T.bg)
    gpu.setForeground(T.text)
    gpu.set(2, 3, "Ticks: " .. tostring(ticks))
    gpu.set(2, 4, "Free RAM: " .. math.floor(computer.freeMemory() / 1024) .. " KB")
end

local timerId = event.timer(1, function()
    ticks = ticks + 1
    draw()
end, math.huge)

ngos.onClose(function()
    event.cancel(timerId)
end)

draw()

while true do
    local ev = { coroutine.yield() }
    if ev[1] == "refresh" or ev[1] == "screen_resized" then
        draw()
    elseif ev[1] == "touch" then
        draw()
    end
end
```

---

## v2.0.0 Additions

### App Lifecycle Hooks
In addition to `ngos.onClose(fn)`, apps can register optional minimize/restore hooks:

```lua
ngos.onBackground(function()
    -- Called when minimized (_) or replaced by another app
end)

ngos.onForeground(function()
    -- Called when restored from the Task Switcher (^)
end)
```

All hooks run inside `pcall`, so errors won't crash the kernel.

### Native Event Library & Shared `_G`
- Under Fast Boot, NgOS loads **`/ngos/lib/event.lua`** with the standard OpenOS API (`handlers`, `register`, `listen`, `ignore`, `cancel`, `timer`, `pull`, `pullFiltered`, `pullMultiple`, `push`, `onError`) plus `event.nextTimeout()`.
- `Ctrl+Alt+C` pushes an `"interrupted"` event instead of terminating NgOS back to OpenOS.
- Errors inside `event.onError` are routed to the kernel instead of silently written to `/tmp/event.log`.
- **Shared `_G`:** NgOS keeps `_G` shared across apps for compatibility with existing OpenOS code. Still prefer `local` variables to avoid name collisions.

### Lean Config Layer (`/ngos/lib/cfg.lua`)
For small config/state tables, prefer NgOS's built-in sandboxed serializer instead of pulling OpenOS `serialization` into RAM:

```lua
local cfg = require("cfg")
local text = cfg.encode({ volume = 80, muted = false })
local data, err = cfg.decode(text)
```

OpenOS `require("serialization")` remains untouched on disk for apps that specifically need it.

### Lazy-Loaded OpenOS CLI Modules
Under Fast Boot, `io.open()` and `filesystem` no longer preload `shell`, and `tty` is only bound if your app explicitly calls `require("tty")` (or `require("term")` / writes to `io.stdout`). Apps that draw directly with `gpu.set` stay much lighter in RAM.
