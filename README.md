# PrivacyFlip4Tasker

将 [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip)（MIT）的锁屏/解锁隐私控制与智能豁免逻辑迁移为 **Tasker 6.7+ + Shizuku Shell** 方案，避免再单独常驻一个与 Tasker 状态判断互相冲突的隐私开关应用。

## 与原 PrivacyFlip 的功能对照

| 功能 | 原 PrivacyFlip | PrivacyFlip4Tasker |
|---|---|---|
| Wi-Fi 锁屏关闭 / 解锁恢复 | 支持（含已连接跳过、热点跳过） | 支持，并新增 `WIFI_EXEMPT_SSIDS`（指定 SSID 不关闭） |
| 蓝牙锁屏关闭 / 解锁恢复 | 支持（含已连接跳过） | 支持（含 `BLE_ON` 状态识别与音频/连接状态检测） |
| 移动数据锁屏关闭 / 解锁恢复 | 支持（含双卡、媒体播放跳过、热点跳过） | 支持 |
| 定位锁屏关闭 / 解锁恢复 | 支持（`dumpsys appops` 排除 `android` 包） | 支持（完整移植） |
| NFC 锁屏关闭 / 解锁恢复 | 支持（Android 15+ `cmd nfc`、Auto-Retry） | 支持（含最多 3 次自动重试） |
| 相机隐私开关（Android 12+） | 支持（`sensor_privacy`） | 支持（锁屏瞬间执行） |
| 麦克风隐私开关（Android 12+） | 默认锁屏关闭，仅检测通话模式 | **默认关闭**；若启用，同时检测通话与活跃录音（如 Sleep as Android / Pixel 录音机） |
| 飞行模式 / 省电模式 | 支持（充电跳过省电模式、仅恢复自身开启的） | 支持（`privacyflip.state` 记录 `BY_APP_*`） |
| 前台应用豁免 | 支持（需 Usage Access） | 支持（`EXEMPT_APPS`） |
| 可配置锁屏/解锁延迟 | 支持 | 支持（`LOCK_DELAY` / `UNLOCK_DELAY`） |
| 全局开关切换与状态查看 | 磁贴/小部件 | `PF_ToggleEnabled`、`PF_Status` 任务 |

## 前提条件

- Android 8.0+（相机/麦克风隐私开关需要 Android 12+）
- Tasker 6.7+（已开启 Shizuku 权限 `Use Shizuku`）
- Shizuku 服务运行中

## 目录结构

- `scripts/privacyflip.sh`：核心 POSIX `sh` 脚本（兼容 Android toybox/mksh）
- `config/privacyflip.conf.example`：配置模板
- `config/privacyflip.conf`：默认配置（已关闭锁屏关麦，已配置家/公司 Wi-Fi 豁免示例）
- `tasker/PrivacyFlip4Tasker.prj.xml`：Tasker 项目文件（项目名 `PrivacyFlip`）
- `tools/deploy.ps1`：通过 ADB 一键推送到手机并执行冒烟测试
- `tests/run_tests.py`：基于 mock 命令的离线单元测试与 XML 校验

## 部署步骤

1. 连接已开启 USB 调试的手机，在仓库根目录运行：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\tools\deploy.ps1
   ```

   如需指定设备序列号或强制覆盖手机上已有配置：

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\tools\deploy.ps1 -Serial <DEVICE_SERIAL> -ForceConfig
   ```

2. 打开手机上的 Tasker，长按底部任意项目标签 → **导入项目** → 选择 `Tasker/projects/PrivacyFlip4Tasker.prj.xml`。
3. 点击右上角 **保存并应用** 激活 `PF_DisplayOff` 与 `PF_DisplayUnlocked`。

## 自定义配置

直接编辑手机上的 `/sdcard/Tasker/configs/privacyflip.conf` 即可实时生效（无需重新导入 Tasker 项目）：

- `ENABLED`：`1` 启用，`0` 暂停全局锁屏/解锁动作
- `LOCK_DELAY` / `UNLOCK_DELAY`：锁屏 / 解锁延迟（秒）
- `EXEMPT_APPS`：逗号分隔的前台豁免包名，位于前台时跳过所有锁屏动作
- `WIFI_EXEMPT_SSIDS`：逗号分隔的 Wi-Fi 名称，连接这些网络时锁屏不关闭 Wi-Fi（避免与基于 Wi-Fi 的回家/离家自动化冲突）
- `MIC_DISABLE_ON_LOCK`：默认设为 `0`，避免中断后台录音、睡眠录音或取证录音
- `NFC_AUTO_RETRY`：默认 `1`，若钱包框架在关闭后立刻重新打开 NFC，自动最多重试 3 次

## 离线测试

```powershell
python .\tests\run_tests.py
```

## 许可协议

本项目遵循 [MIT License](LICENSE)，设计思路与部分状态解析规则参考自 [dorumrr/privacyFlip](https://github.com/dorumrr/privacyFlip)（Copyright (c) 2025 Doru Moraru）。
