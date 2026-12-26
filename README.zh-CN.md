[English](README.md) | 简体中文

# PrivacyFlip4Tasker

将 [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip)（MIT）的核心锁屏/解锁隐私控制迁移为 **Tasker 6.7+ 原生上下文 + Shizuku Shell** 混合方案，用于在已有 Tasker 和 Shizuku 的设备上统一管理锁屏自动化，避免多个应用同时争抢 Wi-Fi/蓝牙/传感器状态。

## 职责分工

- **Tasker 原生负责**：息屏（`Display Off`）、解锁（`Display Unlocked`）、免锁亮屏（`Display On` + `%KEYG ~ off`）、Wi-Fi 已连接与 SSID（`%PF_WIFI_CONN` / `%PF_WIFI_SSID`）、蓝牙已连接状态（`%PF_BT_CONN`）、充电状态（`%PF_CHARGING`）、移动数据变化监听（`Custom Setting: Global mobile_data`）、锁屏延迟（`%PF_LOCK_DELAY`）、原生优先开关动作（`PF_ApplyNative`）和解锁取消任务。
- **Shell 引擎 (`scripts/privacyflip.sh`，默认 Shizuku，可选 Root)**：统一由 `PF_RunShell`（特权）和 `PF_RunLocalShell`（本地 UI/配置）调度。`privacyflip.sh` 是整个项目的核心状态机与系统控制引擎：负责安全解析 `privacyflip.conf` / `privacyflip.state`、执行带 `PLAN_ID` 与 `PF_ENV_GEN` 校验的 `plan-*` / `commit-*` 两段式编排、维护 `mkdir` + 持有者 token 互斥锁、执行三态 `Only If Unused` 检测（`active` / `inactive` / `unknown` 未知时安全跳过）、计算分应用分作用域豁免（`@fg` / `@run`、`bs_wl` 与 `location_mode=0` GPS 保护）、切换 Android 12+ `cmd sensor_privacy`、原生失败时回退 Shell、执行读回校验（`verify_state`），并支撑 `PF_Settings` / `PF_ExemptPicker` 图形化菜单与 `doctor` 自检。

## 功能对照与局限说明

