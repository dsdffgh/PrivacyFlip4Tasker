[English](TEST_REPORT.md) | 简体中文

# PrivacyFlip4Tasker 测试报告

本文档记录 `PrivacyFlip4Tasker` 在离线回归测试、Pixel 9（Android 16）与 OPPO PFEM10（Android 13 / ColorOS 13）真机测试中的**具体操作、前置条件、实际观测输出与发现的问题**，供逐项审核和复现。

---

## 一、离线回归测试（`tests/run_tests.py`）

- **执行环境**：Windows + Python 3 + MSYS2 `D:\msys64\usr\bin\sh.exe` + mock 命令目录（注入 `PATH`）
- **复现命令**：`python .\tests\run_tests.py`
- **结果汇总**：**22/22 通过**（含 `test_20`、`test_21`、`test_22` 新增测试及扩展后的 `test_11`）

| 用例 | 执行操作 | 实际观测结果 |
|---|---|---|
| `test_01_status_parsing_and_dumpsys_caching` | 构造多用户 `sensor_privacy`（含 `user_id=11` 与 `user_id=0`）、双卡 `telephony.registry`（`mActiveDataSubId=2`）、`state: BLE_ON`，运行 `status` 并统计 `dumpsys` 调用日志 | `camera=enabled`、`bluetooth=disabled`、`mobile_data=enabled`，且每个 `dumpsys` 服务在单次调用中仅被查询 **1 次** |
| `test_02_historical_audio_events_do_not_false_positive` | 在 `dumpsys audio` 的历史 `events:` 中注入 `setMode(MODE_IN_CALL)` 与 `state:started`，但当前 `mMode=0`、`players:` 全为 `idle` | 输出 `media_playing=no`、`microphone=enabled (in_use=no)`，未被历史日志误导 |
| `test_03_crlf_config_and_glob_safety` | 写入带 `\r\n` 换行符、`#` 注释和 `Guest*` 通配符的配置，执行 `lock` | `WIFI_EXEMPT_SSIDS="HomeWiFi,Guest*"` 被正确识别，未触发 `svc wifi disable`，且未发生通配符展开 |
| `test_04_strict_by_app_ownership_and_failure_retention` | 锁屏前 BT 为 `OFF`、NFC 为 `ON`、Battery Saver 为 `OFF`；`lock` 后设置 mock 令关闭 Battery Saver 失败，再执行 `unlock` | `lock` 后 `BY_APP_BT=0`、`BY_APP_NFC=1`、`BY_APP_BATTERY_SAVER=1`；`unlock` 后 BT 保持关闭未误开、NFC 恢复并清零、`BY_APP_BATTERY_SAVER` 保留为 `1` |
| `test_05_unknown_battery_saver_does_not_claim_ownership` | 将 `dumpsys power` 的 `Battery saver state machine` 段清空，执行 `lock` | 未调用 `cmd power set-mode 1`，且 `BY_APP_BATTERY_SAVER=0` |
| `test_06_generation_supersede_aborts_stale_lock` | 预先写入解锁世代号 `2000`，再运行 `lock --gen 1500` | `calls.log` 为空，旧世代 `lock` 在执行任何关闭动作前立即中止 |
| `test_07_stale_lockdir_reclaimed` | 预先创建时间戳为 120 秒前的 `.privacyflip.lock` 目录，运行 `lock` | 过期锁被回收、命令正常执行并在退出时清理锁目录 |
| `test_08_tasker_native_env_overrides_skip_dumpsys` | 传入 `PF_ENV_BT_CONN=1`、`PF_ENV_CHARGING=1`、`PF_ENV_WIFI_CONN=1`、`PF_ENV_WIFI_SSID=TaskerSSID` 运行 `status` | 输出采用环境变量值，且未调用 `dumpsys connectivity` |
| `test_09_hotspot_exempt_nfc_retry_and_active_recording` | 模拟 `ap0 - TetheredState`、NFC 首次关闭被弹回 `mState=on`、`RecordingActivityMonitor` 活跃录音 | Wi-Fi/移动数据/飞行模式均未关闭；`cmd nfc disable-nfc` 被执行 >=2 次完成重试；麦克风跳过关闭 |
| `test_10_log_rotation_trims_file` | 预置 350 行日志文件，设置 `MAX_LOG_LINES=300` 运行 `PF_ENV_LOCKED=0 toggle` | 日志被裁剪至 <=205 行 |
| `test_11_tasker_xml_integrity` | 用 `ElementTree` 解析 `tasker/PrivacyFlip4Tasker.prj.xml` | 首节点为 `Project`，`tv="6.7.9"`，`pids`/`tids` 与实际 Profile/Task 一致，含 `PF_WifiConnected`（`State 160`）与 `PF_WatchData`（`Event 2075`, `Global: mobile_data=1`）；所有 `Action 123` 均集中在 `PF_RunShell` 并同时提供 Root（`arg2=1, arg8=0`）与 Shizuku（`arg2=0, arg8=1`）分支；`PF_ApplyNative` 覆盖全部 7 个原生开关动作码且均带 `<se>false</se>`；`PF_Settings`（ID `519`）使用 `378`（`List Dialog`）与 `360`（`Input Dialog`）且均带 `<se>false</se>` |
| `test_12_oppo_android13_real_dumpsys_formats` | 回放 OPPO PFEM10 Android 13 真实片段（空 `sensor_privacy`、`mIsDataEnabled=[Z@f8df991`、字符串枚举 `mMode=MODE_IN_CALL`、`ducked players piids:`） | 空 `sensor_privacy` 返回 `enabled`，移动数据回退读取 `mobile_data3`，活跃通话与活跃播放正确识别，历史日志不误判 |
| `test_13_privilege_backend_detection_and_check` | 分别模拟 `uid=0`、`uid=10123+su`、`uid=2000`、`uid=10123` 无 `su` 及 `PRIVILEGE_BACKEND=direct` | 依次输出 `root`、`root-su`、`shizuku`、`none`（`rc=1`）、`direct` |
| `test_14_reblock_watcher_respects_ownership_and_cap` | 测试 `BY_APP_WIFI=0`/`BY_APP_NFC=1`、`REBLOCK_RUNS=5` 达上限、`KEEP_OFF_WHILE_LOCKED=0`、`unlock` 重置计数 | 仅重关 `BY_APP_NFC=1` 的 NFC，`REBLOCK_RUNS` 增至 `1`；达上限或关闭开关时不执行；`unlock` 后重置为 `0` |
| `test_15_tile_state_and_lockscreen_toggle_guard` | 组合 `ENABLED=1/0`、有/无权限运行 `tile-state`，以及在 `--locked` 下调用 `toggle` | `tile-state` 分别返回 `active`/`unavailable`/`inactive`；锁屏时拒绝关闭 `ENABLED=1`（`rc=1`）但允许开启 `ENABLED=0`（`rc=0`） |
| `test_16_pixel9_uppercase_bt_state_header` | 回放 Pixel 9 `Bluetooth Status:\n  State:         ON` 大写头部，运行 `status` | 正确识别 `bluetooth=enabled`（修复前漏匹配） |
| `test_17_readback_noop_does_not_claim_ownership` | 开启 `nfc_noop` 与 `sensor_noop`（复现 ColorOS 13 退出码为 `0` 但未实际切换），执行 `lock-sensors` 与 `lock` | `BY_APP_CAMERA=0`、`BY_APP_MIC=0`、`BY_APP_NFC=0`，不再误认领所有权 |
| `test_18_native_plan_commit_skips_shell_and_falls_back` | 先执行 `plan-lock`，模拟原生动作仅关闭 Wi-Fi（NFC 仍开启），再执行 `commit-lock`；另模拟 `plan-lock` 后被解锁打断并执行 `plan-unlock`/`commit-unlock`；最后测试 `ACTION_MODE=shell` | `plan-lock` 输出 `MODE=native` 且不触发任何写命令；`commit-lock` 跳过 `svc wifi disable` 并记 `BY_APP_WIFI=1`，NFC 回退执行 `cmd nfc disable-nfc` 并记 `BY_APP_NFC=1`；中断态解锁自动对账并恢复 Wi-Fi；`ACTION_MODE=shell` 时输出 `MODE=shell` |
| `test_19_doctor_readonly_report_and_uninit_tasker_vars` | 预置 `WRITE_SECURE_SETTINGS: granted=false` 与原版 `enabled=3` mock 输出运行 `doctor`；再传入未初始化字面量 `PF_ENV_WIFI_SSID="%PF_WIFI_SSID"` 运行 `status` | `doctor` 输出完整诊断且无任何写命令（仅允许只读 `cmd nfc help`）；`status` 自动回退解析 `dumpsys wifi` 得到 `ssid=HomeWiFi` |
| `test_20_unlock_restores_residual_owned_when_disabled` | `ENABLED=1` 锁屏（BT 手动关闭、NFC 与省电归本工具所有），再设 `ENABLED=0` 与 `RESTORE_ONLY_IF_BY_APP=0` 运行 `plan-unlock`/`commit-unlock`，随后二次执行 `plan-unlock`/`unlock` | 首次解锁仅恢复已认领的 NFC 与省电模式并清零，未误开手动关闭的 BT；二次解锁返回 `MODE=skip` 且无写命令 |
| `test_21_battery_saver_skips_when_exempt_app_running` | 设置 `BATTERY_SAVER_EXEMPT_APPS="com.ollix.fogofworld"`，分别模拟含 `isForeground=true` 与不含 `isForeground=true` 的服务运行 `status`/`plan-lock`/`lock` | 活跃前台服务时显示 `bs_exempt_running=yes`，跳过 `BATTERY_SAVER=enable` 并保持 `BY_APP_BATTERY_SAVER=0`；无前台服务时正常开启省电并记 `BY_APP_BATTERY_SAVER=1` |
| `test_22_config_menu_action_and_set_subcommands` | 测试 `config-menu` 主/子菜单、`config-action` 布尔/枚举切换与 `PROMPT|`、`config-set` 合法列表与非法键/数字校验 | 多值预览将 `,` 替换为 ` | ` 避免对话框错位切分；切换与写入均正确持久化；非法键与非整数 `LOCK_DELAY` 返回 `rc=2` |

