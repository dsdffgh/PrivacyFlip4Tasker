English | [简体中文](TEST_REPORT.zh-CN.md)

# PrivacyFlip4Tasker Test Report

This document records the **exact operations, preconditions, observed outputs, and findings** from offline regression tests, Google Pixel 9 (Android 16) testing, and OPPO PFEM10 (Android 13 / ColorOS 13) isolated testing for review and reproduction.

---

## 1. Offline Regression Tests (`tests/run_tests.py`)

- **Environment**: Windows + Python 3 + MSYS2 `D:\msys64\usr\bin\sh.exe` + mock command directory prepended to `PATH`
- **Command**: `python .\tests\run_tests.py`
- **Summary**: **22/22 passed** (including `test_20`, `test_21`, `test_22`, and expanded `test_11`)

| Case | Operations Performed | Observed Output |
|---|---|---|
| `test_01_status_parsing_and_dumpsys_caching` | Fixture includes multi-user `sensor_privacy` (`user_id=11` and `user_id=0`), dual-SIM `telephony.registry` (`mActiveDataSubId=2`), and `state: BLE_ON`; run `status` and inspect `dumpsys` call log | `camera=enabled`, `bluetooth=disabled`, `mobile_data=enabled`; each `dumpsys` service is queried **at most once** per invocation |
| `test_02_historical_audio_events_do_not_false_positive` | Inject historical `setMode(MODE_IN_CALL)` and `state:started` under `dumpsys audio` `events:` while current `mMode=0` and all `players:` are `idle` | Reports `media_playing=no` and `microphone=enabled (in_use=no)` without false positives |
| `test_03_crlf_config_and_glob_safety` | Write CRLF (`\r\n`) config with comments and wildcard `Guest*`, then run `lock` | `WIFI_EXEMPT_SSIDS="HomeWiFi,Guest*"` is matched safely; `svc wifi disable` is not called and no glob expansion occurs |
| `test_04_strict_by_app_ownership_and_failure_retention` | Start with BT `OFF`, NFC `ON`, Battery Saver `OFF`; run `lock`, configure mock so disabling Battery Saver fails, then run `unlock` | After `lock`: `BY_APP_BT=0`, `BY_APP_NFC=1`, `BY_APP_BATTERY_SAVER=1`. After `unlock`: BT stays `OFF`, NFC restores and clears `BY_APP_NFC=0`, `BY_APP_BATTERY_SAVER=1` is retained |
| `test_05_unknown_battery_saver_does_not_claim_ownership` | Empty the `Battery saver state machine` section in `dumpsys power`, then run `lock` | `cmd power set-mode 1` is not invoked and `BY_APP_BATTERY_SAVER=0` |
| `test_06_generation_supersede_aborts_stale_lock` | Pre-write unlock generation `2000`, then run `lock --gen 1500` | `calls.log` is empty; stale lock aborts before toggling any switch |
| `test_07_stale_lockdir_reclaimed` | Pre-create `.privacyflip.lock` with a timestamp 120 seconds in the past, then run `lock` | Stale lock is reclaimed, command executes normally, and lock dir is cleaned up on exit |
| `test_08_tasker_native_env_overrides_skip_dumpsys` | Pass `PF_ENV_BT_CONN=1`, `PF_ENV_CHARGING=1`, `PF_ENV_WIFI_CONN=1`, `PF_ENV_WIFI_SSID=TaskerSSID` to `status` | Output uses env overrides and skips `dumpsys connectivity` |
| `test_09_hotspot_exempt_nfc_retry_and_active_recording` | Simulate `ap0 - TetheredState`, NFC bouncing back to `mState=on` once, and active `RecordingActivityMonitor` session | Wi-Fi, Mobile Data, and Airplane Mode are skipped; `cmd nfc disable-nfc` retries >=2 times; Microphone is skipped |
| `test_10_log_rotation_trims_file` | Seed 350 log lines with `MAX_LOG_LINES=300`, run `PF_ENV_LOCKED=0 toggle` | Log file is atomically trimmed to <=205 lines |
| `test_11_tasker_xml_integrity` | Parse `tasker/PrivacyFlip4Tasker.prj.xml` via `ElementTree` | First child is `Project`, `tv="6.7.9"`, `pids`/`tids` match actual Profile/Task IDs, includes `PF_WifiConnected` (`State 160`) and `PF_WatchData` (`Event 2075`, `Global: mobile_data=1`); all `Action 123` nodes live inside `PF_RunShell` with both Root (`arg2=1, arg8=0`) and Shizuku (`arg2=0, arg8=1`) branches; `PF_ApplyNative` covers all 7 native switch action codes with `<se>false</se>`; `PF_Settings` (ID `519`) uses `378` (`List Dialog`) and `360` (`Input Dialog`) with `<se>false</se>` |
| `test_12_oppo_android13_real_dumpsys_formats` | Replay captured OPPO PFEM10 Android 13 snippets (empty `sensor_privacy`, `mIsDataEnabled=[Z@f8df991`, string `mMode=MODE_IN_CALL`, `ducked players piids:`) | Empty `sensor_privacy` returns `enabled`, mobile data falls back to `mobile_data3`, active call/playback are detected, historical events are ignored |
| `test_13_privilege_backend_detection_and_check` | Simulate `uid=0`, `uid=10123+su`, `uid=2000`, `uid=10123` without `su`, and `PRIVILEGE_BACKEND=direct` | Outputs `root`, `root-su`, `shizuku`, `none` (`rc=1`), and `direct` respectively |
| `test_14_reblock_watcher_respects_ownership_and_cap` | Test `BY_APP_WIFI=0`/`BY_APP_NFC=1`, `REBLOCK_RUNS=5` cap, `KEEP_OFF_WHILE_LOCKED=0`, and `unlock` counter reset | Only owned NFC is re-disabled (`REBLOCK_RUNS=1`); skipped at cap or when disabled; `unlock` resets `REBLOCK_RUNS=0` |
| `test_15_tile_state_and_lockscreen_toggle_guard` | Combine `ENABLED=1/0` with/without privilege for `tile-state`, and call `toggle --locked` | Returns `active`/`unavailable`/`inactive`; refuses disabling while locked (`rc=1`) while allowing enabling (`rc=0`) |
| `test_16_pixel9_uppercase_bt_state_header` | Replay Pixel 9 uppercase `Bluetooth Status:\n  State:         ON` header and run `status` | Correctly reports `bluetooth=enabled` |
| `test_17_readback_noop_does_not_claim_ownership` | Enable `nfc_noop` and `sensor_noop` (reproducing ColorOS 13 `rc=0` no-op behavior), run `lock-sensors` and `lock` | `BY_APP_CAMERA=0`, `BY_APP_MIC=0`, and `BY_APP_NFC=0`; no false ownership claimed |
| `test_18_native_plan_commit_skips_shell_and_falls_back` | Run `plan-lock`, simulate native action disabling only Wi-Fi (NFC still on), run `commit-lock`; simulate interrupted `plan-lock` followed by `plan-unlock`/`commit-unlock`; test `ACTION_MODE=shell` | `plan-lock` emits `MODE=native` with zero mutating calls; `commit-lock` skips `svc wifi disable` and claims `BY_APP_WIFI=1`, NFC falls back to `cmd nfc disable-nfc` and claims `BY_APP_NFC=1`; interrupted lock reconciles and restores Wi-Fi; `ACTION_MODE=shell` emits `MODE=shell` |
| `test_19_doctor_readonly_report_and_uninit_tasker_vars` | Seed `WRITE_SECURE_SETTINGS: granted=false` and legacy `enabled=3`, run `doctor`; pass literal uninitialized `PF_ENV_WIFI_SSID="%PF_WIFI_SSID"` to `status` | `doctor` outputs full diagnostics with zero mutating commands (only read-only `cmd nfc help`); `status` falls back to `dumpsys wifi` (`ssid=HomeWiFi`) |
| `test_20_unlock_restores_residual_owned_when_disabled` | Lock with `ENABLED=1` (BT manually OFF, NFC & BS owned), then set `ENABLED=0` and `RESTORE_ONLY_IF_BY_APP=0` and run `plan-unlock`/`commit-unlock`, followed by a second `plan-unlock`/`unlock` | First unlock restores only owned NFC & Battery Saver and leaves unowned BT OFF (`BY_APP_*=0`); second unlock returns `MODE=skip` with zero mutating calls |
| `test_21_battery_saver_skips_when_exempt_app_running` | Set `BATTERY_SAVER_EXEMPT_APPS="com.ollix.fogofworld"`, test `status`/`plan-lock`/`lock` with active `isForeground=true` service vs idle service | Active foreground service reports `bs_exempt_running=yes`, omits `BATTERY_SAVER=enable`, and keeps `BY_APP_BATTERY_SAVER=0`; idle service without `isForeground=true` enables Battery Saver (`BY_APP_BATTERY_SAVER=1`) |
| `test_22_config_menu_action_and_set_subcommands` | Test `config-menu` root & submenus, `config-action` bool/enum toggles and `PROMPT|`, `config-set` valid CSV and invalid key/int inputs | Multi-value previews replace `,` with ` | ` (no broken dialog splits); toggles and cycles persist cleanly; invalid key and non-numeric `LOCK_DELAY` return `rc=2` |