| 功能 | 状态 | 说明 |
|---|---|---|
| Wi-Fi 锁屏关闭 / 解锁恢复 | 已实现 | 支持热点跳过与 `WIFI_EXEMPT_SSIDS` 豁免 |
| 蓝牙锁屏关闭 / 解锁恢复 | 已实现 | 优先读取 Tasker 原生 `BT Connected` 状态，支持 `BLE_ON` |
| 移动数据锁屏关闭 / 解锁恢复 | 已实现 | 支持双卡 `mActiveDataSubId`、热点跳过、活跃播放器跳过 |
| 定位锁屏关闭 / 解锁恢复 | 已实现 | 移植自 `ConnectionStateChecker.kt` 的 `dumpsys appops` 检测 |
| NFC 锁屏关闭 / 解锁恢复 | 已实现 | Android 15+ 优先 `cmd nfc`，可选最多 3 次自动重试 |
| 相机 / 麦克风隐私开关 | 已实现 | Android 12+ `cmd sensor_privacy`；**默认关闭锁屏关麦**以保护录音 |
| 飞行模式 / 省电模式 | 已实现 | 支持充电跳过开关（`BATTERY_SAVER_SKIP_WHEN_CHARGING=1`）及 `BATTERY_SAVER_EXEMPT_APPS` 运行中跳过；支持 `BATTERY_SAVER_ALWAYS_WHITELIST_APPS` 永久白名单、按应用 `@fg:bs_wl` 锁屏临时白名单、`location_mode=0` GPS 保护、`BATTERY_SAVER_PAUSE_ALL_APPS`（解锁自动还原 `battery_saver_constants`），以及 Pixel 超级省电（`Flipendo`）冲突告警 |
| 立即锁屏（`Instantly`）兼容 | 已实现 | `LOCK_TRIGGER_MODE="auto"` + `SCREEN_LOCK_IMMEDIATE_COMPAT=1` 兼容息屏即锁；Android 17 锁屏后 `get_foreground_pkg()` 自动回退读取 `mFocusedApp` / `topDisplayFocusedRootTask` / `mLastPausedActivity` |
| 分应用分作用域豁免 | 已实现 | `APP_FEATURE_EXEMPTIONS` 支持 `包名@fg:项1+项2`（仅前台）与 `包名@run:项1+项2`（前台或前台服务），含 `bs_wl`（全局保持省电开启，仅对该应用临时豁免） |
| 严格 `BY_APP_*` 所有权与 `ENABLED=0` 残留恢复 | 已实现 | 默认 `RESTORE_ONLY_IF_BY_APP=1`，解锁时不误开手动关闭的项；`STATE_BOOT_ID` 校验在重启后自动清理过期认领；即使总开关改为 `ENABLED=0`，下一次解锁仍会恢复此前由本工具改动的残留项 |
| 并发锁 / `PLAN_ID` 防错配 / 原子状态写 | 已实现 | 持有者 token + 死 PID 回收的 `mkdir` 互斥锁 + `PF_ENV_GEN` supersede + `PLAN_ID` 校验（不匹配直接中止，不做隐式降级）+ `mv -f` |
| 三态 `Only If Unused` 检测 | 已实现 | 区分 `active` / `inactive` / `unknown`，读取失败或格式未知时输出 `[WARN]` 并安全跳过 |
| `Keep Off While Locked`（`ReblockWatcher`） | 已实现 | 默认关闭（`KEEP_OFF_WHILE_LOCKED=0`）；开启后通过 6 个系统广播 + `Custom Setting (Global: mobile_data)` 监听，`PF_OnReblock` 首步检查开关避免任务队列打满，上限 `MAX_REBLOCKS_PER_LOCK=5` |
| 原生动作优先 + Shell 回退 | 已实现 | 默认 `ACTION_MODE="native"`：`plan-*` 生成清单 → `PF_ApplyNative` 调用 Tasker 原生开关（`425`/`294`/`433`/`905`/`317`/`333`/`175`）→ `commit-*` 读回校验并在未生效时回退 Shell；设为 `ACTION_MODE="shell"` 则全程走 Shell |
| 统一读回校验与 `doctor` 自检 | 已实现 | 所有开关切换前后的 `BY_APP_*` 认领与释放均经过 `verify_state` 读回确认；提供只读 `doctor` 子命令（Tasker 内可运行 `PF_Doctor`）检查权限、ROM 限制与原版冲突 |
| 多后端特权检测与 Root 开关 | 已实现 | `PRIVILEGE_BACKEND` 支持 `auto`（`root` > `root-su` > `shizuku`）/ `root` / `shizuku` / `direct`；Tasker 内可通过 `PF_ToggleRootMode`（`%PF_USE_ROOT`）在 Shizuku 与 Root 执行之间切换。Dhizuku 依赖 Java Device Owner Binder，纯 Shell 不可用 |
| 快捷设置磁贴与锁屏防误关保护 | 已实现 | 内置 `PF_SetupTile` / `PF_SyncTile` 绑定 Tasker 磁贴 #2（`active` / `inactive` / `unavailable`），锁屏时拒绝关闭保护（`--locked`） |
| 图形化设置 (`PF_Settings` / `PF_ExemptPicker`) 与自动引导 (`PF_Bootstrap`) | 已实现 | `PF_Settings` 支持顶部一键切换 `ENABLED`、分组修改配置及调用 `PF_ExemptPicker` 图形化选应用/作用域/豁免项；从 TaskerNet 首次导入后打开 `PF_Settings`（或运行 `PF_Bootstrap`）会自动下载 `privacyflip.sh` 与 `privacyflip.conf` |

## 与上一版相比的工程修正

- 每次执行按服务缓存 `dumpsys` 输出到临时目录，消除重复 `dumpsys` 调用和 Android `/system/bin/printf` 的 `Argument list too long` 问题。
- `load_config()` 与 `load_state()` 改为白名单 `KEY=VALUE` 逐行解析，兼容 Windows CRLF 换行并避免代码注入；`csv_contains()` 关闭通配符展开。
- `is_media_playing()` 与 `is_mic_in_use()` 只解析当前活跃区段与 `mAudioModeOwner`，不再匹配 `events:` 中的历史日志。
- 日志文件超过 `MAX_LOG_LINES`（默认 300）时自动原子裁剪至最近 200 行。
- 增加 `PF_DisplayOnUnlocked`（`Display On` + `%KEYG ~ off`），修复免锁/Smart Lock 场景下息屏再亮屏不触发解锁恢复的问题。

## 目录结构

- `scripts/privacyflip.sh`：核心 POSIX `sh` 脚本（兼容 Android `toybox`/`mksh`）
- `config/privacyflip.conf.example`：配置模板
- `config/privacyflip.conf`：默认配置（已脱敏，不含个人 Wi-Fi SSID）
- `tasker/PrivacyFlip4Tasker.prj.xml`：Tasker 项目文件（项目名 `PrivacyFlip`）
- `tools/deploy.ps1`：通过 ADB 推送到手机并执行 `status` 冒烟测试
- `tests/run_tests.py`：32 项离线回归测试（含历史日志噪音、多用户干扰、CRLF、并发锁与死 PID 回收、`PLAN_ID` 防错配、三态 `Only If Unused`、`run_priv` 引号转义与配置校验、`boot_id` 重启对账、立即锁屏兼容、分作用域 `@fg`/`@run` 与 `bs_wl` 豁免、锁屏前台回退与 `location_mode=0` GPS 保护、`config-*` 与 XML 完整性校验）

