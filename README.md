English | [简体中文](README.zh-CN.md)

# PrivacyFlip4Tasker

A migration of [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip) (MIT) core lock/unlock privacy automation into a hybrid **Tasker 6.7+ native contexts & actions + Shizuku/Root POSIX shell engine**. Designed for users who already run Tasker and Shizuku and want centralized lock-screen control without multiple apps fighting over radios and sensors.

## Responsibility Split

- **Tasker (native contexts & actions)**: `Display Off`, `Display Unlocked`, unlocked wake (`Display On` + `%KEYG ~ off`), Wi-Fi connection & SSID (`%PF_WIFI_CONN` / `%PF_WIFI_SSID`), Bluetooth connected state (`%PF_BT_CONN`), charging state (`%PF_CHARGING`), Mobile Data watcher (`Custom Setting: Global mobile_data`), configurable lock delay (`%PF_LOCK_DELAY`), native switch actions (`PF_ApplyNative`), and task cancellation on unlock.
- **Shell engine (`scripts/privacyflip.sh`, Shizuku default with optional Root)**: Dispatched centrally through `PF_RunShell` (set `%PF_USE_ROOT=1` or run `PF_ToggleRootMode` to route through Root). Handles two-phase `plan-*` / `commit-*` orchestration, unified read-back verification (`verify_state`), Android 12+ `cmd sensor_privacy`, hotspot/location/active-media/recording detection, shell fallback when native actions fail, and read-only diagnostics (`doctor`).

## Feature Parity & Limitations

| Feature | Status | Notes |
|---|---|---|
| Wi-Fi disable on lock / restore on unlock | Implemented | Hotspot exemption + `WIFI_EXEMPT_SSIDS` allowlist |
| Bluetooth disable on lock / restore on unlock | Implemented | Prefers Tasker native `BT Connected` state; handles `BLE_ON` and uppercase `State:` |
| Mobile Data disable on lock / restore on unlock | Implemented | Dual-SIM `mActiveDataSubId`, hotspot skip, active media skip, OPPO `[Z@...` fallback |
| Location disable on lock / restore on unlock | Implemented | Ported `dumpsys appops` detection from upstream `ConnectionStateChecker.kt` |
| NFC disable on lock / restore on unlock | Implemented | Android 15+ uses `cmd nfc`; optional auto-retry (up to 3 attempts) |
| Camera / Microphone sensor privacy | Implemented | Android 12+ `cmd sensor_privacy`; **mic disable defaults to off** to protect active recordings |
| Airplane Mode / Battery Saver | Implemented | Skips Battery Saver while charging or when a `BATTERY_SAVER_EXEMPT_APPS` app is actively running (foreground or foreground service, e.g. `com.ollix.fogofworld`); `BATTERY_SAVER_PAUSE_ALL_APPS` controls whether background apps are paused (`battery_saver_constants`) and restores prior OEM constants on unlock |
| Strict `BY_APP_*` ownership & `ENABLED=0` residual restore | Implemented | `RESTORE_ONLY_IF_BY_APP=1` by default; keeps ownership flag if restoration fails. Even after toggling `ENABLED=0`, the next unlock still restores residual features previously owned by this tool (`has_any_owned_feature`) |
| Mutex, generation supersede & atomic writes | Implemented | `mkdir` mutex (60s stale reclaim) + `PF_ENV_GEN` supersede + `tmp + mv -f` |
| `Keep Off While Locked` (`ReblockWatcher`) | Implemented | Opt-in (`KEEP_OFF_WHILE_LOCKED=0`); 6 system broadcast profiles + `Custom Setting (Global: mobile_data)`, 2s debounce, only re-blocks `BY_APP_*=1`, capped at `MAX_REBLOCKS_PER_LOCK=5` |
| Native-first actions + Shell fallback | Implemented | Default `ACTION_MODE="native"`: `plan-*` → `PF_ApplyNative` (`425`/`294`/`433`/`905`/`317`/`333`/`175`) → `commit-*` read-back & fallback. Set `ACTION_MODE="shell"` to run shell only |
| Read-back verification & `doctor` self-check | Implemented | `verify_state` confirms state transitions before claiming/clearing `BY_APP_*`; read-only `doctor` (`PF_Doctor`) checks permissions, ROM quirks, and legacy app conflicts |
| Multi-backend privilege & Root switch | Implemented | `PRIVILEGE_BACKEND`: `auto` (`root` > `root-su` > `shizuku`) / `root` / `shizuku` / `direct`. In Tasker, run `PF_ToggleRootMode` (`%PF_USE_ROOT`). Dhizuku requires Java Binder APIs and is unsupported in pure shell |
| Quick Settings tile & lockscreen guard | Implemented | `PF_SetupTile` / `PF_SyncTile` binds Tasker Tile #2 (`active` / `inactive` / `unavailable`); refuses disabling protection while locked (`--locked`) |
| Interactive Tasker settings menu (`PF_Settings`) | Implemented | Run `PF_Settings` in Tasker (`List Dialog` + `Input Dialog`) to browse and edit every key in `privacyflip.conf`, toggle Root/Shizuku (`%PF_USE_ROOT`), and update `%PF_LOCK_DELAY` without touching files |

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
- `tests/run_tests.py` — 22 offline regression tests (caching, CRLF, ownership, `ENABLED=0` residual restore, supersede, no-op read-back, native plan/commit, Battery Saver running-app exemption, `doctor`, `config-*`, and XML integrity)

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

- **Google Pixel 9 (Android 16, Shizuku + Tasker 6.7.9)**: All 9 toggles, exemptions, generation supersede, lockscreen guard, `reblock`, charging/manual protection, and Tasker import verified. Note: freeze or uninstall the original `io.github.dorumrr.privacyflip` app to prevent concurrent radio fighting.
- **OPPO PFEM10 (Android 13 / ColorOS 13, isolated ADB shell tests)**: With **Disable permission monitoring** enabled and `WRITE_SECURE_SETTINGS` granted to Tasker, Location (`location_mode` 3↔0), Wi-Fi, Bluetooth, Mobile Data, Airplane Mode, Battery Saver, native-first `plan-*`/`commit-*`, and read-only `doctor` all work as expected. Read-back verification prevents false `BY_APP_*` ownership on ColorOS `sensor_privacy` no-ops, and `doctor` automatically warns if the original app is still enabled.

## License

Licensed under the [MIT License](LICENSE). Design and status-parsing concepts adapted from [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip) (Copyright (c) 2025 Doru Moraru).