---

## 2. Google Pixel 9 Real-Device Testing

- **Device**: Google Pixel 9 (`tokay`, Android 16)
- **Runtime**: Shizuku (`shizuku_server` running) + Tasker `6.7.9`
- **Initial State**: `wifi=enabled (ssid=HomeWiFi-5G, exempt=yes)`, `bluetooth=disabled`, `mobile_data=enabled`, `location=enabled (in_use=yes)`, `nfc=disabled`, `camera=enabled`, `microphone=enabled`, `airplane_mode=disabled`, `battery_saver=disabled (charging=yes)`

| Item | Operations Performed | Observed Output | Status |
|---|---|---|---|
| Privilege detection | `sh /sdcard/Tasker/scripts/privacyflip.sh check-privilege` | `BACKEND=shizuku`, `PRIVILEGE_OK=1` | OK |
| QS tile & lockscreen guard | `tile-state` → `toggle --locked` → `PF_ENV_LOCKED=0 toggle` → `tile-state` → `toggle --locked` | `active` → refused (`rc=1`, `ENABLED` stayed `1`) → `inactive` → allowed enable while locked (`rc=0`) → `active` | OK |
| Foreground app exemption | Put current `foreground_pkg` into temporary `EXEMPT_APPS`, run `lock-sensors --gen 100` | `camera` stayed `enabled`; `BY_APP_CAMERA` stayed `0` | OK |
| Generation supersede | Run `unlock --gen 9000`, then `lock --gen 8999` while locked | Logged `lock aborted: superseded by unlock gen 9000 >= lock gen 8999`; nothing disabled | OK |
| Wi-Fi exemption & round-trip | 1) `WIFI_EXEMPT_SSIDS="HomeWiFi-5G"` + `lock`; 2) clear exemption, `WIFI_ONLY_IF_UNUSED=0`, `lock` → `unlock` | 1) Wi-Fi stayed `enabled`, `BY_APP_WIFI=0`; 2) `disabled` (`BY_APP_WIFI=1`) → `enabled` (`BY_APP_WIFI=0`) | OK |
| Bluetooth read-back & toggle | Fixed case-sensitive `grep -E '^ *state:'` missing uppercase `State:         ON/OFF` (`f8009ac`), then re-tested | Read `enabled` accurately; manual `OFF` stayed `BY_APP_BT=0` and remained `disabled` after `unlock`; `ON` toggled `disabled` (`BY_APP_BT=1`) | Fixed & OK |
| Mobile Data round-trip | `DATA_DISABLE_ON_LOCK=1`, `DATA_ONLY_IF_UNUSED=0`, `lock` → `unlock` | `disabled` (`BY_APP_DATA=1`) → `enabled` (`BY_APP_DATA=0`) | OK |
| Location round-trip | `LOCATION_DISABLE_ON_LOCK=1`, `LOCATION_ONLY_IF_UNUSED=0`, `lock` → `unlock` | `location_mode=0` (`BY_APP_LOCATION=1`) → `enabled` (`BY_APP_LOCATION=0`) | OK |
| Airplane Mode round-trip | `AIRPLANE_ENABLE_ON_LOCK=1`, `lock` → `unlock` | `enabled` (`BY_APP_AIRPLANE=1`) → `disabled` (`BY_APP_AIRPLANE=0`) | OK |
| Battery Saver policy | 1) `lock` while charging; 2) `dumpsys battery unplug` + `lock` → `unlock`; 3) manual `cmd power set-mode 1` + `unlock`; 4) `dumpsys battery reset` | 1) skipped while charging (`BY_APP_BATTERY_SAVER=0`); 2) enabled (`BY_APP_BATTERY_SAVER=1`) → disabled; 3) manual enable stayed `enabled` | OK |
| Camera / Microphone privacy | Unlocked `cmd sensor_privacy enable 0 camera` → `dumpsys sensor_privacy` → `disable 0 camera`; lock test with `MIC_DISABLE_ON_LOCK=0` | `sensor=2` `state_type` transitioned `2 → 1 → 2`; mic remained `enabled` with default config | OK |
| NFC & `reblock` verification | Temporarily set `ENABLED=0`: `cmd nfc enable-nfc` → lock + `lock` → locked `cmd nfc enable-nfc` → `reblock` → unlock + `unlock` | `mState=off` (`BY_APP_NFC=1`) → `mState=on` → `reblock` set `mState=off` (`REBLOCK_RUNS=1`) → `unlock` restored `mState=on` (`BY_APP_NFC=0`, `REBLOCK_RUNS=0`) | OK |
| `svc nfc enable` comparison | Run legacy `svc nfc enable` while locked | Printed `Killed` (`rc=137`); avoided because API >= 35 prefers `cmd nfc enable-nfc` | Platform quirk avoided |
| Tasker import & smoke test | Import `PrivacyFlip4Tasker.prj.xml`, save/apply, run `PF_Status` and `PF_SetupTile` | All profiles/tasks loaded; `PF_Status` posted notification (`ENABLED=1`); log showed `reblock skipped: KEEP_OFF_WHILE_LOCKED=0` | OK |