## 部署与配置

1. 连接手机后运行部署脚本（`-ForceConfig` 会覆盖手机上已有配置）：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\tools\deploy.ps1 -Serial <DEVICE_SERIAL>
   ```

2. 在 Tasker 中长按底部任意项目标签 → **导入项目** → 选择 `Tasker/projects/PrivacyFlip4Tasker.prj.xml` → 点击右上角 **保存并应用**。
3. 如需让 Tasker 原生动作直接修改定位、飞行模式、省电模式等系统设置，请通过 ADB 授权（OPPO/Realme 等 ColorOS 机型需先在开发者选项开启 **禁止权限监控**）：

   ```powershell
   adb shell pm grant net.dinglisch.android.taskerm android.permission.WRITE_SECURE_SETTINGS
   ```

4. 可直接在 Tasker 中运行 **`PF_Settings`** 打开交互式配置菜单，或手动编辑 `/sdcard/Tasker/configs/privacyflip.conf`（如 `ACTION_MODE`、`WIFI_EXEMPT_SSIDS`、`EXEMPT_APPS`、`BATTERY_SAVER_EXEMPT_APPS`、`BATTERY_SAVER_PAUSE_ALL_APPS`、`MIC_DISABLE_ON_LOCK`、`KEEP_OFF_WHILE_LOCKED`、`MAX_REBLOCKS_PER_LOCK`、`PRIVILEGE_BACKEND`）。说明：`PF_PowerState` 仅负责监听充电状态，`PF_WatchPowerSave` 仅负责 `Keep Off While Locked` 重关监听；真正控制锁屏开启省电模式（从而暂停后台应用）的是 `BATTERY_SAVER_ENABLE_ON_LOCK`。锁屏延迟时间由 Tasker 变量 `%PF_LOCK_DELAY`（秒，默认 `10`）控制。
5. 如需切换到 Root 模式执行 Shell 回退，在 Tasker 中运行 `PF_ToggleRootMode`（将 `%PF_USE_ROOT` 切换为 `1`）或在配置中设置 `PRIVILEGE_BACKEND="root"`；随时可运行 `PF_Doctor`（或 `sh /sdcard/Tasker/scripts/privacyflip.sh doctor`）执行只读自检。
6. 如需使用快捷设置磁贴，在 Tasker 中运行一次 `PF_SetupTile`，然后下拉通知栏编辑并添加 **Tasker 磁贴 #2**。点击可切换全局开关（锁屏状态下只允许开启、不允许关闭，防止他人误操作）。

## 离线测试

```powershell
python .\tests\run_tests.py
```

## 已测试设备与平台差异

完整的逐项测试操作、前置条件与观测输出见 [docs/TEST_REPORT.zh-CN.md](docs/TEST_REPORT.zh-CN.md)。

- **Pixel 9（Android 16/17，Shizuku + Tasker 6.7.9）**：已完成全部 9 项开关、`Instantly` 立即锁屏兼容、分作用域 `@fg`/`@run` 与 `bs_wl` 豁免、`location_mode=0` GPS 保护、世代号 supersede、锁屏防误关、`reblock` 与 7 款常用应用实测。**Pixel 注意事项**：Pixel 的 **超级省电模式**（`com.google.android.flipendo`）会绕过 Android 标准 `deviceidle whitelist` 强行挂起应用，且非 Root/Shizuku 无法解除；建议在系统电池设置中选择 **标准省电模式**（配合本项目的 `BATTERY_SAVER_PAUSE_ALL_APPS=1` 即可强力限制后台并遵守白名单），或在超级省电「必要应用」中手动放行目标应用，并冻结/卸载原版 `io.github.dorumrr.privacyflip`。
- **OPPO PFEM10（Android 13 / ColorOS 13，ADB shell 隔离测试）**：开启「禁止权限监控」并授予 Tasker `WRITE_SECURE_SETTINGS` 后，定位（`location_mode` 3↔0）、Wi-Fi、蓝牙、移动数据、飞行模式、省电模式、原生优先 `plan-*`/`commit-*` 与只读 `doctor` 均已验证；`sensor_privacy` 读回校验修复后不再误认领所有权；`doctor` 同时检出了该机上仍启用的原版 `io.github.dorumrr.privacyflip` 并发干扰。

## 许可协议

本项目遵循 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)（`LicenseRef-MITNC-1.0`），设计思路与部分状态解析规则参考自 [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip)（MIT，Copyright (c) 2025 Doru Moraru）。
