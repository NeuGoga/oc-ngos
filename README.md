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