---

## 二、Pixel 9 真机测试明细

- **设备信息**：Google Pixel 9（`tokay`，Android 16）
- **运行方式**：Shizuku（`shizuku_server` 运行中）+ Tasker `6.7.9`
- **初始状态**：`wifi=enabled (ssid=HomeWiFi-5G, exempt=yes)`、`bluetooth=disabled`、`mobile_data=enabled`、`location=enabled (in_use=yes)`、`nfc=disabled`、`camera=enabled`、`microphone=enabled`、`airplane_mode=disabled`、`battery_saver=disabled (charging=yes)`

| 测试项 | 执行操作 | 实际观测结果 | 结论 |
|---|---|---|---|
| 特权后端检测 | `sh /sdcard/Tasker/scripts/privacyflip.sh check-privilege` | 输出 `BACKEND=shizuku`、`PRIVILEGE_OK=1` | 正常 |
| 磁贴状态与锁屏防误关 | `tile-state` → `toggle --locked` → `PF_ENV_LOCKED=0 toggle` → `tile-state` → `toggle --locked` | `active` → 拒绝关闭（`rc=1`，`ENABLED` 保持 `1`）→ `inactive` → 锁屏允许开启（`rc=0`）→ `active` | 正常 |
| 前台应用豁免 | 将当前 `foreground_pkg` 写入临时 `EXEMPT_APPS`，运行 `lock-sensors --gen 100` | `camera` 保持 `enabled`，`BY_APP_CAMERA` 未置 `1` | 正常 |
| 世代号 supersede | 执行 `unlock --gen 9000`，锁屏后运行 `lock --gen 8999` | 日志输出 `lock aborted: superseded by unlock gen 9000 >= lock gen 8999`，未执行关闭 | 正常 |
| Wi-Fi 豁免与开关往返 | 1) `WIFI_EXEMPT_SSIDS="HomeWiFi-5G"` 下 `lock`；2) 清空豁免、`WIFI_ONLY_IF_UNUSED=0` 下 `lock` → `unlock` | 1) Wi-Fi 保持 `enabled`、`BY_APP_WIFI=0`；2) `lock` 后 `disabled`、`BY_APP_WIFI=1`，`unlock` 后恢复 `enabled`、`BY_APP_WIFI=0` | 正常 |
| Bluetooth 读回与开关 | 发现旧版 `grep -E '^ *state:'` 漏匹配 Pixel 9 大写 `State:         ON/OFF`；修复为 `grep -Ei`（提交 `f8009ac`）后复测 | 复测确认 `BT enabled read` → `enabled`、手动 `OFF` 后 `lock` 记 `BY_APP_BT=0` 且 `unlock` 保持 `disabled`、开启态 `lock` 后 `disabled` 且 `BY_APP_BT=1` | 修复后正常 |
| Mobile Data 往返 | `DATA_DISABLE_ON_LOCK=1`、`DATA_ONLY_IF_UNUSED=0` 下 `lock` → `unlock` | `lock` 后 `disabled`、`BY_APP_DATA=1`；`unlock` 后恢复 `enabled`、`BY_APP_DATA=0` | 正常 |
| Location 往返 | `LOCATION_DISABLE_ON_LOCK=1`、`LOCATION_ONLY_IF_UNUSED=0` 下 `lock` → `unlock` | `lock` 后 `disabled`（`location_mode=0`）、`BY_APP_LOCATION=1`；`unlock` 后恢复 `enabled`、`BY_APP_LOCATION=0` | 正常 |
| Airplane Mode 往返 | `AIRPLANE_ENABLE_ON_LOCK=1` 下 `lock` → `unlock` | `lock` 后 `enabled`、`BY_APP_AIRPLANE=1`；`unlock` 后恢复 `disabled`、`BY_APP_AIRPLANE=0` | 正常 |
| Battery Saver 策略 | 1) USB 充电中 `lock`；2) `dumpsys battery unplug` 后 `lock` → `unlock`；3) 手动 `cmd power set-mode 1` 后 `unlock`；4) `dumpsys battery reset` | 1) 充电跳过（`disabled`、`BY_APP_BATTERY_SAVER=0`）；2) 拔电后 `enabled`、`BY_APP_BATTERY_SAVER=1`，解锁恢复 `disabled`；3) 手动开启态解锁保持 `enabled` | 正常 |
| Camera / Microphone 隐私开关 | 解锁态执行 `cmd sensor_privacy enable 0 camera` → `dumpsys sensor_privacy` → `disable 0 camera`；默认 `MIC_DISABLE_ON_LOCK=0` 锁屏检查 | `sensor=2` 的 `state_type` 由 `2` 变 `1` 再恢复为 `2`；默认配置下锁屏麦克风始终保持 `enabled` | 正常 |
| NFC 与 `reblock` 专项排查 | 临时设真实配置 `ENABLED=0`，干净运行：`cmd nfc enable-nfc` → 锁屏 `lock` → 锁屏 `cmd nfc enable-nfc` → `reblock` → 亮屏 `unlock` | `lock` 后 `mState=off, mScreenState=OFF_LOCKED, BY_APP_NFC=1`；锁屏重开后 `mState=on`；`reblock` 后重新变为 `mState=off, REBLOCK_RUNS=1`；`unlock` 后恢复 `mState=on, BY_APP_NFC=0, REBLOCK_RUNS=0` | 正常 |
| `svc nfc enable` 对比 | 锁屏态执行旧命令 `svc nfc enable` | 输出 `Killed`、`rc=137`（本脚本在 API >= 35 优先走 `cmd nfc enable-nfc`，未受影响） | 平台差异已规避 |
| Tasker 项目导入与试跑 | 删除旧项目，导入新版 `PrivacyFlip4Tasker.prj.xml` 并保存应用；依次试跑 `PF_Status` 和 `PF_SetupTile` | 11 个 Profile 与 12 个 Task 全部加载；`PF_Status` 弹出 `PrivacyFlip 状态` 通知（`ENABLED=1`）；日志记录监听触发 `reblock skipped: KEEP_OFF_WHILE_LOCKED=0` | 正常 |

