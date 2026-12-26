English | [简体中文](README.zh-CN.md)

# PrivacyFlip4Tasker

A migration of [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip) (MIT) core lock/unlock privacy automation into a hybrid **Tasker 6.7+ native contexts & actions + Shizuku/Root POSIX shell engine**. Designed for users who already run Tasker and Shizuku and want centralized lock-screen control without multiple apps fighting over radios and sensors.

## Responsibility Split

- **Tasker (native contexts & actions)**: `Display Off`, `Display Unlocked`, unlocked wake (`Display On` + `%KEYG ~ off`), Wi-Fi connection & SSID (`%PF_WIFI_CONN` / `%PF_WIFI_SSID`), Bluetooth connected state (`%PF_BT_CONN`), charging state (`%PF_CHARGING`), Mobile Data watcher (`Custom Setting: Global mobile_data`), configurable lock delay (`%PF_LOCK_DELAY`), native switch actions (`PF_ApplyNative`), and task cancellation on unlock.
- **Shell engine (`scripts/privacyflip.sh`, Shizuku default with optional Root)**: Dispatched centrally through `PF_RunShell` (privileged) and `PF_RunLocalShell` (UI/config). `privacyflip.sh` is the core state machine and system-control engine: it safely parses `privacyflip.conf` / `privacyflip.state`, runs two-phase `plan-*` / `commit-*` orchestration with `PLAN_ID` + `PF_ENV_GEN` validation, enforces `mkdir` + owner-token mutual exclusion, performs tri-state `Only If Unused` checks (`active` / `inactive` / `unknown` fail-safe), evaluates per-app scoped exemptions (`@fg` / `@run`, `bs_wl`, and `location_mode=0` GPS protection), toggles Android 12+ `cmd sensor_privacy`, falls back when Tasker native actions fail, verifies every state change via read-back (`verify_state`), and serves the `PF_Settings` / `PF_ExemptPicker` UI menus and `doctor` diagnostics.

## Feature Parity & Limitations

