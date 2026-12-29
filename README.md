# oc-ngos

NgOS is a lightweight graphical desktop OS built on a **trimmed OpenOS 1.8.9 core** for OpenComputers.

## What's New in v2.0.0
- **Hybrid Fast Boot (`/ngos/system/boot.lua`)** — reuses OpenOS's mature core libraries (`package`, `filesystem`, `buffer`, `io`, `process`, `os`, `component`, `devfs`, `keyboard`) while skipping/lazy-loading the heavy CLI stack (`rc`, `sh`, `shell`, `tty`, `vt100`, `term`, `core/cursor`). Stock OpenOS files on disk stay untouched.
- **One-Tap Fast Boot Toggle** — enable, update, or disable Fast Boot directly from **Settings → 4. Fast Boot** (backed by `/ngos/bin/init_guard.lua` with backup & syntax verification).
- **Protected Recovery Mode** — press **`S`** or **`Shift`** during the 1.5s Fast Boot prompt to enter the stock OpenOS shell. If Boot Guard password protection is enabled, Recovery Mode requires your password first (blocking `Ctrl+Alt+C` bypasses). Exit anytime with `reboot` or `/ngos/system/kernel.lua`.
- **Native Event & Timer Engine (`/ngos/lib/event.lua`)** — OpenOS-compatible API with no per-signal handler-table copying when idle, timer-storm clamping, safe `Ctrl+Alt+C` (`interrupted` signal instead of killing NgOS), no silent `/tmp/event.log` writes, and `nextTimeout()` integration with the kernel.
- **Lean Config Layer (`/ngos/lib/cfg.lua`)** — sandboxed `cfg.decode()` (`load(..., "t", {})`) and deterministic key-sorted `cfg.encode()` used across all NgOS core files (OpenOS `serialization` stays untouched for apps).
- **Term-Free System Tools** — `security.lua`, `updater.lua`, and `gen_digest.lua` draw directly via GPU without pulling `term` into RAM.
- **App Lifecycle Hooks** — `ngos.onClose(fn)`, `ngos.onBackground(fn)`, and `ngos.onForeground(fn)` while keeping shared `_G` intact.

## Core Features
- Desktop launcher, task switcher (`^`), minimize (`_`), and close (`X`) overlay controls.
- App Store (`ngos/bin/store.lua`) with **Install**, **Update**, **Verify**, and **Uninstall**, atomic `.tmp` staging, SHA-256 verification, and optional `system` file support (e.g., `/usr/bin/*`).
- System Updater (`ngos/bin/updater.lua`) with SHA-256 verification against `os_manifest.tbl` (`hashes`) and rollback-safe staging.
- Boot Guard (`ngos/system/security.lua`) verifying **live files on disk** against `/etc/signatures.tbl`, plus salted password protection.
- Hardened kernel (`ngos/system/kernel.lua`) with per-app `event` proxy tracking, background crash isolation, low-memory watchdog, and automatic desktop recovery.
- Theme support (`dark`, `light`, `hacker`) for Tier 2 (16-color) and Tier 3 (24-bit) screens.

## Installing
On an OpenComputers PC with OpenOS and an Internet Card:

```sh
wget -f https://raw.githubusercontent.com/NeuGoga/oc-ngos/main/install.lua /install.lua
/install.lua
```

After installing (or updating to v2.0.0), open **Settings → 4. Fast Boot → Enable Fast Boot** and reboot to switch to trimmed Fast Boot.

## Documentation
- [App Development Guide](docs/APP_DEVELOPMENT.md) — coroutines, `event` timers, lifecycle hooks (`onClose` / `onBackground` / `onForeground`), `cfg`, screen layout, theme colors, memory guidelines, and Store manifests.

## CLI Recovery Tools (Opt-In)
Neither tool modifies `/init.lua` or `/home/.shrc` automatically:

1. **Init Guard / Fast Boot (`/ngos/bin/init_guard.lua`)** — manages `/init.lua` safely with `/init.lua.ngos_bak` backup and `load()` syntax verification:
   ```sh
   /ngos/bin/init_guard.lua status
   /ngos/bin/init_guard.lua fastboot
   /ngos/bin/init_guard.lua install
   /ngos/bin/init_guard.lua uninstall
   ```
2. **Kernel Watchdog (`/ngos/bin/watchdog.lua`)** — runs `kernel.lua` inside an `xpcall` loop with a blue screen offering `[R]` Restart NgOS, `[B]` Reboot PC, or `[S]` OpenOS Shell.