### Pixel 9 排查发现的并发干扰（重要）

首轮 BT/NFC 测试出现反复被关掉的现象，抓取 `logcat` 定位到：原版 `io.github.dorumrr.privacyflip`（PID `13286`）虽然被系统 `suspend`，但其后台服务 `PrivacyMonitorService` 仍存活并持续发送 `cmd nfc disable-nfc '[persist]'` 和 `setBluetoothPersistedState(0)`。在系统内将该 App 冻结为 `enabled=3`（`DISABLED_USER`）且 `ps` 确认无残留进程后，冲突消失。

---

## 三、OPPO PFEM10 真机隔离测试明细

- **设备信息**：OPPO `PFEM10`（Android 13 / API 33 / ColorOS 13）
- **运行方式**：ADB shell（`uid=2000`），所有文件隔离于 `/data/local/tmp/pf4t_oppo_e2e/`，未改动 `/sdcard/Tasker/`，测试结束后 `trap` 自动恢复全部开关并删除目录
- **初始状态**：`wifi=enabled (ssid=HomeWiFi-5G)`、`bluetooth=enabled`、`mobile_data=disabled`、`location=enabled (mode=3)`、`nfc=enabled`、`camera=enabled`、`microphone=enabled`、`airplane_mode=disabled`、`battery_saver=disabled (charging=yes)`