| Feature | Status | Notes |
|---|---|---|
| Wi-Fi disable on lock / restore on unlock | Implemented | Hotspot exemption + `WIFI_EXEMPT_SSIDS` allowlist |
| Bluetooth disable on lock / restore on unlock | Implemented | Prefers Tasker native `BT Connected` state; handles `BLE_ON` and uppercase `State:` |
| Mobile Data disable on lock / restore on unlock | Implemented | Dual-SIM `mActiveDataSubId`, hotspot skip, active media skip, OPPO `[Z@...` fallback |
| Location disable on lock / restore on unlock | Implemented | Ported `dumpsys appops` detection from upstream `ConnectionStateChecker.kt` |
| NFC disable on lock / restore on unlock | Implemented | Android 15+ uses `cmd nfc`; optional auto-retry (up to 3 attempts) |
| Camera / Microphone sensor privacy | Implemented | Android 12+ `cmd sensor_privacy`; **mic disable defaults to off** to protect active recordings |
| Airplane Mode / Battery Saver | Implemented | Skips Battery Saver while charging (configurable via `BATTERY_SAVER_SKIP_WHEN_CHARGING=1`) or when `BATTERY_SAVER_EXEMPT_APPS` is running. Supports `BATTERY_SAVER_ALWAYS_WHITELIST_APPS` (`deviceidle whitelist`), dynamic per-app `bs_wl` temporary whitelist, `location_mode=0` GPS protection for location-exempt apps, `BATTERY_SAVER_PAUSE_ALL_APPS` (`battery_saver_constants` restore on unlock), and Pixel Extreme Battery Saver (`Flipendo`) warning |
| Immediate screen lock (`Instantly`) | Implemented | `LOCK_TRIGGER_MODE="auto"` + `SCREEN_LOCK_IMMEDIATE_COMPAT=1` support immediate keyguard locks; locked-screen `get_foreground_pkg()` falls back to `mFocusedApp` / `topDisplayFocusedRootTask` / `mLastPausedActivity` on Android 17 |
| Scoped per-app feature exemptions | Implemented | `APP_FEATURE_EXEMPTIONS` supports `pkg@fg:feat1+feat2` (foreground only) and `pkg@run:feat1+feat2` (foreground or active FGS), including `bs_wl` (per-app Battery Saver whitelist while keeping Battery Saver ON globally) |
| Strict `BY_APP_*` ownership & `ENABLED=0` residual restore | Implemented | `RESTORE_ONLY_IF_BY_APP=1` by default; keeps ownership flag if restoration fails; `STATE_BOOT_ID` reconciliation clears stale ownership after reboot. Even after toggling `ENABLED=0`, the next unlock restores residual features owned by this tool |
| Mutex, `PLAN_ID`/gen supersede & atomic writes | Implemented | Owner-token + dead-PID `mkdir` mutex + `PF_ENV_GEN` supersede + `PLAN_ID` validation (no implicit fallback on mismatch) + `tmp + mv -f` |
| Tri-state `Only If Unused` checks | Implemented | Distinguishes `active`, `inactive`, and `unknown`; skips safely with `[WARN]` when `dumpsys` output is missing or unrecognized |
| `Keep Off While Locked` (`ReblockWatcher`) | Implemented | Opt-in (`KEEP_OFF_WHILE_LOCKED=0`); 6 system broadcast profiles + `Custom Setting (Global: mobile_data)`, 2s debounce, `PF_OnReblock` early-exit guard when disabled, capped at `MAX_REBLOCKS_PER_LOCK=5` |
| Native-first actions + Shell fallback | Implemented | Default `ACTION_MODE="native"`: `plan-*` → `PF_ApplyNative` (`425`/`294`/`433`/`905`/`317`/`333`/`175`) → `commit-*` read-back & fallback. Set `ACTION_MODE="shell"` to run shell only |
| Read-back verification & `doctor` self-check | Implemented | `verify_state` confirms state transitions before claiming/clearing `BY_APP_*`; read-only `doctor` (`PF_Doctor`) checks permissions, ROM quirks, and legacy app conflicts |
| Multi-backend privilege & Root switch | Implemented | `PRIVILEGE_BACKEND`: `auto` (`root` > `root-su` > `shizuku`) / `root` / `shizuku` / `direct`. In Tasker, run `PF_ToggleRootMode` (`%PF_USE_ROOT`). Dhizuku requires Java Binder APIs and is unsupported in pure shell |
| Quick Settings tile & lockscreen guard | Implemented | `PF_SetupTile` / `PF_SyncTile` binds Tasker Tile #2 (`active` / `inactive` / `unavailable`); refuses disabling protection while locked (`--locked`) |
| Interactive UI (`PF_Settings` / `PF_ExemptPicker`) & `PF_Bootstrap` | Implemented | `PF_Settings` provides one-tap `ENABLED` toggle, full config browser, and `PF_ExemptPicker` graphical app/scope/feature picker; `PF_Bootstrap` auto-downloads `privacyflip.sh` and `privacyflip.conf` on first TaskerNet import |

## Engineering Improvements

- Per-service `dumpsys` caching into a temp directory removes duplicate queries and avoids `ARG_MAX` / `Argument list too long` failures on Android `mksh`.
- `load_config()` and `load_state()` use a whitelisted, CRLF-tolerant `KEY=VALUE` parser with no code execution; `csv_contains()` disables globbing.
- `is_media_playing()` and `is_mic_in_use()` inspect only active `players:` / `RecordingActivityMonitor` sections and `mAudioModeOwner`, ignoring historical `events:` logs.
- Logs exceeding `MAX_LOG_LINES` (default `300`) are atomically trimmed to the latest 200 lines.
- Includes `PF_DisplayOnUnlocked` (`Display On` + `%KEYG ~ off`) so Smart Lock / unlocked wake properly triggers unlock restoration.

## Repository Layout

- `scripts/privacyflip.sh` — Core POSIX `sh` engine (Android `toybox`/`mksh` compatible)
- `config/privacyflip.conf.example` — Sanitized configuration template
- `config/privacyflip.conf` — Default configuration (no personal SSIDs)
- `tasker/PrivacyFlip4Tasker.prj.xml` — Tasker 6.7.9 project (`PrivacyFlip`)
- `tools/deploy.ps1` — ADB deployment helper with smoke check
- `tests/run_tests.py` — 32 offline regression tests (caching, CRLF, ownership, `ENABLED=0` residual restore, supersede, `PLAN_ID` validation, mutex owner token, tri-state `Only If Unused`, `run_priv` quoting & config validation, `boot_id` reconciliation, immediate lock compat, scoped `@fg`/`@run` + `bs_wl` exemptions, locked-screen foreground fallback, `location_mode=0` GPS preservation, `doctor`, `config-*`, and XML integrity)

