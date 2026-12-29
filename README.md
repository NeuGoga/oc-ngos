# oc-ngos

NgOS is a lightweight graphical desktop shell for OpenComputers (built on top of OpenOS).

## Features (v1.1.5)
- Desktop launcher, task switcher (`^`), minimize (`_`), and close (`X`) overlay controls.
- App Store (`ngos/bin/store.lua`) with **Install**, **Update**, **Verify**, and **Uninstall**, atomic `.tmp` staging, SHA-256 checks, and optional `system` file support (e.g., `/usr/bin/*`).
- System Updater (`ngos/bin/updater.lua`) with SHA-256 verification against `os_manifest.tbl` (`hashes`) and rollback-safe staging.
- Boot Guard (`ngos/system/security.lua`) verifying **live files on disk** against `/etc/signatures.tbl`, plus salted password protection.
- Hardened kernel (`ngos/system/kernel.lua`) with per-app `event` proxy tracking, background crash isolation, low-memory watchdog, `ngos.onClose` hook, and automatic desktop recovery.
- Theme support (`dark`, `light`, `hacker`) for Tier 2 (16-color) and Tier 3 (24-bit) screens.

## Installing
On an OpenComputers PC with OpenOS and an Internet Card:

```sh
wget -f https://raw.githubusercontent.com/NeuGoga/oc-ngos/main/install.lua /install.lua
/install.lua
```

## Documentation
- [App Development Guide](docs/APP_DEVELOPMENT.md) — coroutines, `event` timers, `ngos.onClose`, screen layout, theme colors, memory guidelines, and Store manifests.

## Optional Crash Recovery (Blue Screen / Init Guard)
Two opt-in recovery tools are included (neither modifies `/init.lua` or `/home/.shrc` automatically):

1. **OpenOS Init Guard (`/ngos/bin/init_guard.lua`)** — backs up `/init.lua` to `/init.lua.ngos_bak` and wraps it with a raw-GPU blue screen that reboots cleanly if OpenOS itself ever crashes:
   ```sh
   /ngos/bin/init_guard.lua status
   /ngos/bin/init_guard.lua install
   /ngos/bin/init_guard.lua uninstall
   ```
2. **Kernel Watchdog (`/ngos/bin/watchdog.lua`)** — runs `kernel.lua` inside an `xpcall` loop with a blue screen offering `[R]` Restart NgOS, `[B]` Reboot PC, or `[S]` OpenOS Shell.
   *(Note: if you point `/home/.shrc` at `/ngos/bin/watchdog.lua`, remember to run `/ngos/bin/gen_digest.lua` or update your `/etc/signatures.tbl` hash for `/home/.shrc` so Boot Guard doesn't flag the change.)*