| 序号 | 测试项 | 执行操作 | 实际观测结果 | 结论与备注 |
|---|---|---|---|---|
| 1 | 特权与状态读取 | `check-privilege` 与 `status` | `BACKEND=shizuku`、`PRIVILEGE_OK=1`、`rc=0`；9 项状态零报错读出（`mobile_data=disabled`、`media_playing=yes`、`location in_use=yes`、`microphone in_use=no`、`foreground_pkg=com.android.settings`） | 正常 |
| 2 | 磁贴状态与锁屏防误关 | `tile-state` → `toggle --locked` → `PF_ENV_LOCKED=0 toggle` → `tile-state` → `toggle --locked` | `active` → 提示 `PrivacyFlip: LOCKED (unlock to disable)` 且 `ENABLED=1` 未变 → `inactive` → 锁屏允许切回 `ON` → `active` | 正常 |
| 3 | 前台应用豁免 | 将 `EXEMPT_APPS` 设为当前前台 `com.android.settings`，运行 `lock-sensors --gen 100` | `camera=enabled`，`by_app_cam` 为空；日志输出 `Exempt foreground app active: com.android.settings` 与 `lock-sensors skipped` | 正常 |
| 4 | 世代号 supersede | `unlock --gen 9000` 后锁屏运行 `lock --gen 8999` | `bt_after_superseded_lock=enabled`；日志输出 `lock aborted: superseded by unlock gen 9000 >= lock gen 8999` | 正常 |
| 5 | Camera / Mic (`sensor_privacy`) | 亮屏解锁态运行 `lock-sensors --gen 200`（启用相机与麦克风关闭）→ `dumpsys sensor_privacy` → `unlock --gen 201` | `dumpsys sensor_privacy` 始终仅含头部无 `sensor=1`/`2` 节点，`cam`/`mic` 均保持 `enabled`，但脚本因未复读确认而写入了 `by_app_cam=1` / `by_app_mic=1`（解锁后复读为已开启并清零） | **ColorOS 限制 + 已知待改进点**：`cmd sensor_privacy` 在此机未生效，且脚本 `cmd_lock_sensors` 缺少切换后读回校验 |
| 6 | Wi-Fi 豁免与往返 | 1) `WIFI_EXEMPT_SSIDS="HomeWiFi-5G"` 下 `lock`；2) 清空豁免、`WIFI_ONLY_IF_UNUSED=0` 下 `lock` → `unlock` | 1) `wifi=enabled`、`by_app_wifi=0`；2) `lock` 后 `wifi=disabled`、`by_app_wifi=1`，`unlock` 后 `wifi=enabled`、`by_app_wifi=0` | 正常 |
| 7 | Bluetooth 所有权与 `reblock` | 1) 手动 `OFF` 下 `lock` → `unlock`；2) 开启态 `lock` → 锁屏手动 `svc bluetooth enable` → `reblock` → `unlock` | 1) `by_app_bt=0`，解锁保持 `disabled`；2) `lock` 后 `bt=disabled, by_app_bt=1, reblock_runs=0` → 手动重开后 `bt=enabled` → `reblock` 后 `bt=disabled, reblock_runs=1` → `unlock` 后 `bt=enabled, by_app_bt=0, reblock_runs=0` | 正常 |
| 8 | Mobile Data 往返 | `svc data enable` → `lock` → `unlock` | `data_after_svc_enable=enabled` → `lock` 后 `disabled, by_app_data=1` → `unlock` 后 `enabled, by_app_data=0` | 正常 |
| 9 | Location 权限限制 | `LOCATION_DISABLE_ON_LOCK=1` 下 `lock`；另直接执行 `settings put secure location_mode 0` | `loc_after_lock=3`、`by_app_loc=0`（未误认领所有权）；直接调用抛出 `SecurityException: writing to settings requires:android.permission.WRITE_SECURE_SETTINGS` | **ColorOS 限制**：未开启开发者选项「禁止权限监控」时不可写 secure settings；脚本所有权处理正确 |
| 10 | NFC 命令限制 | `NFC_DISABLE_ON_LOCK=1` 下 `lock`；另单独执行 `cmd nfc disable` 与 `svc nfc disable` | `nfc_after_lock=enabled` 但因返回 `0` 误记 `by_app_nfc=1`；`cmd nfc disable` 输出 `No shell command implementation.`（`rc=0`）；`svc nfc disable` 被系统 `Killed` | **ColorOS 限制 + 已知待改进点**：Android 13 ColorOS 非 Root 无法经 Shell 关 NFC，且 `cmd_lock` 中 `set_nfc` 后缺少复读确认 |
| 11 | Airplane Mode 往返 | `AIRPLANE_ENABLE_ON_LOCK=1` 下 `lock` → `unlock` | `air_after_lock=enabled, by_app_air=1` → `air_after_unlock=disabled, by_app_air=0` | 正常 |
| 12 | Battery Saver 策略 | 1) 充电态 `lock`；2) `dumpsys battery unplug` 后 `lock` → `unlock`；3) 手动 `cmd power set-mode 1` 后 `unlock`；4) `dumpsys battery reset` | 1) 充电跳过（`disabled, by_app_bs=0`）；2) 拔电后 `enabled, by_app_bs=1`，解锁恢复 `disabled, by_app_bs=0`；3) 手动开启态解锁保持 `enabled`（日志 `Battery Saver left on`） | 正常 |
| 13 | 结束状态还原核对 | `trap restore_all` 后打印 `FINAL_SNAPSHOT` | `wifi=enabled`、`bluetooth=enabled`、`mobile_data=disabled`、`location=enabled`、`nfc=enabled`、`camera=enabled`、`microphone=enabled`、`airplane_mode=disabled`、`battery_saver=disabled`，与初始快照一致 | 正常 |

