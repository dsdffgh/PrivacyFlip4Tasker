import os
import shutil
import stat
import subprocess
import tempfile
import time
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "scripts" / "privacyflip.sh"
XML_PATH = REPO_ROOT / "tasker" / "PrivacyFlip4Tasker.prj.xml"
MSYS_SH = r"D:\msys64\usr\bin\sh.exe"


def to_posix(p: Path) -> str:
    s = str(p).replace("\\", "/")
    if len(s) >= 2 and s[1] == ":":
        return f"/{s[0].lower()}{s[2:]}"
    return s


class PrivacyFlipShellTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="pf4t_test_"))
        self.bin_dir = self.tmp / "bin"
        self.bin_dir.mkdir()
        self.state_dir = self.tmp / "mock_state"
        self.state_dir.mkdir()
        self.calls_log = self.tmp / "calls.log"
        self.dumpsys_log = self.tmp / "dumpsys.log"
        self.conf_path = self.tmp / "privacyflip.conf"
        self.pf_state_path = self.tmp / "privacyflip.state"
        self.pf_log_path = self.tmp / "privacyflip.log"
        self.pf_lockdir = self.tmp / ".privacyflip.lock"
        self.pf_gen_file = self.tmp / ".privacyflip.unlock_gen"
        self.pf_pending_file = self.tmp / ".privacyflip.pending"
        self.boot_id_file = self.state_dir / "boot_id"

        self._write_default_mocks()
        self.write_conf("")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _mk_mock(self, name: str, body: str):
        p = self.bin_dir / name
        p.write_text("#!/bin/sh\n" + body + "\n", encoding="utf-8", newline="\n")
        p.chmod(p.stat().st_mode | stat.S_IEXEC)

    def _write_default_mocks(self):
        sd = to_posix(self.state_dir)
        clog = to_posix(self.calls_log)
        dlog = to_posix(self.dumpsys_log)

        self._mk_mock("getprop", f'''
if [ "$1" = "ro.build.version.sdk" ]; then
    cat "{sd}/sdk" 2>/dev/null || echo "35"
fi
''')
        self._mk_mock("id", f'''
if [ "$1" = "-u" ]; then
    cat "{sd}/mock_uid" 2>/dev/null || echo "2000"
else
    echo "uid=2000(shell)"
fi
''')
        self._mk_mock("su", f'''
if [ -f "{sd}/su_available" ] && [ "$1" = "-c" ]; then
    if [ "$2" = "id -u" ]; then
        echo "0"
    else
        echo "su $2" >> "{clog}"
        sh -c "$2"
    fi
else
    exit 1
fi
''')
        self._mk_mock("pm", f'''
if [ "$1" = "list" ] && [ "$2" = "packages" ]; then
    cat "{sd}/pm_packages" 2>/dev/null || true
fi
''')
        self._mk_mock("dumpsys", f'''
svc="$1"
echo "$*" >> "{dlog}"
case "$svc" in
    wifi) cat "{sd}/dumpsys_wifi" 2>/dev/null ;;
    bluetooth_manager) cat "{sd}/dumpsys_bt" 2>/dev/null ;;
    telephony.registry) cat "{sd}/dumpsys_tel" 2>/dev/null ;;
    nfc) cat "{sd}/dumpsys_nfc" 2>/dev/null ;;
    sensor_privacy) cat "{sd}/dumpsys_sensor" 2>/dev/null ;;
    power) cat "{sd}/dumpsys_power" 2>/dev/null ;;
    window) cat "{sd}/dumpsys_window" 2>/dev/null ;;
    activity)
        if [ "$2" = "services" ]; then
            cat "{sd}/dumpsys_activity_services" 2>/dev/null || true
        else
            cat "{sd}/dumpsys_activity" 2>/dev/null
        fi
        ;;
    tethering) cat "{sd}/dumpsys_tethering" 2>/dev/null ;;
    connectivity) cat "{sd}/dumpsys_connectivity" 2>/dev/null ;;
    deviceidle) cat "{sd}/dumpsys_deviceidle_wl" 2>/dev/null || true ;;
    appops) cat "{sd}/dumpsys_appops" 2>/dev/null ;;
    audio) cat "{sd}/dumpsys_audio" 2>/dev/null ;;
    package)
        pkg="$2"
        cat "{sd}/dumpsys_pkg_$pkg" 2>/dev/null || true
        ;;
esac
''')
        self._mk_mock("settings", f'''
if [ "$1" = "get" ]; then
    key="$2_$3"
    cat "{sd}/setting_$key" 2>/dev/null || echo "null"
elif [ "$1" = "put" ]; then
    echo "settings $*" >> "{clog}"
    key="$2_$3"
    echo "$4" > "{sd}/setting_$key"
fi
''')
        self._mk_mock("svc", f'''
echo "svc $*" >> "{clog}"
if [ "$1" = "wifi" ] && [ "$2" = "disable" ]; then
    echo "Wi-Fi is disabled" > "{sd}/dumpsys_wifi"
elif [ "$1" = "wifi" ] && [ "$2" = "enable" ]; then
    echo "Wi-Fi is enabled" > "{sd}/dumpsys_wifi"
elif [ "$1" = "bluetooth" ] && [ "$2" = "disable" ]; then
    echo "  state: OFF" > "{sd}/dumpsys_bt"
elif [ "$1" = "bluetooth" ] && [ "$2" = "enable" ]; then
    echo "  state: ON" > "{sd}/dumpsys_bt"
elif [ "$1" = "nfc" ] && [ "$2" = "disable" ]; then
    if [ -f "{sd}/nfc_noop" ]; then
        echo "Killed" >&2
        exit 137
    fi
    echo "mState=off" > "{sd}/dumpsys_nfc"
elif [ "$1" = "nfc" ] && [ "$2" = "enable" ]; then
    echo "mState=on" > "{sd}/dumpsys_nfc"
elif [ "$1" = "data" ] && [ "$2" = "disable" ]; then
    if [ ! -f "{sd}/data_noop" ]; then
        echo "0" > "{sd}/setting_global_mobile_data"
        printf "mActiveDataSubId=2\\n  phoneId=0 subId=1 \\n  phoneId=1 subId=2 \\n  Phone Id=0\\n    mIsDataEnabled=false\\n  Phone Id=1\\n    mIsDataEnabled=false\\n" > "{sd}/dumpsys_tel"
    fi
elif [ "$1" = "data" ] && [ "$2" = "enable" ]; then
    if [ ! -f "{sd}/data_noop" ]; then
        echo "1" > "{sd}/setting_global_mobile_data"
        printf "mActiveDataSubId=2\\n  phoneId=0 subId=1 \\n  phoneId=1 subId=2 \\n  Phone Id=0\\n    mIsDataEnabled=false\\n  Phone Id=1\\n    mIsDataEnabled=true\\n" > "{sd}/dumpsys_tel"
    fi
fi
''')
        self._mk_mock("cmd", f'''
echo "cmd $*" >> "{clog}"
if [ "$1" = "power" ] && [ "$2" = "set-mode" ]; then
    if [ -f "{sd}/bs_fail_disable" ] && [ "$3" = "0" ]; then
        exit 0
    fi
    if [ -f "{sd}/charging_refuse_bs" ]; then
        exit 0
    fi
    if [ "$3" = "1" ]; then
        printf "Battery saver state machine:\\n  Enabled=true\\n" > "{sd}/dumpsys_power_bs"
    else
        printf "Battery saver state machine:\\n  Enabled=false\\n" > "{sd}/dumpsys_power_bs"
    fi
    cat "{sd}/dumpsys_power_base" "{sd}/dumpsys_power_bs" > "{sd}/dumpsys_power" 2>/dev/null || true
elif [ "$1" = "wifi" ] && [ "$2" = "set-wifi-enabled" ]; then
    if [ "$3" = "disabled" ]; then
        echo "Wi-Fi is disabled" > "{sd}/dumpsys_wifi"
    else
        echo "Wi-Fi is enabled" > "{sd}/dumpsys_wifi"
    fi
elif [ "$1" = "connectivity" ] && [ "$2" = "airplane-mode" ]; then
    if [ ! -f "{sd}/airplane_noop" ]; then
        if [ "$3" = "enable" ]; then echo "1" > "{sd}/setting_global_airplane_mode_on"; else echo "0" > "{sd}/setting_global_airplane_mode_on"; fi
    fi
elif [ "$1" = "nfc" ] && [ "$2" = "help" ]; then
    if [ -f "{sd}/nfc_noop" ]; then
        echo "No shell command implementation."
    else
        echo "NFC commands: enable-nfc disable-nfc"
    fi
elif [ "$1" = "nfc" ] && [ "$2" = "disable-nfc" ]; then
    if [ -f "{sd}/nfc_noop" ]; then
        echo "No shell command implementation."
        exit 0
    elif [ -f "{sd}/nfc_bounce_once" ]; then
        rm -f "{sd}/nfc_bounce_once"
        echo "mState=on" > "{sd}/dumpsys_nfc"
    else
        echo "mState=off" > "{sd}/dumpsys_nfc"
    fi
elif [ "$1" = "nfc" ] && [ "$2" = "disable" ]; then
    if [ -f "{sd}/nfc_noop" ]; then
        echo "No shell command implementation."
        exit 0
    fi
    echo "mState=off" > "{sd}/dumpsys_nfc"
elif [ "$1" = "nfc" ] && [ "$2" = "enable-nfc" ]; then
    echo "mState=on" > "{sd}/dumpsys_nfc"
elif [ "$1" = "sensor_privacy" ]; then
    target_sensor="$4"
    if [ "$2" = "enable" ]; then new_st="1"; else new_st="2"; fi
    echo "$target_sensor:$new_st" >> "{sd}/sensor_changes"
    if [ ! -f "{sd}/sensor_noop" ]; then
        if [ "$target_sensor" = "microphone" ]; then sid=1; else sid=2; fi
        awk -v sid="$sid" -v nst="$new_st" '
            /user_id=0([^0-9]|$)/ {{ inu=1 }}
            inu && $0 ~ ("sensor=" sid "([^0-9]|$)") {{ ins=1 }}
            inu && ins && /state_type=/ {{ sub(/state_type=[0-9]+/, "state_type=" nst); ins=0 }}
            {{ print }}
        ' "{sd}/dumpsys_sensor" > "{sd}/dumpsys_sensor.tmp" && mv -f "{sd}/dumpsys_sensor.tmp" "{sd}/dumpsys_sensor"
    fi
fi
''')

        # Realistic fixtures (including multi-user sensor_privacy & dual-SIM telephony)
        (self.state_dir / "sdk").write_text("35\n", encoding="utf-8")
        (self.state_dir / "dumpsys_wifi").write_text(
            'Wi-Fi is enabled\nmWifiInfo SSID: "HomeWiFi", BSSID: aa:bb:cc:dd:ee:ff\n',
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_bt").write_text("  enabled: false\n  state: BLE_ON\n", encoding="utf-8")
        (self.state_dir / "dumpsys_tel").write_text(
            "mActiveDataSubId=2\n"
            "  phoneId=0 subId=1 \n"
            "  phoneId=1 subId=2 \n"
            "  Phone Id=0\n    mIsDataEnabled=false\n"
            "  Phone Id=1\n    mIsDataEnabled=true\n",
            encoding="utf-8",
        )
        (self.state_dir / "setting_secure_location_mode").write_text("3\n", encoding="utf-8")
        (self.state_dir / "setting_global_airplane_mode_on").write_text("0\n", encoding="utf-8")
        (self.state_dir / "dumpsys_nfc").write_text("mState=on\n", encoding="utf-8")
        # Include user_id=11 noise BEFORE user_id=0 to verify strict user_id=0 scoping
        (self.state_dir / "dumpsys_sensor").write_text(
            "users=[\n"
            "  {\n    user_id=11\n    sensors=[\n"
            "      {\n        sensor=1\n        toggles={\n          state_type=1\n        }\n      }\n"
            "      {\n        sensor=2\n        toggles={\n          state_type=1\n        }\n      }\n"
            "    ]\n  }\n"
            "  {\n    user_id=0\n    sensors=[\n"
            "      {\n        sensor=1\n        toggles={\n          state_type=2\n        }\n      }\n"
            "      {\n        sensor=2\n        toggles={\n          state_type=2\n        }\n      }\n"
            "    ]\n  }\n"
            "]\n",
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_power_base").write_text(
            "mWakefulness=Asleep\nmIsPowered=false\n", encoding="utf-8"
        )
        (self.state_dir / "dumpsys_power_bs").write_text(
            "Battery saver state machine:\n  Enabled=false\n", encoding="utf-8"
        )
        (self.state_dir / "dumpsys_power").write_text(
            (self.state_dir / "dumpsys_power_base").read_text(encoding="utf-8")
            + (self.state_dir / "dumpsys_power_bs").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_window").write_text("mDreamingLockscreen=true\n", encoding="utf-8")
        (self.state_dir / "dumpsys_activity").write_text(
            "topResumedActivity=ActivityRecord{123 u0 com.example.reader/.MainActivity t1}\n",
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_tethering").write_text(
            "Tether state:\n  ap0 - AvailableState\n", encoding="utf-8"
        )
        (self.state_dir / "dumpsys_connectivity").write_text(
            "Active default network: none\nCurrent Networks:\n", encoding="utf-8"
        )
        (self.state_dir / "dumpsys_appops").write_text(
            "    Package com.example.idle:\n"
            "      COARSE_LOCATION (allow):\n"
            "        Access: [fg-s] 2026-01-01 00:00:00.000 (-1h2m3s4ms)\n",
            encoding="utf-8",
        )
        self.boot_id_file.write_text("boot-uuid-1\n", encoding="utf-8")
        # Include historical MODE_IN_CALL & state:started events while CURRENT state is idle
        (self.state_dir / "dumpsys_audio").write_text(
            "  mAudioModeOwner: AudioDeviceBroker$AudioModeInfo[mMode=0, mPid=0, mUid=0, mToken=null]\n"
            "## Audio mode:\n"
            "  12-19 20:28:16:240 setMode(MODE_IN_CALL) from package=com.android.server.telecom selected mode=MODE_IN_CALL\n"
            "PlaybackActivityMonitor dump time: 10:00:00\n"
            "  players:\n"
            "    AudioPlaybackConfiguration piid:11 state:idle\n"
            "  events:\n"
            "    12-19 19:00:00:000 player piid:99 state:started\n"
            "RecordingActivityMonitor dump time: 10:00:00\n"
            "  events:\n"
            "    12-19 18:00:00:000 rec update riid:5 AudioRecordingConfiguration silenced:false\n",
            encoding="utf-8",
        )

    def write_conf(self, content: str, crlf: bool = False):
        nl = "\r\n" if crlf else "\n"
        self.conf_path.write_bytes(content.replace("\n", nl).encode("utf-8"))

    def run_script(self, *args: str, extra_env=None) -> subprocess.CompletedProcess:
        env = os.environ.copy()
        env["PATH"] = f"{to_posix(self.bin_dir)}:/usr/bin:/bin"
        env["PF_CONF"] = to_posix(self.conf_path)
        env["PF_STATE"] = to_posix(self.pf_state_path)
        env["PF_LOG"] = to_posix(self.pf_log_path)
        env["PF_LOCKDIR"] = to_posix(self.pf_lockdir)
        env["PF_GEN_FILE"] = to_posix(self.pf_gen_file)
        env["PF_PENDING_FILE"] = to_posix(self.pf_pending_file)
        env["PF_BOOT_ID_FILE"] = to_posix(self.boot_id_file)
        env["PF_SLEEP_CMD"] = "true"
        env["TMPDIR"] = to_posix(self.tmp)
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            [MSYS_SH, to_posix(SCRIPT_PATH), *args],
            env=env,
            capture_output=True,
            text=True,
            encoding="utf-8",
        )

    def read_calls(self) -> str:
        return self.calls_log.read_text(encoding="utf-8") if self.calls_log.exists() else ""

    def read_dumpsys_calls(self) -> list[str]:
        if not self.dumpsys_log.exists():
            return []
        return [x.strip() for x in self.dumpsys_log.read_text(encoding="utf-8").splitlines() if x.strip()]

    def test_01_status_parsing_and_dumpsys_caching(self):
        r = self.run_script("status")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("wifi=enabled", r.stdout)
        self.assertIn("ssid=HomeWiFi", r.stdout)
        self.assertIn("bluetooth=disabled", r.stdout)
        self.assertIn("mobile_data=enabled", r.stdout)
        self.assertIn("location=enabled", r.stdout)
        self.assertIn("nfc=enabled", r.stdout)
        self.assertIn("camera=enabled", r.stdout)  # user_id=0, NOT user_id=11
        self.assertIn("microphone=enabled", r.stdout)
        self.assertIn("airplane_mode=disabled", r.stdout)
        self.assertIn("battery_saver=disabled", r.stdout)

        # Each dumpsys service must be queried at most ONCE per invocation
        dcalls = self.read_dumpsys_calls()
        self.assertEqual(len(dcalls), len(set(dcalls)), f"Duplicate dumpsys calls: {dcalls}")

    def test_02_historical_audio_events_do_not_false_positive(self):
        r = self.run_script("status")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("media_playing=no", r.stdout)
        self.assertIn("microphone=enabled (in_use=no)", r.stdout)

    def test_03_crlf_config_and_glob_safety(self):
        self.write_conf(
            "# Windows CRLF config\n"
            "ENABLED=1\n"
            'WIFI_EXEMPT_SSIDS="HomeWiFi,Guest*"\n'
            "WIFI_ONLY_IF_UNUSED=0\n"
            "DATA_DISABLE_ON_LOCK=0\n",
            crlf=True,
        )
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        calls_03 = self.read_calls()
        self.assertNotIn("svc wifi disable", calls_03)
        self.assertNotIn("cmd wifi set-wifi-enabled disabled", calls_03)

    def test_04_strict_by_app_ownership_and_failure_retention(self):
        # BT manually disabled before lock, NFC enabled -> lock should only own NFC
        (self.state_dir / "dumpsys_bt").write_text("  state: OFF\n", encoding="utf-8")
        self.write_conf(
            "RESTORE_ONLY_IF_BY_APP=1\n"
            "BT_DISABLE_ON_LOCK=1\nBT_ENABLE_ON_UNLOCK=1\n"
            "NFC_DISABLE_ON_LOCK=1\nNFC_ENABLE_ON_UNLOCK=1\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\nBATTERY_SAVER_DISABLE_ON_UNLOCK=1\n"
            "BATTERY_SAVER_ONLY_IF_BY_APP=1\n"
        )
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        st = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("BY_APP_BT=0", st)
        self.assertIn("BY_APP_NFC=1", st)
        self.assertIn("BY_APP_BATTERY_SAVER=1", st)

        # Unlock with failing BS disable: BT stays OFF, NFC re-enabled, BS ownership kept
        (self.state_dir / "bs_fail_disable").write_text("1", encoding="utf-8")
        self.calls_log.unlink(missing_ok=True)
        r2 = self.run_script("unlock")
        self.assertEqual(r2.returncode, 0, r2.stderr)
        calls = self.read_calls()
        self.assertNotIn("svc bluetooth enable", calls)
        self.assertIn("cmd nfc enable-nfc", calls)
        st2 = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("BY_APP_NFC=0", st2)
        self.assertIn("BY_APP_BATTERY_SAVER=1", st2)

    def test_05_unknown_battery_saver_does_not_claim_ownership(self):
        (self.state_dir / "dumpsys_power_bs").write_text("", encoding="utf-8")
        (self.state_dir / "dumpsys_power").write_text("mWakefulness=Asleep\nmIsPowered=false\n", encoding="utf-8")
        self.write_conf("BATTERY_SAVER_ENABLE_ON_LOCK=1\n")
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("cmd power set-mode 1", self.read_calls())
        self.assertIn("BY_APP_BATTERY_SAVER=0", self.pf_state_path.read_text(encoding="utf-8"))

    def test_06_generation_supersede_aborts_stale_lock(self):
        self.write_conf("WIFI_ONLY_IF_UNUSED=0\nNFC_DISABLE_ON_LOCK=1\n")
        # Simulate a newer unlock gen already recorded
        self.pf_gen_file.write_text("2000\n", encoding="utf-8")
        r = self.run_script("lock", "--gen", "1500")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.read_calls().strip(), "")

    def test_07_stale_lockdir_reclaimed(self):
        self.pf_lockdir.mkdir()
        (self.pf_lockdir / "pid").write_text("99999\n", encoding="utf-8")
        (self.pf_lockdir / "ts").write_text(str(int(time.time()) - 120) + "\n", encoding="utf-8")
        self.write_conf("NFC_DISABLE_ON_LOCK=1\n")
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("cmd nfc disable-nfc", self.read_calls())
        self.assertFalse(self.pf_lockdir.exists())

    def test_08_tasker_native_env_overrides_skip_dumpsys(self):
        r = self.run_script(
            "status",
            extra_env={
                "PF_ENV_BT_CONN": "1",
                "PF_ENV_CHARGING": "1",
                "PF_ENV_WIFI_CONN": "1",
                "PF_ENV_WIFI_SSID": "TaskerSSID",
            },
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("connected=yes, ssid=TaskerSSID", r.stdout)
        self.assertIn("bluetooth=disabled (connected=yes)", r.stdout)
        self.assertIn("charging=yes", r.stdout)
        # connectivity should not have been called when PF_ENV_WIFI_CONN is provided
        self.assertNotIn("connectivity", self.read_dumpsys_calls())

    def test_09_hotspot_exempt_nfc_retry_and_active_recording(self):
        # Hotspot active skips Wi-Fi, Data, Airplane
        (self.state_dir / "dumpsys_tethering").write_text("Tether state:\n  ap0 - TetheredState\n", encoding="utf-8")
        (self.state_dir / "nfc_bounce_once").write_text("1", encoding="utf-8")
        self.write_conf("WIFI_ONLY_IF_UNUSED=0\nDATA_DISABLE_ON_LOCK=1\nAIRPLANE_ENABLE_ON_LOCK=1\nNFC_DISABLE_ON_LOCK=1\nNFC_AUTO_RETRY=1\n")
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.read_calls()
        self.assertNotIn("svc wifi disable", calls)
        self.assertNotIn("cmd wifi set-wifi-enabled disabled", calls)
        self.assertNotIn("svc data disable", calls)
        self.assertNotIn("airplane-mode enable", calls)
        self.assertGreaterEqual(calls.count("cmd nfc disable-nfc"), 2)

        # Active recording session (before events:) protects mic
        (self.state_dir / "dumpsys_audio").write_text(
            "mAudioModeOwner: AudioDeviceBroker$AudioModeInfo[mMode=0, mPid=0, mUid=0, mToken=null]\n"
            "RecordingActivityMonitor dump time: 10:00:00\n"
            "  AudioRecordingConfiguration riid:42 session:123 pack:com.urbandroid.sleep silenced:false\n"
            "  events:\n",
            encoding="utf-8",
        )
        self.calls_log.unlink(missing_ok=True)
        self.write_conf("CAMERA_DISABLE_ON_LOCK=0\nMIC_DISABLE_ON_LOCK=1\nMIC_ONLY_IF_UNUSED=1\n")
        r2 = self.run_script("lock-sensors")
        self.assertEqual(r2.returncode, 0, r2.stderr)
        self.assertNotIn("cmd sensor_privacy enable 0 microphone", self.read_calls())

    def test_10_log_rotation_trims_file(self):
        self.pf_log_path.write_text("".join(f"line {i}\n" for i in range(350)), encoding="utf-8")
        self.write_conf("DEBUG_LOG=1\nMAX_LOG_LINES=300\n")
        r = self.run_script("toggle", extra_env={"PF_ENV_LOCKED": "0"})
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = self.pf_log_path.read_text(encoding="utf-8").splitlines()
        self.assertLessEqual(len(lines), 205)

    def test_11_tasker_xml_integrity(self):
        root = ET.parse(XML_PATH).getroot()
        self.assertEqual(root.tag, "TaskerData")
        proj = list(root)[0]
        self.assertEqual(proj.tag, "Project")
        self.assertEqual(root.attrib.get("tv"), "6.7.9")

        profiles = root.findall("Profile")
        tasks = root.findall("Task")
        prof_ids = {p.findtext("id") for p in profiles}
        task_ids = {t.findtext("id") for t in tasks}
        proj_pids = set(filter(None, (proj.findtext("pids") or "").split(",")))
        proj_tids = set(filter(None, (proj.findtext("tids") or "").split(",")))
        self.assertEqual(proj_pids, prof_ids)
        self.assertEqual(proj_tids, task_ids)

        for prof in profiles:
            mid0 = prof.findtext("mid0")
            mid1 = prof.findtext("mid1")
            if mid0:
                self.assertIn(mid0, task_ids)
            if mid1:
                self.assertIn(mid1, task_ids)

        ev_codes = {e.findtext("code") for e in root.findall(".//Profile/Event")}
        st_codes = {s.findtext("code") for s in root.findall(".//Profile/State")}
        self.assertTrue({"210", "1000", "208", "599", "2075"}.issubset(ev_codes))
        self.assertTrue({"3", "10", "160"}.issubset(st_codes))

        watch_intents = {
            e.findtext("./Str[@sr='arg0']")
            for e in root.findall(".//Profile/Event[code='599']")
        }
        self.assertEqual(
            watch_intents,
            {
                "android.net.wifi.WIFI_STATE_CHANGED",
                "android.bluetooth.adapter.action.STATE_CHANGED",
                "android.location.PROVIDERS_CHANGED",
                "android.nfc.action.ADAPTER_STATE_CHANGED",
                "android.intent.action.AIRPLANE_MODE",
                "android.os.action.POWER_SAVE_MODE_CHANGED",
            },
        )

        # Custom Setting mobile_data watcher
        cs_ev = root.find(".//Profile[nme='PF_WatchData']/Event[code='2075']")
        self.assertIsNotNone(cs_ev)
        self.assertEqual(cs_ev.find("./Int[@sr='arg0']").attrib.get("val"), "0")
        self.assertEqual(cs_ev.findtext("./Str[@sr='arg1']"), "mobile_data")
        self.assertEqual(cs_ev.findtext("./Str[@sr='arg2']"), "1")

        # QS tile slot #2 (arg0=1)
        qs_actions = root.findall(".//Action[code='162']")
        self.assertEqual(len(qs_actions), 3)
        for act in qs_actions:
            arg0 = act.find("./Int[@sr='arg0']")
            self.assertIsNotNone(arg0)
            self.assertEqual(arg0.attrib.get("val"), "1")

        # All Run Shell (123) must live inside PF_RunShell (privileged) or PF_RunLocalShell (UI/config)
        tasks_by_name = {t.findtext("nme"): t for t in tasks}
        run_shell_task = tasks_by_name["PF_RunShell"]
        self.assertEqual(run_shell_task.findtext("rty"), "1")
        sh_in_helper = run_shell_task.findall(".//Action[code='123']")
        self.assertEqual(len(sh_in_helper), 2)
        modes = {
            (
                a.find("./Int[@sr='arg2']").attrib.get("val"),
                a.find("./Int[@sr='arg8']").attrib.get("val"),
            )
            for a in sh_in_helper
        }
        self.assertEqual(modes, {("1", "0"), ("0", "1")})
        self.assertIsNotNone(run_shell_task.find(".//Action[code='126']"))
        local_shell_task = tasks_by_name["PF_RunLocalShell"]
        self.assertEqual(local_shell_task.findtext("rty"), "1")
        sh_in_local = local_shell_task.findall(".//Action[code='123']")
        self.assertEqual(len(sh_in_local), 1)
        self.assertEqual(sh_in_local[0].find("./Int[@sr='arg2']").attrib.get("val"), "0")
        self.assertEqual(sh_in_local[0].find("./Int[@sr='arg8']").attrib.get("val"), "0")
        self.assertEqual(len(root.findall(".//Action[code='123']")), 3)

        # PF_ApplyNative must cover all 7 native switch codes with <se>false</se>
        apply_native = tasks_by_name["PF_ApplyNative"]
        native_codes = {"425", "294", "433", "905", "317", "333", "175"}
        found_native = set()
        for act in apply_native.findall("Action"):
            c = act.findtext("code")
            if c in native_codes:
                found_native.add(c)
                self.assertEqual(act.findtext("se"), "false", f"Missing <se>false</se> on code {c}")
        self.assertEqual(found_native, native_codes)

        # PF_Settings interactive menu must use List Dialog (378) and Input Dialog (360) with <se>false</se>
        pf_settings = tasks_by_name["PF_Settings"]
        self.assertEqual(pf_settings.findtext("id"), "519")
        dialog_378 = pf_settings.findall(".//Action[code='378']")
        dialog_360 = pf_settings.findall(".//Action[code='360']")
        self.assertGreaterEqual(len(dialog_378), 2)
        self.assertGreaterEqual(len(dialog_360), 2)
        for d in dialog_378 + dialog_360:
            self.assertEqual(d.findtext("se"), "false", f"Missing <se>false</se> on dialog code {d.findtext('code')}")

        # Orchestration integrity: KEEP collision policy, local %pf_gen, stop PF_OnReblock, MODE=shell/skip handling
        on_lock = tasks_by_name["PF_OnLock"]
        self.assertEqual(on_lock.findtext("rty"), "0")
        on_lock_xml = ET.tostring(on_lock, encoding="unicode")
        self.assertIn("%pf_gen", on_lock_xml)
        self.assertNotIn("%PF_GEN", on_lock_xml)
        self.assertIn("PF_ENV_PENDING_ID=", on_lock_xml)
        self.assertIn("*MODE=shell*", on_lock_xml)
        self.assertIn("PF_ENV_SCREEN=", on_lock_xml)
        self.assertIn("PF_ENV_KEYG=", on_lock_xml)

        on_unlock = tasks_by_name["PF_OnUnlock"]
        stop_targets = [a.findtext("./Str[@sr='arg1']") for a in on_unlock.findall(".//Action[code='137']")]
        self.assertIn("PF_OnLock", stop_targets)
        self.assertIn("PF_OnReblock", stop_targets)

        on_reblock = tasks_by_name["PF_OnReblock"]
        on_reblock_xml = ET.tostring(on_reblock, encoding="unicode")
        self.assertIn("<bool0>Or</bool0>", on_reblock_xml)
        self.assertIn("PF_ENV_PENDING_ID=", on_reblock_xml)
        self.assertIn("*MODE=shell*", on_reblock_xml)

    def test_12_oppo_android13_real_dumpsys_formats(self):
        # Empty sensor_privacy (header only, never toggled) -> default allowed (enabled)
        (self.state_dir / "dumpsys_sensor").write_text(
            "SENSOR PRIVACY MANAGER STATE (dumpsys sensor_privacy)\n"
            "{\n"
            "  storage_implementation=com.android.server.sensorprivacy.SensorPrivacyStateControllerImpl\n"
            "}\n",
            encoding="utf-8",
        )
        # OPPO ColorOS prints boolean array hash for mIsDataEnabled -> fallback to mobile_data<subId>
        (self.state_dir / "dumpsys_tel").write_text(
            "  Phone Id=0\n    mIsDataEnabled=[Z@f8df991\n"
            "  Phone Id=1\n    mIsDataEnabled=[Z@f8df991\n"
            "  mActiveDataSubId=3\n",
            encoding="utf-8",
        )
        (self.state_dir / "setting_global_mobile_data3").write_text("1\n", encoding="utf-8")
        # Android 13 AudioModeInfo string enum MODE_IN_CALL & PlaybackActivityMonitor active players
        (self.state_dir / "dumpsys_audio").write_text(
            "  mAudioModeOwner: AudioModeInfo: mMode=MODE_IN_CALL, mPid=1234, mUid=1000\n"
            "PlaybackActivityMonitor dump time: 10:03:28\n\n"
            "  playback listeners:\n"
            " (S)com.android.server.audio.PlaybackActivityMonitor$PlayMonitorClient@f14e769\n\n"
            "  players:\n"
            "  AudioPlaybackConfiguration piid:279 state:idle\n"
            "  AudioPlaybackConfiguration piid:391 deviceId:3 state:started attr:USAGE_MEDIA\n\n"
            "  ducked players piids:\n"
            "  faded out players piids:\n"
            "  muted player piids due to call/ring:\n"
            "  banned uids:\n",
            encoding="utf-8",
        )
        r = self.run_script("status")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("camera=enabled", r.stdout)
        self.assertIn("microphone=enabled (in_use=yes)", r.stdout)
        self.assertIn("mobile_data=enabled (media_playing=yes)", r.stdout)

        # Ensure mMode=MODE_NORMAL + only paused/idle players + historical events reports no
        (self.state_dir / "dumpsys_audio").write_text(
            "  mAudioModeOwner: AudioModeInfo: mMode=MODE_NORMAL, mPid=0, mUid=0\n"
            "  12-19 20:28:16 setMode(MODE_IN_CALL) selected mode=MODE_IN_CALL\n"
            "PlaybackActivityMonitor dump time: 10:03:28\n"
            "  players:\n"
            "  AudioPlaybackConfiguration piid:327 state:paused\n"
            "  ducked players piids:\n"
            "  events:\n"
            "  12-19 19:00:00 player piid:99 state:started\n",
            encoding="utf-8",
        )
        r2 = self.run_script("status")
        self.assertEqual(r2.returncode, 0, r2.stderr)
        self.assertIn("microphone=enabled (in_use=no)", r2.stdout)
        self.assertIn("media_playing=no", r2.stdout)

    def test_13_privilege_backend_detection_and_check(self):
        # uid=0 -> root
        (self.state_dir / "mock_uid").write_text("0\n", encoding="utf-8")
        r = self.run_script("check-privilege")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("BACKEND=root", r.stdout)
        self.assertIn("PRIVILEGE_OK=1", r.stdout)

        # uid=10123 + su available -> root-su
        (self.state_dir / "mock_uid").write_text("10123\n", encoding="utf-8")
        (self.state_dir / "su_available").write_text("1", encoding="utf-8")
        r = self.run_script("check-privilege")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("BACKEND=root-su", r.stdout)

        # uid=2000 without su -> shizuku
        (self.state_dir / "su_available").unlink()
        (self.state_dir / "mock_uid").write_text("2000\n", encoding="utf-8")
        r = self.run_script("check-privilege")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("BACKEND=shizuku", r.stdout)

        # uid=10123 without su -> none (exit 1)
        (self.state_dir / "mock_uid").write_text("10123\n", encoding="utf-8")
        r = self.run_script("check-privilege")
        self.assertEqual(r.returncode, 1)
        self.assertIn("BACKEND=none", r.stdout)
        self.assertIn("PRIVILEGE_OK=0", r.stdout)

        # Explicit direct backend
        self.write_conf('PRIVILEGE_BACKEND="direct"\n')
        r = self.run_script("check-privilege")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("BACKEND=direct", r.stdout)

    def test_14_reblock_watcher_respects_ownership_and_cap(self):
        # Owned NFC turned back on while locked, unowned Wi-Fi turned on -> only NFC re-disabled
        self.write_conf(
            "ENABLED=1\n"
            "KEEP_OFF_WHILE_LOCKED=1\n"
            "MAX_REBLOCKS_PER_LOCK=5\n"
            "WIFI_DISABLE_ON_LOCK=1\n"
            "WIFI_ONLY_IF_UNUSED=0\n"
            "NFC_DISABLE_ON_LOCK=1\n"
            "NFC_AUTO_RETRY=0\n"
        )
        self.pf_state_path.write_text("BY_APP_WIFI=0\nBY_APP_NFC=1\nREBLOCK_RUNS=0\n", encoding="utf-8")
        r = self.run_script("reblock")
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.read_calls()
        self.assertIn("cmd nfc disable-nfc", calls)
        self.assertNotIn("svc wifi disable", calls)
        self.assertNotIn("cmd wifi set-wifi-enabled disabled", calls)
        self.assertIn("REBLOCK_RUNS=1", self.pf_state_path.read_text(encoding="utf-8"))

        # Reached cap -> skipped
        (self.state_dir / "dumpsys_nfc").write_text("mState=on\n", encoding="utf-8")
        self.pf_state_path.write_text("BY_APP_NFC=1\nREBLOCK_RUNS=5\n", encoding="utf-8")
        self.calls_log.unlink(missing_ok=True)
        r2 = self.run_script("reblock")
        self.assertEqual(r2.returncode, 0, r2.stderr)
        self.assertEqual(self.read_calls().strip(), "")

        # Disabled flag KEEP_OFF_WHILE_LOCKED=0 -> skipped
        self.write_conf("ENABLED=1\nKEEP_OFF_WHILE_LOCKED=0\nNFC_DISABLE_ON_LOCK=1\n")
        self.pf_state_path.write_text("BY_APP_NFC=1\nREBLOCK_RUNS=0\n", encoding="utf-8")
        self.calls_log.unlink(missing_ok=True)
        r3 = self.run_script("reblock")
        self.assertEqual(r3.returncode, 0, r3.stderr)
        self.assertEqual(self.read_calls().strip(), "")

        # Unlock resets REBLOCK_RUNS to 0
        self.pf_state_path.write_text("BY_APP_NFC=0\nREBLOCK_RUNS=4\n", encoding="utf-8")
        r4 = self.run_script("unlock")
        self.assertEqual(r4.returncode, 0, r4.stderr)
        self.assertIn("REBLOCK_RUNS=0", self.pf_state_path.read_text(encoding="utf-8"))

    def test_15_tile_state_and_lockscreen_toggle_guard(self):
        # ENABLED=1 + shizuku -> active
        self.write_conf("ENABLED=1\n")
        (self.state_dir / "mock_uid").write_text("2000\n", encoding="utf-8")
        self.assertEqual(self.run_script("tile-state").stdout.strip(), "active")

        # ENABLED=1 + no privilege -> unavailable
        (self.state_dir / "mock_uid").write_text("10123\n", encoding="utf-8")
        self.assertEqual(self.run_script("tile-state").stdout.strip(), "unavailable")

        # ENABLED=0 -> inactive regardless of privilege
        self.write_conf("ENABLED=0\n")
        self.assertEqual(self.run_script("tile-state").stdout.strip(), "inactive")

        # Lock-screen toggle guard: cannot disable while locked, CAN enable while locked
        self.write_conf("ENABLED=1\n")
        r_block = self.run_script("toggle", "--locked")
        self.assertEqual(r_block.returncode, 1)
        self.assertIn("LOCKED", r_block.stdout)
        self.assertIn("ENABLED=1", self.conf_path.read_text(encoding="utf-8"))

        self.write_conf("ENABLED=0\n")
        r_enable = self.run_script("toggle", "--locked")
        self.assertEqual(r_enable.returncode, 0, r_enable.stderr)
        self.assertIn("ON", r_enable.stdout)
        self.assertIn("ENABLED=1", self.conf_path.read_text(encoding="utf-8"))

    def test_16_pixel9_uppercase_bt_state_header(self):
        (self.state_dir / "dumpsys_bt").write_text(
            "Bluetooth Status:\n"
            "  State:         ON\n"
            "  Address:       AA:BB:CC:DD:EE:FF\n",
            encoding="utf-8",
        )
        r = self.run_script("status")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("bluetooth=enabled", r.stdout)

    def test_17_readback_noop_does_not_claim_ownership(self):
        # Reproduce ColorOS 13: cmd nfc disable-nfc returns rc=0 with no-op, sensor_privacy ignores toggle
        (self.state_dir / "nfc_noop").write_text("1", encoding="utf-8")
        (self.state_dir / "sensor_noop").write_text("1", encoding="utf-8")
        self.write_conf(
            "ACTION_MODE=shell\n"
            "CAMERA_DISABLE_ON_LOCK=1\n"
            "MIC_DISABLE_ON_LOCK=1\n"
            "MIC_ONLY_IF_UNUSED=0\n"
            "NFC_DISABLE_ON_LOCK=1\n"
            "NFC_AUTO_RETRY=0\n"
        )
        r1 = self.run_script("lock-sensors")
        self.assertEqual(r1.returncode, 0, r1.stderr)
        r2 = self.run_script("lock")
        self.assertEqual(r2.returncode, 0, r2.stderr)
        st = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("BY_APP_CAMERA=0", st)
        self.assertIn("BY_APP_MIC=0", st)
        self.assertIn("BY_APP_NFC=0", st)

    def test_18_native_plan_commit_skips_shell_and_falls_back(self):
        self.write_conf(
            "ACTION_MODE=native\n"
            "WIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=0\n"
            "NFC_DISABLE_ON_LOCK=1\nNFC_AUTO_RETRY=0\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\n"
        )
        # 1) plan-lock emits MODE=native without executing any mutating shell commands
        rp = self.run_script("plan-lock")
        self.assertEqual(rp.returncode, 0, rp.stderr)
        self.assertIn("MODE=native", rp.stdout)
        self.assertIn("WIFI=disable", rp.stdout)
        self.assertIn("NFC=disable", rp.stdout)
        self.assertIn("BATTERY_SAVER=enable", rp.stdout)
        # No radio/power toggles may run during plan-lock (only battery_saver_constants prep is allowed)
        mutating_toggles = [
            ln for ln in self.read_calls().splitlines()
            if ln.strip() and not ln.strip().startswith("settings put global battery_saver_constants")
        ]
        self.assertEqual(mutating_toggles, [], f"Unexpected toggles during plan-lock: {mutating_toggles}")

        # 2) Simulate Tasker native succeeding on Wi-Fi only; NFC still enabled
        (self.state_dir / "dumpsys_wifi").write_text("Wi-Fi is disabled\n", encoding="utf-8")
        rc = self.run_script("commit-lock")
        self.assertEqual(rc.returncode, 0, rc.stderr)
        calls = self.read_calls()
        self.assertNotIn("svc wifi disable", calls)
        self.assertNotIn("cmd wifi set-wifi-enabled disabled", calls)
        self.assertIn("cmd nfc disable-nfc", calls)
        st = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("BY_APP_WIFI=1", st)
        self.assertIn("BY_APP_NFC=1", st)
        self.assertIn("BY_APP_BATTERY_SAVER=1", st)

        # 3) Interrupted lock reconciliation on unlock
        (self.state_dir / "dumpsys_wifi").write_text("Wi-Fi is enabled\n", encoding="utf-8")
        self.pf_state_path.write_text("BY_APP_WIFI=0\n", encoding="utf-8")
        rp2 = self.run_script("plan-lock")
        self.assertIn("WIFI=disable", rp2.stdout)
        # Native flipped Wi-Fi off, then unlock cancels before commit-lock
        (self.state_dir / "dumpsys_wifi").write_text("Wi-Fi is disabled\n", encoding="utf-8")
        self.calls_log.unlink(missing_ok=True)
        ru_plan = self.run_script("plan-unlock")
        self.assertIn("WIFI=enable", ru_plan.stdout)
        ru_commit = self.run_script("commit-unlock")
        self.assertEqual(ru_commit.returncode, 0, ru_commit.stderr)
        self.assertIn("cmd wifi set-wifi-enabled enabled", self.read_calls())
        self.assertIn("BY_APP_WIFI=0", self.pf_state_path.read_text(encoding="utf-8"))

        # 4) ACTION_MODE=shell skips native plan
        self.write_conf("ACTION_MODE=shell\n")
        rs = self.run_script("plan-lock")
        self.assertEqual(rs.stdout.strip(), "MODE=shell")

    def test_19_doctor_readonly_report_and_uninit_tasker_vars(self):
        (self.state_dir / "dumpsys_pkg_net.dinglisch.android.taskerm").write_text(
            "Package [net.dinglisch.android.taskerm]\n"
            "  android.permission.WRITE_SECURE_SETTINGS: granted=false\n",
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_pkg_io.github.dorumrr.privacyflip").write_text(
            "Package [io.github.dorumrr.privacyflip]\n"
            "  enabled=3\n",
            encoding="utf-8",
        )
        r = self.run_script("doctor")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("PRIVILEGE_BACKEND=", r.stdout)
        self.assertIn("SENSOR_PRIVACY_PROBE=populated", r.stdout)
        self.assertIn("NFC_CMD_PROBE=cmd_nfc_v35", r.stdout)
        self.assertIn("TASKER_WRITE_SECURE_SETTINGS=denied", r.stdout)
        self.assertIn("LEGACY_PRIVACYFLIP_CONFLICT=disabled_safe", r.stdout)
        # Only read-only `cmd nfc help` is allowed; no mutating commands
        non_readonly = [ln for ln in self.read_calls().splitlines() if ln.strip() and ln.strip() != "cmd nfc help"]
        self.assertEqual(non_readonly, [], f"Unexpected mutating calls from doctor: {non_readonly}")

        # Uninitialized literal Tasker variables must fall back to dumpsys wifi
        r2 = self.run_script(
            "status",
            extra_env={
                "PF_ENV_WIFI_SSID": "%PF_WIFI_SSID",
                "PF_ENV_WIFI_CONN": "%PF_WIFI_CONN",
            },
        )
        self.assertEqual(r2.returncode, 0, r2.stderr)
        self.assertIn("ssid=HomeWiFi", r2.stdout)

    def test_20_unlock_restores_residual_owned_when_disabled(self):
        # Lock while ENABLED=1: BT already OFF (unowned), NFC ON -> owned, BS OFF -> owned
        (self.state_dir / "dumpsys_bt").write_text("  state: OFF\n", encoding="utf-8")
        self.write_conf(
            "ENABLED=1\n"
            "ACTION_MODE=shell\n"
            "BT_DISABLE_ON_LOCK=1\nBT_ENABLE_ON_UNLOCK=1\n"
            "NFC_DISABLE_ON_LOCK=1\nNFC_ENABLE_ON_UNLOCK=1\nNFC_AUTO_RETRY=0\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\nBATTERY_SAVER_DISABLE_ON_UNLOCK=1\n"
            "BATTERY_SAVER_ONLY_IF_BY_APP=1\n"
            "RESTORE_ONLY_IF_BY_APP=1\n"
        )
        r_lock = self.run_script("lock")
        self.assertEqual(r_lock.returncode, 0, r_lock.stderr)
        st = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("BY_APP_BT=0", st)
        self.assertIn("BY_APP_NFC=1", st)
        self.assertIn("BY_APP_BATTERY_SAVER=1", st)

        # Turn global ENABLED=0 and RESTORE_ONLY_IF_BY_APP=0 -> unlock must STILL restore ONLY owned items
        self.write_conf(
            "ENABLED=0\n"
            "ACTION_MODE=native\n"
            "BT_ENABLE_ON_UNLOCK=1\n"
            "NFC_ENABLE_ON_UNLOCK=1\nNFC_AUTO_RETRY=0\n"
            "BATTERY_SAVER_DISABLE_ON_UNLOCK=1\n"
            "BATTERY_SAVER_ONLY_IF_BY_APP=0\n"
            "RESTORE_ONLY_IF_BY_APP=0\n"
        )
        self.calls_log.unlink(missing_ok=True)
        r_plan = self.run_script("plan-unlock")
        self.assertEqual(r_plan.returncode, 0, r_plan.stderr)
        self.assertIn("MODE=native", r_plan.stdout)
        self.assertIn("NFC=enable", r_plan.stdout)
        self.assertIn("BATTERY_SAVER=disable", r_plan.stdout)
        self.assertNotIn("BT=enable", r_plan.stdout)

        r_unlock = self.run_script("commit-unlock")
        self.assertEqual(r_unlock.returncode, 0, r_unlock.stderr)
        calls = self.read_calls()
        self.assertIn("cmd nfc enable-nfc", calls)
        self.assertIn("cmd power set-mode 0", calls)
        self.assertNotIn("svc bluetooth enable", calls)
        st2 = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("BY_APP_NFC=0", st2)
        self.assertIn("BY_APP_BATTERY_SAVER=0", st2)

        # Second unlock with ENABLED=0 and no residual ownership must skip
        self.calls_log.unlink(missing_ok=True)
        r_plan2 = self.run_script("plan-unlock")
        self.assertEqual(r_plan2.stdout.strip(), "MODE=skip")
        r_unlock2 = self.run_script("unlock")
        self.assertEqual(r_unlock2.returncode, 0, r_unlock2.stderr)
        self.assertEqual(self.read_calls().strip(), "")

    def test_21_battery_saver_skips_when_exempt_app_running(self):
        self.write_conf(
            "ENABLED=1\n"
            "ACTION_MODE=native\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\n"
            "BATTERY_SAVER_EXEMPT_APPS=\"com.ollix.fogofworld\"\n"
            "BATTERY_SAVER_PAUSE_ALL_APPS=1\n"
        )
        # Active foreground service for Fog of World
        (self.state_dir / "dumpsys_activity_services").write_text(
            "  * ServiceRecord{123 u0 com.ollix.fogofworld/.TrackingService c:com.ollix.fogofworld}\n"
            "    isForeground=true foregroundId=1\n",
            encoding="utf-8",
        )
        rs = self.run_script("status")
        self.assertEqual(rs.returncode, 0, rs.stderr)
        self.assertIn("bs_exempt_running=yes", rs.stdout)

        rp = self.run_script("plan-lock")
        self.assertEqual(rp.returncode, 0, rp.stderr)
        self.assertNotIn("BATTERY_SAVER=enable", rp.stdout)

        self.calls_log.unlink(missing_ok=True)
        rl = self.run_script("lock")
        self.assertEqual(rl.returncode, 0, rl.stderr)
        self.assertNotIn("cmd power set-mode 1", self.read_calls())
        self.assertIn("BY_APP_BATTERY_SAVER=0", self.pf_state_path.read_text(encoding="utf-8"))

        # Without isForeground=true, Battery Saver should engage normally
        (self.state_dir / "dumpsys_activity_services").write_text(
            "  * ServiceRecord{123 u0 com.ollix.fogofworld/.TrackingService c:com.ollix.fogofworld}\n",
            encoding="utf-8",
        )
        self.calls_log.unlink(missing_ok=True)
        rl2 = self.run_script("lock")
        self.assertEqual(rl2.returncode, 0, rl2.stderr)
        self.assertIn("cmd power set-mode 1", self.read_calls())
        self.assertIn("BY_APP_BATTERY_SAVER=1", self.pf_state_path.read_text(encoding="utf-8"))

    def test_22_config_menu_action_and_set_subcommands(self):
        self.write_conf(
            "ENABLED=1\n"
            "ACTION_MODE=\"native\"\n"
            "PRIVILEGE_BACKEND=\"auto\"\n"
            "EXEMPT_APPS=\"com.a,com.b\"\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\n"
            "BATTERY_SAVER_PAUSE_ALL_APPS=1\n"
            "BATTERY_SAVER_EXEMPT_APPS=\"com.ollix.fogofworld\"\n"
        )
        # Root menu and Exemptions submenu (multi-value preview must NOT contain embedded commas)
        r_root = self.run_script("config-menu", "root")
        self.assertEqual(r_root.returncode, 0, r_root.stderr)
        self.assertIn("Battery Saver", r_root.stdout)
        self.assertIn("Global & Mode", r_root.stdout)

        r_ex = self.run_script("config-menu", "[应用豁免] Exemptions")
        self.assertEqual(r_ex.returncode, 0, r_ex.stderr)
        self.assertIn("com.a | com.b", r_ex.stdout)
        self.assertIn("APP_FEATURE_EXEMPTIONS", r_ex.stdout)
        self.assertIn("APP_FEATURE_EXEMPT_INCLUDE_FGS", r_ex.stdout)
        self.assertEqual(len(r_ex.stdout.strip().split(",")), 6)

        # Toggle LOCK_TRIGGER_MODE and SCREEN_LOCK_IMMEDIATE_COMPAT
        self.assertEqual(self.run_script("config-action", "LOCK_TRIGGER_MODE").stdout.strip(), "TOGGLED|LOCK_TRIGGER_MODE=screen_off")
        self.assertEqual(self.run_script("config-action", "LOCK_TRIGGER_MODE").stdout.strip(), "TOGGLED|LOCK_TRIGGER_MODE=keyguard")
        self.assertEqual(self.run_script("config-action", "LOCK_TRIGGER_MODE").stdout.strip(), "TOGGLED|LOCK_TRIGGER_MODE=auto")
        self.assertEqual(self.run_script("config-action", "SCREEN_LOCK_IMMEDIATE_COMPAT").stdout.strip(), "TOGGLED|SCREEN_LOCK_IMMEDIATE_COMPAT=0")
        self.assertEqual(self.run_script("config-action", "SCREEN_LOCK_IMMEDIATE_COMPAT").stdout.strip(), "TOGGLED|SCREEN_LOCK_IMMEDIATE_COMPAT=1")
        r_afe = self.run_script("config-set", "APP_FEATURE_EXEMPTIONS", "com.urbandroid.sleep:bt+mic")
        self.assertEqual(r_afe.returncode, 0, r_afe.stderr)
        self.assertIn('APP_FEATURE_EXEMPTIONS="com.urbandroid.sleep:bt+mic"', self.conf_path.read_text(encoding="utf-8"))

        r_bs = self.run_script("config-menu", "[省电/暂停应用] Battery Saver")
        self.assertEqual(r_bs.returncode, 0, r_bs.stderr)
        self.assertIn("BATTERY_SAVER_PAUSE_ALL_APPS", r_bs.stdout)
        self.assertIn("BATTERY_SAVER_EXEMPT_APPS", r_bs.stdout)

        # Boolean toggle
        r_t1 = self.run_script("config-action", "BATTERY_SAVER_ENABLE_ON_LOCK")
        self.assertEqual(r_t1.stdout.strip(), "TOGGLED|BATTERY_SAVER_ENABLE_ON_LOCK=0")
        r_t2 = self.run_script("config-action", "BATTERY_SAVER_ENABLE_ON_LOCK")
        self.assertEqual(r_t2.stdout.strip(), "TOGGLED|BATTERY_SAVER_ENABLE_ON_LOCK=1")

        # Enum toggles
        self.assertEqual(self.run_script("config-action", "ACTION_MODE").stdout.strip(), "TOGGLED|ACTION_MODE=shell")
        self.assertEqual(self.run_script("config-action", "PRIVILEGE_BACKEND").stdout.strip(), "TOGGLED|PRIVILEGE_BACKEND=root")
        self.assertEqual(self.run_script("config-action", "PRIVILEGE_BACKEND").stdout.strip(), "TOGGLED|PRIVILEGE_BACKEND=shizuku")
        self.assertEqual(self.run_script("config-action", "PRIVILEGE_BACKEND").stdout.strip(), "TOGGLED|PRIVILEGE_BACKEND=direct")
        self.assertEqual(self.run_script("config-action", "PRIVILEGE_BACKEND").stdout.strip(), "TOGGLED|PRIVILEGE_BACKEND=auto")

        # Prompt + set string
        self.assertEqual(
            self.run_script("config-action", "BATTERY_SAVER_EXEMPT_APPS").stdout.strip(),
            "PROMPT|com.ollix.fogofworld",
        )
        r_set = self.run_script("config-set", "BATTERY_SAVER_EXEMPT_APPS", "com.ollix.fogofworld,com.urbandroid.sleep")
        self.assertEqual(r_set.returncode, 0, r_set.stderr)
        self.assertIn('BATTERY_SAVER_EXEMPT_APPS="com.ollix.fogofworld,com.urbandroid.sleep"', self.conf_path.read_text(encoding="utf-8"))

        # Validation rejects unknown keys and non-integer LOCK_DELAY
        self.assertEqual(self.run_script("config-set", "NO_SUCH_KEY", "1").returncode, 2)
        self.assertEqual(self.run_script("config-set", "LOCK_DELAY", "abc").returncode, 2)

    def test_23_pending_id_gen_mismatch_aborts_without_fallback(self):
        self.write_conf("ACTION_MODE=native\nWIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=0\nKEEP_OFF_WHILE_LOCKED=1\n")

        # 1) Missing pending file -> commit-lock aborts with WARN, no fallback
        self.pf_pending_file.unlink(missing_ok=True)
        r_miss = self.run_script("commit-lock", "--gen", "100")
        self.assertEqual(r_miss.returncode, 0, r_miss.stderr)
        self.assertEqual(self.read_calls().strip(), "")
        self.assertIn("pending file missing", self.pf_log_path.read_text(encoding="utf-8"))

        # 2) Wrong PENDING_OP -> commit-lock aborts and preserves pending file
        self.pf_pending_file.write_text(
            "PENDING_OP=reblock\nPENDING_GEN=100\nPENDING_ID=id_rb\nPENDING_ITEMS=WIFI=disable\n",
            encoding="utf-8",
        )
        r_op = self.run_script("commit-lock", "--gen", "100")
        self.assertEqual(r_op.returncode, 0, r_op.stderr)
        self.assertEqual(self.read_calls().strip(), "")
        self.assertTrue(self.pf_pending_file.exists())

        # 3) Wrong PENDING_GEN -> commit-lock aborts and preserves pending file
        self.pf_pending_file.write_text(
            "PENDING_OP=lock\nPENDING_GEN=200\nPENDING_ID=id_200\nPENDING_ITEMS=WIFI=disable\n",
            encoding="utf-8",
        )
        r_gen = self.run_script("commit-lock", "--gen", "100")
        self.assertEqual(r_gen.returncode, 0, r_gen.stderr)
        self.assertEqual(self.read_calls().strip(), "")
        self.assertTrue(self.pf_pending_file.exists())

        # 4) Wrong PF_ENV_PENDING_ID -> commit-lock aborts and preserves pending file
        r_id = self.run_script("commit-lock", "--gen", "200", extra_env={"PF_ENV_PENDING_ID": "id_old"})
        self.assertEqual(r_id.returncode, 0, r_id.stderr)
        self.assertEqual(self.read_calls().strip(), "")
        self.assertTrue(self.pf_pending_file.exists())

        # 5) Wrong PENDING_ID on commit-reblock -> aborts without fallback
        self.pf_pending_file.write_text(
            "PENDING_OP=reblock\nPENDING_GEN=300\nPENDING_ID=rb_new\nPENDING_ITEMS=WIFI=disable\n",
            encoding="utf-8",
        )
        r_rb = self.run_script("commit-reblock", "--gen", "300", extra_env={"PF_ENV_PENDING_ID": "rb_old"})
        self.assertEqual(r_rb.returncode, 0, r_rb.stderr)
        self.assertEqual(self.read_calls().strip(), "")
        self.assertTrue(self.pf_pending_file.exists())

        # 6) Matching PLAN_ID commits cleanly
        rp = self.run_script("plan-lock", "--gen", "400")
        plan_id = ""
        for line in rp.stdout.splitlines():
            if line.startswith("PLAN_ID="):
                plan_id = line.split("=", 1)[1].strip()
        self.assertTrue(plan_id)
        rc = self.run_script("commit-lock", "--gen", "400", extra_env={"PF_ENV_PENDING_ID": plan_id})
        self.assertEqual(rc.returncode, 0, rc.stderr)
        self.assertIn("cmd wifi set-wifi-enabled disabled", self.read_calls())

    def test_24_mutex_owner_token_and_dead_pid_reclaim(self):
        # 1) Dead PID lockdir is reclaimed immediately even if timestamp is fresh
        self.pf_lockdir.mkdir(parents=True, exist_ok=True)
        (self.pf_lockdir / "pid").write_text("999999\n", encoding="utf-8")
        (self.pf_lockdir / "ts").write_text(f"{int(time.time())}\n", encoding="utf-8")
        (self.pf_lockdir / "token").write_text("dead_tok\n", encoding="utf-8")

        self.write_conf("ACTION_MODE=shell\nWIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=0\n")
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("cmd wifi set-wifi-enabled disabled", self.read_calls())
        self.assertFalse(self.pf_lockdir.exists())

        # 2) Live MSYS2 PID with fresh ts is NOT reclaimed and its token is preserved
        holder = subprocess.Popen(
            [MSYS_SH, "-c", "echo $$; /usr/bin/sleep 15"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            live_pid = holder.stdout.readline().strip()
            self.assertTrue(live_pid.isdigit(), f"Unexpected live_pid: {live_pid!r}")
            self.pf_lockdir.mkdir(parents=True, exist_ok=True)
            (self.pf_lockdir / "pid").write_text(f"{live_pid}\n", encoding="utf-8")
            (self.pf_lockdir / "ts").write_text(f"{int(time.time())}\n", encoding="utf-8")
            (self.pf_lockdir / "token").write_text("owner_B_tok\n", encoding="utf-8")
            r_blocked = self.run_script("lock")
            self.assertEqual(r_blocked.returncode, 1)
            self.assertTrue(self.pf_lockdir.exists())
            self.assertEqual((self.pf_lockdir / "token").read_text(encoding="utf-8").strip(), "owner_B_tok")
        finally:
            holder.terminate()
            holder.wait(timeout=5)
            holder.stdout.close()
            holder.stderr.close()
            shutil.rmtree(self.pf_lockdir, ignore_errors=True)

        # 3) Concurrent lock invocations do not leave stale lock or crash
        (self.state_dir / "dumpsys_wifi").write_text("Wi-Fi is enabled\n", encoding="utf-8")
        env = os.environ.copy()
        env["PATH"] = f"{to_posix(self.bin_dir)}:/usr/bin:/bin"
        env["PF_CONF"] = to_posix(self.conf_path)
        env["PF_STATE"] = to_posix(self.pf_state_path)
        env["PF_LOG"] = to_posix(self.pf_log_path)
        env["PF_LOCKDIR"] = to_posix(self.pf_lockdir)
        env["PF_GEN_FILE"] = to_posix(self.pf_gen_file)
        env["PF_PENDING_FILE"] = to_posix(self.pf_pending_file)
        env["PF_BOOT_ID_FILE"] = to_posix(self.boot_id_file)
        env["PF_SLEEP_CMD"] = "true"
        env["TMPDIR"] = to_posix(self.tmp)
        p1 = subprocess.Popen([MSYS_SH, to_posix(SCRIPT_PATH), "lock"], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        p2 = subprocess.Popen([MSYS_SH, to_posix(SCRIPT_PATH), "lock"], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        p1.wait(timeout=30)
        p2.wait(timeout=30)
        self.assertIn(0, (p1.returncode, p2.returncode))
        self.assertFalse(self.pf_lockdir.exists())

    def test_25_tristate_only_if_unused_fail_safe_on_unknown(self):
        self.write_conf(
            "ACTION_MODE=shell\n"
            "WIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=1\n"
            "BT_DISABLE_ON_LOCK=1\nBT_ONLY_IF_UNUSED=1\n"
            "DATA_DISABLE_ON_LOCK=1\nDATA_ONLY_IF_UNUSED=1\n"
            "LOCATION_DISABLE_ON_LOCK=1\nLOCATION_ONLY_IF_UNUSED=1\n"
            "MIC_DISABLE_ON_LOCK=1\nMIC_ONLY_IF_UNUSED=1\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\n"
            "NFC_DISABLE_ON_LOCK=0\nCAMERA_DISABLE_ON_LOCK=0\n"
        )
        # Empty/unrecognizable dumpsys outputs for connectivity, appops, audio, and no mIsPowered in power
        (self.state_dir / "dumpsys_connectivity").write_text("", encoding="utf-8")
        (self.state_dir / "dumpsys_appops").write_text("garbled output without location blocks\n", encoding="utf-8")
        (self.state_dir / "dumpsys_audio").write_text("", encoding="utf-8")
        (self.state_dir / "dumpsys_bt").write_text("  state: ON\n", encoding="utf-8")
        (self.state_dir / "dumpsys_power").write_text(
            "mWakefulness=Asleep\nBattery saver state machine:\n  Enabled=false\n", encoding="utf-8"
        )

        rs = self.run_script("status")
        self.assertEqual(rs.returncode, 0, rs.stderr)
        self.assertIn("connected=unknown", rs.stdout)
        self.assertIn("in_use=unknown", rs.stdout)
        self.assertIn("media_playing=unknown", rs.stdout)
        self.assertIn("charging=unknown", rs.stdout)

        # Wi-Fi, Location, Data, Battery Saver must all skip safely (no toggles)
        self.calls_log.unlink(missing_ok=True)
        rl = self.run_script("lock")
        self.assertEqual(rl.returncode, 0, rl.stderr)
        calls = self.read_calls()
        self.assertNotIn("wifi set-wifi-enabled disabled", calls)
        self.assertNotIn("svc data disable", calls)
        self.assertNotIn("location_mode 0", calls)
        self.assertNotIn("cmd power set-mode 1", calls)
        log_txt = self.pf_log_path.read_text(encoding="utf-8")
        self.assertIn("state unknown - fail-safe", log_txt)

        # Mic must also skip safely when audio dump is empty
        rm = self.run_script("lock-sensors")
        self.assertEqual(rm.returncode, 0, rm.stderr)
        sc = self.state_dir / "sensor_changes"
        sc_txt = sc.read_text(encoding="utf-8") if sc.exists() else ""
        self.assertNotIn("microphone:1", sc_txt)

        # BT with empty bluetooth_manager dump must also report unknown and skip
        (self.state_dir / "dumpsys_bt").write_text("", encoding="utf-8")
        rs2 = self.run_script("status")
        self.assertIn("bluetooth=unknown (connected=unknown)", rs2.stdout)

    def test_26_run_priv_quoting_and_config_validation(self):
        # 1) Root su -c quoting prevents command injection from battery_saver_constants
        pwn_marker = self.tmp / "pwned_marker"
        (self.state_dir / "su_available").write_text("1\n", encoding="utf-8")
        (self.state_dir / "setting_global_battery_saver_constants").write_text(
            f"oem_key=1;touch {to_posix(pwn_marker)}\n", encoding="utf-8"
        )
        self.write_conf(
            "PRIVILEGE_BACKEND=root\nACTION_MODE=shell\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\nBATTERY_SAVER_PAUSE_ALL_APPS=1\n"
            "WIFI_DISABLE_ON_LOCK=0\nBT_DISABLE_ON_LOCK=0\nLOCATION_DISABLE_ON_LOCK=0\nNFC_DISABLE_ON_LOCK=0\nCAMERA_DISABLE_ON_LOCK=0\n"
        )
        r_su = self.run_script("lock")
        self.assertEqual(r_su.returncode, 0, r_su.stderr)
        self.assertFalse(pwn_marker.exists(), "Shell injection occurred via run_priv su -c!")

        # 2) validate_config rejects/defaults invalid config values with WARN logs
        self.write_conf(
            "MAX_REBLOCKS_PER_LOCK=-1\n"
            "LOCK_DELAY=abc\n"
            "ACTION_MODE=bogus\n"
            "LOCK_TRIGGER_MODE=invalid\n"
            "PRIVILEGE_BACKEND=magic\n"
            "WIFI_DISABLE_ON_LOCK=maybe\n"
        )
        self.pf_log_path.unlink(missing_ok=True)
        rs = self.run_script("status")
        self.assertEqual(rs.returncode, 0, rs.stderr)
        self.assertIn("ACTION_MODE=native (effective=native)", rs.stdout)
        self.assertIn("LOCK_TRIGGER_MODE=auto", rs.stdout)
        self.assertIn("LOCK_DELAY=10", rs.stdout)
        self.assertIn("runs=0/5", rs.stdout)
        self.assertIn("PRIVILEGE_BACKEND=auto", rs.stdout)
        log_txt = self.pf_log_path.read_text(encoding="utf-8")
        self.assertIn("Invalid int LOCK_DELAY=abc", log_txt)
        self.assertIn("Invalid int MAX_REBLOCKS_PER_LOCK=-1", log_txt)
        self.assertIn("Invalid ACTION_MODE=bogus", log_txt)
        self.assertIn("Invalid LOCK_TRIGGER_MODE=invalid", log_txt)
        self.assertIn("Invalid bool WIFI_DISABLE_ON_LOCK=maybe", log_txt)

    def test_27_boot_id_reconciliation_clears_stale_ownership(self):
        self.write_conf("ACTION_MODE=shell\nWIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=0\nNFC_DISABLE_ON_LOCK=1\nNFC_AUTO_RETRY=0\n")
        rl = self.run_script("lock")
        self.assertEqual(rl.returncode, 0, rl.stderr)
        st = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("BY_APP_WIFI=1", st)
        self.assertIn("STATE_BOOT_ID=boot-uuid-1", st)

        # Simulate device reboot (boot_id changed)
        self.boot_id_file.write_text("boot-uuid-2\n", encoding="utf-8")
        self.calls_log.unlink(missing_ok=True)
        rs = self.run_script("status")
        self.assertEqual(rs.returncode, 0, rs.stderr)
        self.assertIn("by_app=wifi:0,bt:0,data:0,loc:0,nfc:0", rs.stdout)
        st2 = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("BY_APP_WIFI=0", st2)
        self.assertIn("STATE_BOOT_ID=boot-uuid-2", st2)
        self.assertIn("boot_id changed", self.pf_log_path.read_text(encoding="utf-8"))

    def test_28_immediate_screen_lock_compat(self):
        self.write_conf(
            "ACTION_MODE=shell\n"
            "SCREEN_LOCK_IMMEDIATE_COMPAT=1\n"
            "LOCK_TRIGGER_MODE=auto\n"
            "WIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=0\n"
            "CAMERA_DISABLE_ON_LOCK=1\n"
        )
        # Screen is OFF but keyguard is OFF (Screen Lock = None/Swipe) and dumpsys shows awake/no keyguard
        (self.state_dir / "dumpsys_power").write_text("mWakefulness=Awake\nmIsPowered=false\n", encoding="utf-8")
        (self.state_dir / "dumpsys_window").write_text("mDreamingLockscreen=false\n", encoding="utf-8")
        rl = self.run_script("lock", extra_env={"PF_ENV_SCREEN": "off", "PF_ENV_KEYG": "off"})
        self.assertEqual(rl.returncode, 0, rl.stderr)
        self.assertIn("cmd wifi set-wifi-enabled disabled", self.read_calls())

        # Empty power & window dumpsys fail-closed (treated as locked)
        (self.state_dir / "dumpsys_power").write_text("", encoding="utf-8")
        (self.state_dir / "dumpsys_window").write_text("", encoding="utf-8")
        (self.state_dir / "dumpsys_wifi").write_text("Wi-Fi is enabled\n", encoding="utf-8")
        self.calls_log.unlink(missing_ok=True)
        rl2 = self.run_script("lock")
        self.assertEqual(rl2.returncode, 0, rl2.stderr)
        self.assertIn("cmd wifi set-wifi-enabled disabled", self.read_calls())

        # LOCK_TRIGGER_MODE=screen_off treats PF_ENV_SCREEN=on as unlocked even if keyguard=on
        self.write_conf("ACTION_MODE=shell\nLOCK_TRIGGER_MODE=screen_off\nWIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=0\n")
        (self.state_dir / "dumpsys_wifi").write_text("Wi-Fi is enabled\n", encoding="utf-8")
        self.calls_log.unlink(missing_ok=True)
        rl3 = self.run_script("lock", extra_env={"PF_ENV_SCREEN": "on", "PF_ENV_KEYG": "on"})
        self.assertEqual(rl3.returncode, 0, rl3.stderr)
        self.assertEqual(self.read_calls().strip(), "")

        # sensor_privacy refusal under immediate lock logs WARN and returns 0
        self.write_conf("SCREEN_LOCK_IMMEDIATE_COMPAT=1\nCAMERA_DISABLE_ON_LOCK=1\n")
        (self.state_dir / "sensor_noop").write_text("1\n", encoding="utf-8")
        rs = self.run_script("lock-sensors", extra_env={"PF_ENV_SCREEN": "off", "PF_ENV_KEYG": "on"})
        self.assertEqual(rs.returncode, 0, rs.stderr)
        self.assertIn("immediate keyguard lock", self.pf_log_path.read_text(encoding="utf-8"))

    def test_29_per_app_feature_exemptions(self):
        # Sleep as Android in foreground -> skip BT + Mic, still disable Wi-Fi, NFC, Camera
        (self.state_dir / "dumpsys_bt").write_text("  state: ON\n", encoding="utf-8")
        (self.state_dir / "dumpsys_activity").write_text(
            "topResumedActivity=ActivityRecord{123 u0 com.urbandroid.sleep/.alarmclock.AlarmClock t1}\n",
            encoding="utf-8",
        )
        self.write_conf(
            "ACTION_MODE=shell\n"
            "EXEMPT_APPS=\"\"\n"
            "APP_FEATURE_EXEMPTIONS=\"com.urbandroid.sleep:bt+mic,com.google.android.apps.recorder:mic\"\n"
            "APP_FEATURE_EXEMPT_INCLUDE_FGS=1\n"
            "WIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=0\n"
            "BT_DISABLE_ON_LOCK=1\nBT_ONLY_IF_UNUSED=0\n"
            "NFC_DISABLE_ON_LOCK=1\nNFC_AUTO_RETRY=0\n"
            "CAMERA_DISABLE_ON_LOCK=1\n"
            "MIC_DISABLE_ON_LOCK=1\nMIC_ONLY_IF_UNUSED=0\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=0\n"
        )
        r_sens = self.run_script("lock-sensors")
        self.assertEqual(r_sens.returncode, 0, r_sens.stderr)
        sc = (self.state_dir / "sensor_changes").read_text(encoding="utf-8")
        self.assertIn("camera:1", sc)
        self.assertNotIn("microphone:1", sc)

        r_lock = self.run_script("lock")
        self.assertEqual(r_lock.returncode, 0, r_lock.stderr)
        calls = self.read_calls()
        self.assertIn("cmd wifi set-wifi-enabled disabled", calls)
        self.assertIn("cmd nfc disable-nfc", calls)
        self.assertNotIn("svc bluetooth disable", calls)

        # Recorder running as foreground service (not foreground activity) -> skip Mic only
        (self.state_dir / "dumpsys_activity").write_text(
            "topResumedActivity=ActivityRecord{123 u0 com.example.other/.Main t1}\n",
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_activity_services").write_text(
            "  * ServiceRecord{123 u0 com.google.android.apps.recorder/.RecordingService c:com.google.android.apps.recorder}\n"
            "    isForeground=true foregroundId=2\n",
            encoding="utf-8",
        )
        (self.state_dir / "sensor_changes").unlink(missing_ok=True)
        (self.state_dir / "dumpsys_sensor").write_text(
            "users=[\n  {\n    user_id=0\n    sensors=[\n"
            "      {\n        sensor=1\n        toggles={\n          state_type=2\n        }\n      }\n"
            "      {\n        sensor=2\n        toggles={\n          state_type=2\n        }\n      }\n"
            "    ]\n  }\n]\n",
            encoding="utf-8",
        )
        r_sens2 = self.run_script("lock-sensors")
        self.assertEqual(r_sens2.returncode, 0, r_sens2.stderr)
        sc2 = (self.state_dir / "sensor_changes").read_text(encoding="utf-8")
        self.assertIn("camera:1", sc2)
        self.assertNotIn("microphone:1", sc2)

        # APP_FEATURE_EXEMPT_INCLUDE_FGS=0 ignores FGS and disables mic
        self.write_conf(
            "ACTION_MODE=shell\n"
            "APP_FEATURE_EXEMPTIONS=\"com.google.android.apps.recorder:mic\"\n"
            "APP_FEATURE_EXEMPT_INCLUDE_FGS=0\n"
            "CAMERA_DISABLE_ON_LOCK=0\n"
            "MIC_DISABLE_ON_LOCK=1\nMIC_ONLY_IF_UNUSED=0\n"
        )
        (self.state_dir / "sensor_changes").unlink(missing_ok=True)
        r_sens3 = self.run_script("lock-sensors")
        self.assertEqual(r_sens3.returncode, 0, r_sens3.stderr)
        sc3 = (self.state_dir / "sensor_changes").read_text(encoding="utf-8")
        self.assertIn("microphone:1", sc3)

    def test_30_scoped_app_feature_exemptions_and_bs_whitelist(self):
        rules = (
            "com.urbandroid.sleep@fg:bt+battery_saver,"
            "com.urbandroid.sleep@run:mic,"
            "com.ollix.fogofworld@fg:battery_saver,"
            "com.ollix.fogofworld@run:location+airplane"
        )
        # 1) Sleep as Android running as background FGS only (NOT foreground):
        #    @run:mic skips mic; @fg:bt+battery_saver does NOT skip bt or battery_saver.
        (self.state_dir / "dumpsys_bt").write_text("  state: ON\n", encoding="utf-8")
        (self.state_dir / "dumpsys_activity").write_text(
            "topResumedActivity=ActivityRecord{123 u0 com.example.other/.Main t1}\n",
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_activity_services").write_text(
            "  * ServiceRecord{123 u0 com.urbandroid.sleep/.TrackingService c:com.urbandroid.sleep}\n"
            "    isForeground=true foregroundId=1\n"
            "  * ServiceRecord{456 u0 com.ollix.fogofworld/.GpsService c:com.ollix.fogofworld}\n"
            "    isForeground=true foregroundId=2\n",
            encoding="utf-8",
        )
        self.write_conf(
            "ACTION_MODE=shell\n"
            f'APP_FEATURE_EXEMPTIONS="{rules}"\n'
            "APP_FEATURE_EXEMPT_INCLUDE_FGS=0\n"
            "WIFI_DISABLE_ON_LOCK=0\n"
            "BT_DISABLE_ON_LOCK=1\nBT_ONLY_IF_UNUSED=0\n"
            "LOCATION_DISABLE_ON_LOCK=1\nLOCATION_ONLY_IF_UNUSED=0\n"
            "AIRPLANE_ENABLE_ON_LOCK=1\n"
            "NFC_DISABLE_ON_LOCK=0\n"
            "CAMERA_DISABLE_ON_LOCK=0\n"
            "MIC_DISABLE_ON_LOCK=1\nMIC_ONLY_IF_UNUSED=0\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\n"
            "BATTERY_SAVER_EXEMPT_APPS=\"\"\n"
            "BATTERY_SAVER_ALWAYS_WHITELIST_APPS=\"com.google.android.dialer,com.google.android.apps.recorder\"\n"
        )
        r_sens = self.run_script("lock-sensors")
        self.assertEqual(r_sens.returncode, 0, r_sens.stderr)
        sc = self.state_dir / "sensor_changes"
        self.assertNotIn("microphone:1", sc.read_text(encoding="utf-8") if sc.exists() else "")

        self.calls_log.unlink(missing_ok=True)
        r_lock = self.run_script("lock")
        self.assertEqual(r_lock.returncode, 0, r_lock.stderr)
        calls = self.read_calls()
        # BT and Battery Saver MUST act (because @fg did not match background FGS)
        self.assertIn("svc bluetooth disable", calls)
        self.assertIn("cmd power set-mode 1", calls)
        # Always-whitelist MUST be invoked
        self.assertIn("cmd deviceidle whitelist +com.google.android.dialer", calls)
        self.assertIn("cmd deviceidle whitelist +com.google.android.apps.recorder", calls)
        # Location and Airplane MUST be skipped (because @run matched Fog of World FGS)
        self.assertNotIn("location_mode 0", calls)
        self.assertNotIn("airplane-mode enable", calls)

        # 2) Sleep as Android in foreground -> @fg skips BT and Battery Saver too
        (self.state_dir / "dumpsys_bt").write_text("  state: ON\n", encoding="utf-8")
        (self.state_dir / "dumpsys_power_bs").write_text(
            "Battery saver state machine:\n  Enabled=false\n", encoding="utf-8"
        )
        (self.state_dir / "dumpsys_power").write_text(
            (self.state_dir / "dumpsys_power_base").read_text(encoding="utf-8")
            + (self.state_dir / "dumpsys_power_bs").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_activity").write_text(
            "topResumedActivity=ActivityRecord{123 u0 com.urbandroid.sleep/.Main t1}\n",
            encoding="utf-8",
        )
        self.pf_state_path.unlink(missing_ok=True)
        self.calls_log.unlink(missing_ok=True)
        r_lock2 = self.run_script("lock")
        self.assertEqual(r_lock2.returncode, 0, r_lock2.stderr)
        calls2 = self.read_calls()
        self.assertNotIn("svc bluetooth disable", calls2)
        self.assertNotIn("cmd power set-mode 1", calls2)

    def test_31_dynamic_bs_whitelist_and_app_picker_subcommands(self):
        # 1) Dynamic per-app Battery Saver whitelist (bs_wl):
        #    Spotify in foreground -> Battery Saver STILL turns ON globally, Spotify is temporarily whitelisted
        #    and removed on unlock. An app ALREADY in deviceidle whitelist is NOT touched or removed.
        (self.state_dir / "dumpsys_activity").write_text(
            "topResumedActivity=ActivityRecord{123 u0 com.spotify.music/.MainActivity t1}\n",
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_deviceidle_wl").write_text(
            "user,com.urbandroid.sleep,10342\n",
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_activity_services").write_text(
            "  * ServiceRecord{123 u0 com.urbandroid.sleep/.TrackingService c:com.urbandroid.sleep}\n"
            "    isForeground=true foregroundId=1\n",
            encoding="utf-8",
        )
        self.write_conf(
            "ACTION_MODE=shell\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\n"
            "BATTERY_SAVER_DISABLE_ON_UNLOCK=1\n"
            "BATTERY_SAVER_EXEMPT_APPS=\"\"\n"
            "BATTERY_SAVER_ALWAYS_WHITELIST_APPS=\"\"\n"
            "APP_FEATURE_EXEMPTIONS=\"com.spotify.music@fg:bs_wl,com.urbandroid.sleep@run:bs_wl\"\n"
            "WIFI_DISABLE_ON_LOCK=0\nBT_DISABLE_ON_LOCK=0\nLOCATION_DISABLE_ON_LOCK=0\nNFC_DISABLE_ON_LOCK=0\nCAMERA_DISABLE_ON_LOCK=0\n"
        )
        self.calls_log.unlink(missing_ok=True)
        rl = self.run_script("lock")
        self.assertEqual(rl.returncode, 0, rl.stderr)
        calls = self.read_calls()
        # Global Battery Saver MUST still turn ON!
        self.assertIn("cmd power set-mode 1", calls)
        # Spotify added temporarily; Sleep (already whitelisted) NOT added
        self.assertIn("cmd deviceidle whitelist +com.spotify.music", calls)
        self.assertNotIn("cmd deviceidle whitelist +com.urbandroid.sleep", calls)
        st = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("TEMP_BS_WHITELIST_ADDED=com.spotify.music", st)

        # Unlock MUST remove only Spotify and NOT Sleep
        self.calls_log.unlink(missing_ok=True)
        ru = self.run_script("unlock")
        self.assertEqual(ru.returncode, 0, ru.stderr)
        ucalls = self.read_calls()
        self.assertIn("cmd deviceidle whitelist -com.spotify.music", ucalls)
        self.assertNotIn("cmd deviceidle whitelist -com.urbandroid.sleep", ucalls)
        st2 = self.pf_state_path.read_text(encoding="utf-8")
        self.assertIn("TEMP_BS_WHITELIST_ADDED=\n", st2)

        # 2) Friendly root menu & graphical app picker subcommands
        r_root = self.run_script("config-menu", "root")
        self.assertIn("总开关 ENABLED:", r_root.stdout)
        self.assertIn("图形化管理豁免应用", r_root.stdout)

        (self.state_dir / "pm_packages").write_text(
            "package:com.spotify.music\npackage:com.example.foo\n",
            encoding="utf-8",
        )
        r_apps = self.run_script("config-app-list")
        self.assertEqual(r_apps.returncode, 0, r_apps.stderr)
        self.assertIn("Spotify [com.spotify.music]", r_apps.stdout)
        self.assertIn("com.example.foo [com.example.foo]", r_apps.stdout)

        r_add = self.run_script(
            "config-exempt-add",
            "Spotify [com.spotify.music]",
            "@fg 仅前台生效",
            "bs_wl 仅对该App豁免省电,bt 不关蓝牙",
        )
        self.assertEqual(r_add.returncode, 0, r_add.stderr)
        self.assertEqual(r_add.stdout.strip(), "SAVED|com.spotify.music@fg:bs_wl+bt")

        r_list = self.run_script("config-exempt-list")
        self.assertIn("com.spotify.music@fg:bs_wl+bt", r_list.stdout)

        r_del = self.run_script("config-exempt-del", "com.spotify.music@fg:bs_wl+bt")
        self.assertEqual(r_del.returncode, 0, r_del.stderr)
        self.assertEqual(r_del.stdout.strip(), "DELETED|com.spotify.music@fg:bs_wl+bt")
        r_list2 = self.run_script("config-exempt-list")
        self.assertNotIn("com.spotify.music@fg:bs_wl+bt", r_list2.stdout)

    def test_32_locked_screen_fg_fallback_and_bs_location_mode(self):
        # 1) Android 17 locked screen drops mResumedActivity/topResumedActivity,
        #    leaving mFocusedApp / topDisplayFocusedRootTask / mLastPausedActivity.
        #    Fog of World @fg:bs_wl and @run:location+airplane must still match,
        #    temporarily whitelist Fog of World, and set location_mode=0 in battery_saver_constants.
        (self.state_dir / "dumpsys_activity").write_text(
            "  * Task{9c27332 #28360 type=standard A=10336:com.ollix.fogofworld U=0 visible=true visibleRequested=false}\n"
            "    mLastPausedActivity: ActivityRecord{17825597 u0 com.ollix.fogofworld/.MainActivity t28360}\n"
            "  topDisplayFocusedRootTask=Task{9c27332 #28360 type=standard A=10336:com.ollix.fogofworld}\n"
            "  mFocusedApp=ActivityRecord{17825597 u0 com.ollix.fogofworld/.MainActivity t28360}\n",
            encoding="utf-8",
        )
        (self.state_dir / "dumpsys_deviceidle_wl").write_text("", encoding="utf-8")
        (self.state_dir / "dumpsys_activity_services").write_text("", encoding="utf-8")
        (self.state_dir / "setting_global_battery_saver_constants").write_text(
            "force_all_apps_standby=true,location_mode=3,enable_quick_doze=true\n",
            encoding="utf-8",
        )
        self.write_conf(
            "ACTION_MODE=shell\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\n"
            "BATTERY_SAVER_DISABLE_ON_UNLOCK=1\n"
            "BATTERY_SAVER_PAUSE_ALL_APPS=1\n"
            "BATTERY_SAVER_EXEMPT_APPS=\"\"\n"
            "BATTERY_SAVER_ALWAYS_WHITELIST_APPS=\"\"\n"
            "LOCATION_DISABLE_ON_LOCK=1\n"
            "APP_FEATURE_EXEMPTIONS=\"com.ollix.fogofworld@fg:bs_wl,com.ollix.fogofworld@run:location+airplane\"\n"
            "WIFI_DISABLE_ON_LOCK=0\nBT_DISABLE_ON_LOCK=0\nNFC_DISABLE_ON_LOCK=0\nCAMERA_DISABLE_ON_LOCK=0\nMIC_DISABLE_ON_LOCK=0\n"
        )
        self.calls_log.unlink(missing_ok=True)
        rl = self.run_script("lock")
        self.assertEqual(rl.returncode, 0, rl.stderr)
        calls = self.read_calls()
        self.assertIn("cmd deviceidle whitelist +com.ollix.fogofworld", calls)
        self.assertIn("location_mode=0", (self.state_dir / "setting_global_battery_saver_constants").read_text(encoding="utf-8"))
        self.assertNotIn("location_mode 0", calls)  # secure location_mode must NOT be disabled

        # 2) Unlock removes temporary whitelist and restores original battery_saver_constants (location_mode=3)
        self.calls_log.unlink(missing_ok=True)
        ru = self.run_script("unlock")
        self.assertEqual(ru.returncode, 0, ru.stderr)
        ucalls = self.read_calls()
        self.assertIn("cmd deviceidle whitelist -com.ollix.fogofworld", ucalls)
        restored = (self.state_dir / "setting_global_battery_saver_constants").read_text(encoding="utf-8")
        self.assertIn("location_mode=3", restored)

        # 3) topDisplayFocusedRootTask-only fallback (no mFocusedApp, no mResumedActivity)
        (self.state_dir / "dumpsys_activity").write_text(
            "  topDisplayFocusedRootTask=Task{9c27332 #28360 type=standard A=10336:com.ollix.fogofworld minWidth=945}\n",
            encoding="utf-8",
        )
        self.calls_log.unlink(missing_ok=True)
        rl2 = self.run_script("lock")
        self.assertEqual(rl2.returncode, 0, rl2.stderr)
        self.assertIn("cmd deviceidle whitelist +com.ollix.fogofworld", self.read_calls())

    def test_33_always_whitelist_skips_existing_packages(self):
        # Packages already present in dumpsys deviceidle whitelist must NOT trigger
        # redundant `cmd deviceidle whitelist +<pkg>` IPC calls on every lock.
        (self.state_dir / "dumpsys_deviceidle_wl").write_text(
            "user,com.google.android.dialer,10100\n",
            encoding="utf-8",
        )
        self.write_conf(
            "ACTION_MODE=shell\n"
            "BATTERY_SAVER_ENABLE_ON_LOCK=1\n"
            "BATTERY_SAVER_DISABLE_ON_UNLOCK=1\n"
            "BATTERY_SAVER_EXEMPT_APPS=\"\"\n"
            "BATTERY_SAVER_ALWAYS_WHITELIST_APPS=\"com.google.android.dialer,com.google.android.apps.recorder\"\n"
            "APP_FEATURE_EXEMPTIONS=\"\"\n"
            "WIFI_DISABLE_ON_LOCK=0\nBT_DISABLE_ON_LOCK=0\nLOCATION_DISABLE_ON_LOCK=0\nNFC_DISABLE_ON_LOCK=0\nCAMERA_DISABLE_ON_LOCK=0\nMIC_DISABLE_ON_LOCK=0\n"
        )
        self.calls_log.unlink(missing_ok=True)
        rl = self.run_script("lock")
        self.assertEqual(rl.returncode, 0, rl.stderr)
        calls = self.read_calls()
        self.assertNotIn("cmd deviceidle whitelist +com.google.android.dialer", calls)
        self.assertIn("cmd deviceidle whitelist +com.google.android.apps.recorder", calls)

    def test_34_export_and_import_rules_merge_and_replace(self):
        rules_path = self.state_dir / "portable.rules.conf"
        self.write_conf(
            "ENABLED=1\n"
            "ACTION_MODE=shell\n"
            'EXEMPT_APPS="com.alpha"\n'
            'WIFI_EXEMPT_SSIDS="HomeWiFi"\n'
            'APP_FEATURE_EXEMPTIONS="com.urbandroid.sleep@run:bt+mic,com.spotify.music@fg:bs_wl"\n'
            "APP_FEATURE_EXEMPT_INCLUDE_FGS=1\n"
            'BATTERY_SAVER_EXEMPT_APPS=""\n'
            'BATTERY_SAVER_ALWAYS_WHITELIST_APPS="com.google.android.dialer"\n'
        )
        rexp = self.run_script("export-rules", str(rules_path))
        self.assertEqual(rexp.returncode, 0, rexp.stderr)
        self.assertEqual(rexp.stdout.strip(), f"EXPORTED|{rules_path}")
        exported = rules_path.read_text(encoding="utf-8")
        self.assertIn('WIFI_EXEMPT_SSIDS="HomeWiFi"', exported)
        self.assertIn('com.urbandroid.sleep@run:bt+mic', exported)
        self.assertNotIn("ACTION_MODE", exported)
        self.assertNotIn("ENABLED=", exported)

        # Merge mode: override matching pkg@scope, preserve unrelated apps, deduplicate CSV, ignore ENABLED=0
        merge_file = self.state_dir / "incoming.rules.conf"
        merge_file.write_text(
            "ENABLED=0\n"
            "ACTION_MODE=native\n"
            'EXEMPT_APPS="com.alpha,com.beta"\n'
            'WIFI_EXEMPT_SSIDS="WorkWiFi"\n'
            'APP_FEATURE_EXEMPTIONS="com.urbandroid.sleep@run:bt+mic+bs_wl,com.new.app@fg:wifi"\n'
            "APP_FEATURE_EXEMPT_INCLUDE_FGS=0\n",
            encoding="utf-8",
        )
        rimp = self.run_script("import-rules", str(merge_file), "merge")
        self.assertEqual(rimp.returncode, 0, rimp.stderr)
        self.assertIn("IMPORTED|mode=merge|keys=4|", rimp.stdout)
        conf_after = self.conf_path.read_text(encoding="utf-8")
        self.assertIn("ENABLED=1", conf_after)
        self.assertIn("ACTION_MODE=shell", conf_after)
        self.assertIn('EXEMPT_APPS="com.alpha,com.beta"', conf_after)
        self.assertIn('WIFI_EXEMPT_SSIDS="HomeWiFi,WorkWiFi"', conf_after)
        self.assertIn("com.spotify.music@fg:bs_wl", conf_after)
        self.assertIn("com.urbandroid.sleep@run:bt+mic+bs_wl", conf_after)
        self.assertNotIn('com.urbandroid.sleep@run:bt+mic,', conf_after)
        self.assertIn("com.new.app@fg:wifi", conf_after)
        self.assertIn("APP_FEATURE_EXEMPT_INCLUDE_FGS=0", conf_after)

        # Replace mode: restores exported rules cleanly
        rrep = self.run_script("import-rules", str(rules_path), "replace")
        self.assertEqual(rrep.returncode, 0, rrep.stderr)
        self.assertIn("IMPORTED|mode=replace|keys=6|", rrep.stdout)
        conf_rep = self.conf_path.read_text(encoding="utf-8")
        self.assertIn('WIFI_EXEMPT_SSIDS="HomeWiFi"', conf_rep)
        self.assertIn('EXEMPT_APPS="com.alpha"', conf_rep)
        self.assertNotIn("com.new.app", conf_rep)
        self.assertIn("APP_FEATURE_EXEMPT_INCLUDE_FGS=1", conf_rep)


if __name__ == "__main__":
    unittest.main(verbosity=2)