### Concurrent Interference Found on Pixel 9

Early BT/NFC tests saw repeated forced disables. `logcat` revealed that the original `io.github.dorumrr.privacyflip` app (PID `13286`), even when suspended by the OS, still had `PrivacyMonitorService` running and issuing `cmd nfc disable-nfc '[persist]'` and `setBluetoothPersistedState(0)`. Freezing it (`enabled=3`, `DISABLED_USER`) resolved the conflict completely.

---

## 3. OPPO PFEM10 Initial Isolated Testing

- **Device**: OPPO `PFEM10` (Android 13 / API 33 / ColorOS 13)
- **Runtime**: ADB shell (`uid=2000`), isolated in `/data/local/tmp/pf4t_oppo_e2e/` without modifying `/sdcard/Tasker/`; `trap` restored all switches and removed temp dir on exit
- **Initial State**: `wifi=enabled (ssid=HomeWiFi-5G)`, `bluetooth=enabled`, `mobile_data=disabled`, `location=enabled (mode=3)`, `nfc=enabled`, `camera=enabled`, `microphone=enabled`, `airplane_mode=disabled`, `battery_saver=disabled (charging=yes)`

| # | Item | Operations Performed | Observed Output | Notes |
|---|---|---|---|---|
| 1 | Privilege & status read | `check-privilege`, `status` | `BACKEND=shizuku`, `PRIVILEGE_OK=1`, `rc=0`; all 9 states read with zero errors (`mobile_data=disabled`, `media_playing=yes`, `location in_use=yes`, `microphone in_use=no`, `foreground_pkg=com.android.settings`) | OK |
| 2 | Tile & lockscreen guard | `tile-state` → `toggle --locked` → `PF_ENV_LOCKED=0 toggle` → `tile-state` → `toggle --locked` | `active` → `LOCKED (unlock to disable)` (`ENABLED=1`) → `inactive` → allowed enable while locked → `active` | OK |
| 3 | Foreground app exemption | Set `EXEMPT_APPS=com.android.settings`, run `lock-sensors --gen 100` | `camera=enabled`, `by_app_cam` untouched; logged `Exempt foreground app active: com.android.settings` | OK |
| 4 | Generation supersede | `unlock --gen 9000`, then `lock --gen 8999` | `bt_after_superseded_lock=enabled`; logged `lock aborted: superseded by unlock gen 9000 >= lock gen 8999` | OK |
| 5 | Camera / Mic (`sensor_privacy`) | Unlocked `lock-sensors --gen 200` → `dumpsys sensor_privacy` → `unlock --gen 201` | `dumpsys sensor_privacy` remained header-only and sensors stayed `enabled`, but old code wrote `by_app_cam=1` / `by_app_mic=1` without read-back | **ColorOS limitation + fixed defect** (read-back added in section 4) |
| 6 | Wi-Fi exemption & round-trip | 1) `WIFI_EXEMPT_SSIDS="HomeWiFi-5G"` + `lock`; 2) clear exemption, `WIFI_ONLY_IF_UNUSED=0`, `lock` → `unlock` | 1) `wifi=enabled`, `by_app_wifi=0`; 2) `disabled` (`by_app_wifi=1`) → `enabled` (`by_app_wifi=0`) | OK |
| 7 | Bluetooth ownership & `reblock` | 1) manual `OFF` + `lock` → `unlock`; 2) `ON` + `lock` → `svc bluetooth enable` → `reblock` → `unlock` | 1) `by_app_bt=0`, stayed `disabled`; 2) `disabled` (`by_app_bt=1`, `reblock_runs=0`) → `enabled` → `disabled` (`reblock_runs=1`) → `enabled` (`by_app_bt=0`, `reblock_runs=0`) | OK |
| 8 | Mobile Data round-trip | `svc data enable` → `lock` → `unlock` | `enabled` → `disabled` (`by_app_data=1`) → `enabled` (`by_app_data=0`) | OK |
| 9 | Location permission restriction | `LOCATION_DISABLE_ON_LOCK=1` + `lock`; direct `settings put secure location_mode 0` | `loc_after_lock=3`, `by_app_loc=0`; direct call threw `SecurityException: writing to settings requires:android.permission.WRITE_SECURE_SETTINGS` | **ColorOS limitation** before enabling "Disable permission monitoring" |
| 10 | NFC command restriction | `NFC_DISABLE_ON_LOCK=1` + `lock`; direct `cmd nfc disable` and `svc nfc disable` | `nfc_after_lock=enabled` but old code set `by_app_nfc=1` on `rc=0`; `cmd nfc disable` printed `No shell command implementation.`; `svc nfc disable` was `Killed` | **ColorOS limitation + fixed defect** (read-back added in section 4) |
| 11 | Airplane Mode round-trip | `AIRPLANE_ENABLE_ON_LOCK=1`, `lock` → `unlock` | `enabled` (`by_app_air=1`) → `disabled` (`by_app_air=0`) | OK |
| 12 | Battery Saver policy | 1) charging `lock`; 2) `dumpsys battery unplug` + `lock` → `unlock`; 3) manual `cmd power set-mode 1` + `unlock`; 4) `dumpsys battery reset` | 1) skipped (`by_app_bs=0`); 2) `enabled` (`by_app_bs=1`) → `disabled` (`by_app_bs=0`); 3) manual enable stayed `enabled` | OK |
| 13 | Final state restoration | `trap restore_all` + `FINAL_SNAPSHOT` | All 9 switches matched initial snapshot | OK |