## Deployment & Configuration

1. Push scripts, config, and Tasker project to your device (`-ForceConfig` overwrites an existing config on device):

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\tools\deploy.ps1 -Serial <DEVICE_SERIAL>
   ```

2. In Tasker, long-press any project tab at the bottom → **Import Project** → pick `Tasker/projects/PrivacyFlip4Tasker.prj.xml` → tap the checkmark to **save & apply**.
3. To allow Tasker native actions to change secure/global settings (location, airplane mode, battery saver), grant `WRITE_SECURE_SETTINGS` via ADB. On ColorOS / Realme UI devices, enable **Disable permission monitoring** in Developer Options first:

   ```powershell
   adb shell pm grant net.dinglisch.android.taskerm android.permission.WRITE_SECURE_SETTINGS
   ```

4. Customize settings directly in Tasker by running **`PF_Settings`**, or edit `/sdcard/Tasker/configs/privacyflip.conf` (`ACTION_MODE`, `WIFI_EXEMPT_SSIDS`, `EXEMPT_APPS`, `BATTERY_SAVER_EXEMPT_APPS`, `BATTERY_SAVER_PAUSE_ALL_APPS`, `MIC_DISABLE_ON_LOCK`, `KEEP_OFF_WHILE_LOCKED`, `MAX_REBLOCKS_PER_LOCK`, `PRIVILEGE_BACKEND`, plus per-feature `*_DISABLE_ON_LOCK`, `*_ENABLE_ON_UNLOCK`, `*_ONLY_IF_UNUSED`, `*_ONLY_IF_NOT_ENABLED`). Note: `PF_PowerState` only tracks charging state and `PF_WatchPowerSave` only watches reblock; to disable lock-screen Battery Saver (which pauses background apps), turn off `BATTERY_SAVER_ENABLE_ON_LOCK`. Lock delay is controlled by Tasker variable `%PF_LOCK_DELAY` (seconds, default `10`).
5. To switch Tasker shell execution between Shizuku and Root, run `PF_ToggleRootMode` (`%PF_USE_ROOT`), or set `PRIVILEGE_BACKEND="root"` in config. Run `PF_Doctor` (or `sh /sdcard/Tasker/scripts/privacyflip.sh doctor`) anytime for a read-only diagnostic check.
6. For Quick Settings control, run `PF_SetupTile` once in Tasker and add **Tasker Tile #2** to your Quick Settings panel.

## Offline Tests

```powershell
python .\tests\run_tests.py
```

## Tested Devices & Platform Caveats

Detailed operations, preconditions, and observed outputs are documented in [docs/TEST_REPORT.md](docs/TEST_REPORT.md).

- **Google Pixel 9 (Android 16/17, Shizuku + Tasker 6.7.9)**: All 9 toggles, `Instantly` screen lock compatibility, scoped `@fg`/`@run` + `bs_wl` exemptions, `location_mode=0` GPS preservation, generation supersede, lockscreen guard, `reblock`, and Tasker import verified. **Important Pixel caveat**: Pixel **Extreme Battery Saver** (`com.google.android.flipendo`) suspends apps independently of Android's `deviceidle whitelist` and cannot be overridden by UID 2000/Shizuku. Use **Standard Battery Saver** (recommended — `BATTERY_SAVER_PAUSE_ALL_APPS=1` already enforces `force_all_apps_standby=true` while honoring whitelists) or manually add exempt apps to Extreme Battery Saver *Essential apps*. Also freeze or uninstall the original `io.github.dorumrr.privacyflip` app to prevent concurrent radio fighting.
- **OPPO PFEM10 (Android 13 / ColorOS 13, isolated ADB shell tests)**: With **Disable permission monitoring** enabled and `WRITE_SECURE_SETTINGS` granted to Tasker, Location (`location_mode` 3↔0), Wi-Fi, Bluetooth, Mobile Data, Airplane Mode, Battery Saver, native-first `plan-*`/`commit-*`, and read-only `doctor` all work as expected. Read-back verification prevents false `BY_APP_*` ownership on ColorOS `sensor_privacy` no-ops, and `doctor` automatically warns if the original app is still enabled.

## License

Licensed under the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE) (`LicenseRef-MITNC-1.0`). Design and status-parsing concepts adapted from [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip) (MIT, Copyright (c) 2025 Doru Moraru).