---

## 四、OPPO PFEM10 开启「禁止权限监控」与原生优先改进复测明细

- **设备信息**：OPPO `PFEM10`（Android 13 / API 33 / ColorOS 13），开发者选项已开启「禁止权限监控」
- **执行方式**：脚本与临时状态均隔离在 `/data/local/tmp/pf4t_oppo_e2e/`，未改动 `/sdcard/Tasker/` 下已有文件，结束后通过 `trap` 恢复并额外确认蓝牙与 NFC 回到 `ON`

| 序号 | 测试项 | 执行操作 | 实际观测结果 | 结论与备注 |
|---|---|---|---|---|
| 1 | `doctor` 授权前自检 | `sh privacyflip.sh doctor` | `SDK_INT=33`、`UID=2000`、`PRIVILEGE_BACKEND=auto (active=shizuku)`、`SU_BIN=/system/bin/su`、`DUMPSYS_CHECK=ok`、`SENSOR_PRIVACY_PROBE=header_only`、`NFC_CMD_PROBE=no_shell_impl`、`LOCATION_SETTING_READ=3`、`TASKER_WRITE_SECURE_SETTINGS=denied`、`TASKER_SETTINGS_APP=not_installed`、`LEGACY_PRIVACYFLIP_CONFLICT=WARNING_ENABLED` | **成功检出两项关键前置问题**：Tasker 尚未授予 `WRITE_SECURE_SETTINGS`，且该机上原版 `io.github.dorumrr.privacyflip` 仍处于启用状态 |
| 2 | 授予 Tasker `WRITE_SECURE_SETTINGS` | `pm grant net.dinglisch.android.taskerm android.permission.WRITE_SECURE_SETTINGS`，再运行 `doctor` | `pm_grant_rc=0`；复查输出 `TASKER_WRITE_SECURE_SETTINGS=granted` | 正常（开启「禁止权限监控」后授权生效） |
| 3 | Location 锁屏/解锁往返（复测此前 `SecurityException`） | `ACTION_MODE=shell`、`LOCATION_DISABLE_ON_LOCK=1`、`LOCATION_ONLY_IF_UNUSED=0` 下锁屏运行 `lock --gen 100` → `unlock --gen 101` | `loc_after_lock=0`、`BY_APP_LOCATION=1` → `loc_after_unlock=3`、`BY_APP_LOCATION=0` | 正常（此前因未开「禁止权限监控」失败，现已打通） |
| 4 | Camera / Mic / NFC 读回校验复测 | `lock-sensors --gen 200`（启用相机与麦克风关闭）→ `lock --gen 200`（启用 NFC 关闭） | `camera=enabled` 且 **`BY_APP_CAMERA=0`**、`microphone=enabled` 且 **`BY_APP_MIC=0`**；`nfc=disabled` 且 `BY_APP_NFC=1`（见备注） | 读回校验修复生效，`sensor_privacy` 未实际切换时不再误认领所有权；NFC 因机内原版 `io.github.dorumrr.privacyflip` 监听息屏而同步关闭 |
| 5 | 原生优先 `plan-*` / `commit-*` 流程 | `ACTION_MODE=native` 下依次运行 `plan-lock --gen 300` → `commit-lock --gen 300`（模拟原生未执行，触发 shell 回退）→ `plan-unlock --gen 301` → `commit-unlock --gen 301` | `plan-lock` 输出 `MODE=native`、`WIFI=disable`、`BT=disable`、`LOCATION=disable`；`commit-lock` 后 `wifi=disabled (BY_APP_WIFI=1)`、`location=disabled (BY_APP_LOCATION=1)`、`bluetooth=disabled (BY_APP_BT=0)`、`nfc=disabled (BY_APP_NFC=0)`；`plan-unlock` 仅输出已认领的 `WIFI=enable`、`LOCATION=enable`；`commit-unlock` 后 Wi-Fi 与 Location 恢复 `enabled` 并清零 | 正常；蓝牙与 NFC 状态受机内未冻结的原版 PrivacyFlip app 并发干扰，测试后已手动 `svc bluetooth enable` 与 `svc nfc enable` 恢复（读回均为 `ON`/`on`） |
| 6 | 冻结原版并改用 `cmd wifi set-wifi-enabled` 后 Wi-Fi 稳定性复测 | 原版已冻结（`enabled=3`）且手机重启后，依次运行 Part A（`scan_always=1`，3 轮 `cmd wifi set-wifi-enabled`）、Part B（`scan_always=0`，2 轮并核查 `wpa_supplicant` 退出）、Part C（`privacyflip.sh lock` → `unlock`，2 轮，`AIRPLANE_ENABLE_ON_LOCK=0`） | Part A 3 轮均 `3s` 重连（`COMPLETED`）；Part B 确认 `wpa_supplicant_while_off=0` 且 2 轮均 `3s` 重连（`COMPLETED`）；Part C 2 轮均正确切换 `BY_APP_WIFI=1 → 0` 且 `2s` 重连（`COMPLETED`）；全程 `logcat` `reason=15`（`4WAY_HANDSHAKE_TIMEOUT`）增量为 `0` | 正常；停止并发切换并改用 `cmd wifi set-wifi-enabled` 后未再复现四次握手超时 |