---

## 4. OPPO PFEM10 Re-Test (Disable Permission Monitoring ON + Native-First Improvements)

- **Device**: OPPO `PFEM10` (Android 13 / API 33 / ColorOS 13) with Developer Options **Disable permission monitoring** enabled
- **Runtime**: Isolated in `/data/local/tmp/pf4t_oppo_e2e/`; `/sdcard/Tasker/` untouched; Bluetooth and NFC explicitly verified back `ON` after completion

| # | Item | Operations Performed | Observed Output | Notes |
|---|---|---|---|---|
| 1 | `doctor` pre-grant check | `sh privacyflip.sh doctor` | `SDK_INT=33`, `UID=2000`, `PRIVILEGE_BACKEND=auto (active=shizuku)`, `SU_BIN=/system/bin/su`, `DUMPSYS_CHECK=ok`, `SENSOR_PRIVACY_PROBE=header_only`, `NFC_CMD_PROBE=no_shell_impl`, `LOCATION_SETTING_READ=3`, `TASKER_WRITE_SECURE_SETTINGS=denied`, `TASKER_SETTINGS_APP=not_installed`, `LEGACY_PRIVACYFLIP_CONFLICT=WARNING_ENABLED` | Caught both missing `WRITE_SECURE_SETTINGS` grant and active original `io.github.dorumrr.privacyflip` on the device |
| 2 | Grant `WRITE_SECURE_SETTINGS` | `pm grant net.dinglisch.android.taskerm android.permission.WRITE_SECURE_SETTINGS`, then re-run `doctor` | `pm_grant_rc=0`; `doctor` reported `TASKER_WRITE_SECURE_SETTINGS=granted` | OK |
| 3 | Location lock/unlock re-test | `ACTION_MODE=shell`, `LOCATION_DISABLE_ON_LOCK=1`, `LOCATION_ONLY_IF_UNUSED=0`, `lock --gen 100` → `unlock --gen 101` | `loc_after_lock=0` (`BY_APP_LOCATION=1`) → `loc_after_unlock=3` (`BY_APP_LOCATION=0`) | Fixed once "Disable permission monitoring" was enabled |
| 4 | Read-back no-op verification | `lock-sensors --gen 200` (camera+mic) → `lock --gen 200` (NFC) | `camera=enabled` (`BY_APP_CAMERA=0`), `microphone=enabled` (`BY_APP_MIC=0`); `nfc=disabled` (`BY_APP_NFC=1`) | Read-back fix prevents false ownership on `sensor_privacy`; NFC was concurrently toggled by the still-enabled legacy PrivacyFlip app |
| 5 | Native-first `plan-*` / `commit-*` | `ACTION_MODE=native`: `plan-lock --gen 300` → `commit-lock --gen 300` (shell fallback) → `plan-unlock --gen 301` → `commit-unlock --gen 301` | `plan-lock` emitted `MODE=native`, `WIFI=disable`, `BT=disable`, `LOCATION=disable`; `commit-lock` set `wifi=disabled (BY_APP_WIFI=1)` and `location=disabled (BY_APP_LOCATION=1)`, while `bluetooth=disabled (BY_APP_BT=0)` and `nfc=disabled (BY_APP_NFC=0)`; `plan-unlock` emitted only owned `WIFI=enable` and `LOCATION=enable`; `commit-unlock` restored both and cleared ownership | OK; Bluetooth and NFC were manually restored afterwards (`state: ON`, `mState=on`) |
| 6 | Wi-Fi toggle stability after freezing legacy app & switching to `cmd wifi set-wifi-enabled` | With legacy app frozen (`enabled=3`) and device rebooted: Part A (`cmd wifi set-wifi-enabled`, `scan_always=1`, 3 cycles); Part B (`scan_always=0`, 2 cycles, verify `wpa_supplicant` stops while off); Part C (`privacyflip.sh lock` → `unlock`, 2 cycles, `AIRPLANE_ENABLE_ON_LOCK=0`) | Part A reconnected in `3s / 3s / 3s` (`COMPLETED`); Part B confirmed `wpa_supplicant_while_off=0` and reconnected in `3s / 3s` (`COMPLETED`); Part C toggled `BY_APP_WIFI=1 → 0` and reconnected in `2s / 2s` (`COMPLETED`); `reason=15` (`4WAY_HANDSHAKE_TIMEOUT`) delta was `0` across all 7 cycles | OK; earlier `reason=15` stall did not recur once legacy concurrent toggles stopped and `cmd wifi set-wifi-enabled` was used |

