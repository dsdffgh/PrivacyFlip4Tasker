# PrivacyFlip4Tasker

将 [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip)（MIT）的核心锁屏/解锁隐私控制迁移为 **Tasker 6.7+ 原生上下文 + Shizuku Shell** 混合方案，用于在已有 Tasker 和 Shizuku 的设备上统一管理锁屏自动化，避免多个应用同时争抢 Wi-Fi/蓝牙/传感器状态。

## 职责分工

- **Tasker 原生负责**：息屏（`Display Off`）、解锁（`Display Unlocked`）、免锁亮屏（`Display On` + `%KEYG ~ off`）、蓝牙已连接状态（`%PF_BT_CONN`）、充电状态（`%PF_CHARGING`）、锁屏延迟（`%PF_LOCK_DELAY`）和解锁取消任务。
- **Shizuku Shell (`scripts/privacyflip.sh`) 负责**：Tasker 本身无法稳定切换的系统开关与检测（`cmd nfc`、`cmd sensor_privacy`、`cmd power set-mode`、`settings put secure location_mode`、`svc`、`dumpsys appops` 定位检测、热点与活跃播放/录音检测）。

## 功能对照与局限说明

| 功能 | 状态 | 说明 |
|---|---|---|
| Wi-Fi 锁屏关闭 / 解锁恢复 | 已实现 | 支持热点跳过与 `WIFI_EXEMPT_SSIDS` 豁免 |
| 蓝牙锁屏关闭 / 解锁恢复 | 已实现 | 优先读取 Tasker 原生 `BT Connected` 状态，支持 `BLE_ON` |
| 移动数据锁屏关闭 / 解锁恢复 | 已实现 | 支持双卡 `mActiveDataSubId`、热点跳过、活跃播放器跳过 |
| 定位锁屏关闭 / 解锁恢复 | 已实现 | 移植自 `ConnectionStateChecker.kt` 的 `dumpsys appops` 检测 |
| NFC 锁屏关闭 / 解锁恢复 | 已实现 | Android 15+ 优先 `cmd nfc`，可选最多 3 次自动重试 |
| 相机 / 麦克风隐私开关 | 已实现 | Android 12+ `cmd sensor_privacy`；**默认关闭锁屏关麦**以保护录音 |
| 飞行模式 / 省电模式 | 已实现 | 充电时跳过省电模式；仅恢复本脚本开启的项 |
| 严格 `BY_APP_*` 所有权 | 已实现 | 默认 `RESTORE_ONLY_IF_BY_APP=1`，解锁时不误开手动关闭的项；恢复失败保留标记 |
| 并发锁 / 世代号防乱序 / 原子状态写 | 已实现 | `mkdir` 互斥锁（60s stale 回收）+ `PF_ENV_GEN` supersede 检查 + `mv -f` |
| `Keep Off While Locked`（`ReblockWatcher`） | 已实现 | 默认关闭（`KEEP_OFF_WHILE_LOCKED=0`）；开启后通过 6 个系统广播监听并在 2 秒去抖后仅重关 `BY_APP_*=1` 项，每次锁屏上限 `MAX_REBLOCKS_PER_LOCK=5` |
| 多后端特权检测（Root / `su` / Shizuku / Direct） | 已实现 | `PRIVILEGE_BACKEND` 支持 `auto`（`root` > `root-su` > `shizuku`）/ `root` / `shizuku` / `direct`，可通过 `check-privilege` 探测。Dhizuku 依赖 Java Device Owner Binder，纯 Shell 不可用 |
| 快捷设置磁贴与锁屏防误关保护 | 已实现 | 内置 `PF_SetupTile` / `PF_SyncTile` 绑定 Tasker 磁贴 #2（`active` / `inactive` / `unavailable`），锁屏时拒绝关闭保护（`--locked`） |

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
- `tests/run_tests.py`：离线回归测试（含历史日志噪音、多用户干扰、CRLF、并发锁、世代号与 XML 完整性校验）

## 部署与配置

1. 连接手机后运行部署脚本（`-ForceConfig` 会覆盖手机上已有配置）：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\tools\deploy.ps1 -Serial <DEVICE_SERIAL>
   ```

2. 在 Tasker 中长按底部任意项目标签 → **导入项目** → 选择 `Tasker/projects/PrivacyFlip4Tasker.prj.xml` → 点击右上角 **保存并应用**。
3. 在手机上编辑 `/sdcard/Tasker/configs/privacyflip.conf` 自定义策略（如 `WIFI_EXEMPT_SSIDS`、`EXEMPT_APPS`、`MIC_DISABLE_ON_LOCK`、`KEEP_OFF_WHILE_LOCKED`、`MAX_REBLOCKS_PER_LOCK`、`PRIVILEGE_BACKEND`）。锁屏延迟时间由 Tasker 变量 `%PF_LOCK_DELAY`（秒，默认 `10`）控制。
4. 如需使用快捷设置磁贴，在 Tasker 中运行一次 `PF_SetupTile`，然后下拉通知栏编辑并添加 **Tasker 磁贴 #2**。点击可切换全局开关（锁屏状态下只允许开启、不允许关闭，防止他人误操作）。

## 离线测试

```powershell
python .\tests\run_tests.py
```

## 已测试设备与平台差异

- **Pixel 9（Android 15/16，Shizuku）**：已完成部署、`status` 解析验证与 Tasker `PF_Status` 任务实机运行。
- **OPPO PFEM10（Android 13 / ColorOS 13，ADB shell 隔离测试）**：
  - `status` 全部 9 项状态、双卡回退（`mIsDataEnabled=[Z@...` → `mobile_data<subId>`）、空 `sensor_privacy` 默认 `enabled`、`AudioModeInfo` 字符串枚举、活跃播放器 `PlaybackActivityMonitor`、世代号 supersede 与 `BY_APP_*` 解锁保护均验证通过。
  - 蓝牙 `svc bluetooth disable/enable` 可正常切换（状态切换有约 2 秒过渡）。
  - **ColorOS 限制**：未开启开发者选项「禁止权限监控」时，`settings put secure location_mode` 会抛出 `WRITE_SECURE_SETTINGS` 权限拒绝；`cmd nfc` 返回 `No shell command implementation` 且 `svc nfc disable` 会被系统 `Killed`。

## 许可协议

本项目遵循 [MIT License](LICENSE)，设计思路与部分状态解析规则参考自 [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip)（Copyright (c) 2025 Doru Moraru）。