### ColorOS 13 实测踩坑记录（Wi-Fi 驱动/固件四次握手超时）

- **现象**：在原版 `io.github.dorumrr.privacyflip` 仍处于启用态并发触发时，连续高频执行 `svc wifi` 与 `cmd connectivity airplane-mode` 切换后，`wlan0` 仍能正常完成关联（`Associated`），但约 9.4 秒后被对端以 `CTRL-EVENT-DISCONNECTED reason=15`（`4WAY_HANDSHAKE_TIMEOUT`，`locallyGenerated: false`）断开，随后进入 `NETWORK_SELECTION_TEMPORARY_DISABLED`。
- **定位证据**：通过关闭 `wifi_scan_always_enabled` 与 Wi-Fi 冷重启 `wpa_supplicant`、切换飞行模式、由随机 MAC 改为设备 MAC，以及忘记网络重输密码后，均仍触发 `reason=15`；仅完整重启手机后恢复，说明问题位于 ColorOS 13 内核 Wi-Fi 驱动或 WLAN 固件的 EAPOL 状态卡死，而非路由器或 `wpa_supplicant` 配置故障。
- **已验证规避方案与复测结果**：冻结或卸载原版 App，保持 `AIRPLANE_ENABLE_ON_LOCK=0` 且 `LOCK_DELAY >= 10`，优先使用带状态过渡等待的 `cmd wifi set-wifi-enabled`（提交 `15f6f43`）；如有需要可关闭 Wi-Fi 扫描（`wifi_scan_always_enabled=0`），让 `wlan0` 彻底下电退出而非停留在 `ScanOnlyModeState`。按上述方案复测 7 轮后，重连稳定在 2–3 秒，`reason=15` 增量为 `0`。

---

## 五、复现说明

- **复跑离线回归测试**：
  ```powershell
  python .\tests\run_tests.py
  ```
- **真机快速核查**（不影响 `/sdcard/Tasker/configs/privacyflip.conf`）：
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\tools\deploy.ps1 -Serial <DEVICE_SERIAL>
  adb -s <DEVICE_SERIAL> shell "sh /sdcard/Tasker/scripts/privacyflip.sh doctor"
  adb -s <DEVICE_SERIAL> shell "sh /sdcard/Tasker/scripts/privacyflip.sh status"
  ```
- **已解决项（来自此前 OPPO 实测）**：
  - `cmd_lock_sensors()`、`cmd_lock()`、`cmd_unlock()` 与 `cmd_reblock()` 已统一使用 `verify_state` 读回校验，未实际切换时不再误认领或误清零 `BY_APP_*`。
  - 已补充 `Custom Setting`（`Global: mobile_data`）监听、`doctor` 自检、原生优先 `plan-*`/`commit-*` 流程及 Tasker `%PF_USE_ROOT` Root 模式开关。