### ColorOS 13 Wi-Fi Driver / Firmware Caveat Observed During Testing

- **Symptom**: After rapid `svc wifi` + `cmd connectivity airplane-mode` toggles while the legacy `io.github.dorumrr.privacyflip` app was still enabled concurrently, `wlan0` continued to associate normally (`Associated`), then disconnected ~9.4s later with `CTRL-EVENT-DISCONNECTED reason=15` (`4WAY_HANDSHAKE_TIMEOUT`, `locallyGenerated: false`) and entered `NETWORK_SELECTION_TEMPORARY_DISABLED`.
- **Isolation proof**: Cold-restarting `wpa_supplicant` (by disabling `wifi_scan_always_enabled` and Wi-Fi), cycling Airplane Mode, switching from randomized MAC to device MAC, and forgetting/re-entering the Wi-Fi password all still hit `reason=15`; only a full device reboot recovered it, confirming a ColorOS 13 kernel Wi-Fi driver / WLAN firmware EAPOL stall rather than a router or `wpa_supplicant` config issue.
- **Verified mitigations**: Freeze or uninstall the legacy app, keep `AIRPLANE_ENABLE_ON_LOCK=0` and `LOCK_DELAY >= 10`, prefer `cmd wifi set-wifi-enabled` with transition settle (commit `15f6f43`), and optionally disable Wi-Fi scanning (`wifi_scan_always_enabled=0`) so `wlan0` cleanly tears down instead of staying in `ScanOnlyModeState`. Re-testing 7 cycles afterwards yielded 2–3s reconnects and `0` `reason=15` events.

---

## 5. Reproduction & Resolved Items

- **Offline regression tests**:
  ```powershell
  python .\tests\run_tests.py
  ```
- **On-device quick check** (does not overwrite `/sdcard/Tasker/configs/privacyflip.conf`):
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\tools\deploy.ps1 -Serial <DEVICE_SERIAL>
  adb -s <DEVICE_SERIAL> shell "sh /sdcard/Tasker/scripts/privacyflip.sh doctor"
  adb -s <DEVICE_SERIAL> shell "sh /sdcard/Tasker/scripts/privacyflip.sh status"
  ```
- **Resolved defects from earlier OPPO testing**:
  - `cmd_lock_sensors()`, `cmd_lock()`, `cmd_unlock()`, and `cmd_reblock()` now verify state transitions via `verify_state` before claiming or clearing `BY_APP_*`.
  - Added `Custom Setting` (`Global: mobile_data`) watcher, read-only `doctor` self-check, native-first `plan-*`/`commit-*` flow, and Tasker `%PF_USE_ROOT` Root mode toggle.
