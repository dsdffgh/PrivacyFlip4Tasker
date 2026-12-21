import os
import stat
import shutil
import subprocess
import tempfile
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
        self.conf_path = self.tmp / "privacyflip.conf"
        self.pf_state_path = self.tmp / "privacyflip.state"
        self.pf_log_path = self.tmp / "privacyflip.log"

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

        self._mk_mock("getprop", f'''
if [ "$1" = "ro.build.version.sdk" ]; then
    cat "{sd}/sdk" 2>/dev/null || echo "35"
fi
''')
        self._mk_mock("dumpsys", f'''
svc="$1"
case "$svc" in
    wifi) cat "{sd}/dumpsys_wifi" 2>/dev/null ;;
    bluetooth_manager) cat "{sd}/dumpsys_bt" 2>/dev/null ;;
    telephony.registry) cat "{sd}/dumpsys_tel" 2>/dev/null ;;
    nfc) cat "{sd}/dumpsys_nfc" 2>/dev/null ;;
    sensor_privacy) cat "{sd}/dumpsys_sensor" 2>/dev/null ;;
    power) cat "{sd}/dumpsys_power" 2>/dev/null ;;
    window) cat "{sd}/dumpsys_window" 2>/dev/null ;;
    activity) cat "{sd}/dumpsys_activity" 2>/dev/null ;;
    tethering) cat "{sd}/dumpsys_tethering" 2>/dev/null ;;
    connectivity) cat "{sd}/dumpsys_connectivity" 2>/dev/null ;;
    appops) cat "{sd}/dumpsys_appops" 2>/dev/null ;;
    audio) cat "{sd}/dumpsys_audio" 2>/dev/null ;;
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
    echo "mState=off" > "{sd}/dumpsys_nfc"
elif [ "$1" = "nfc" ] && [ "$2" = "enable" ]; then
    echo "mState=on" > "{sd}/dumpsys_nfc"
fi
''')
        self._mk_mock("cmd", f'''
echo "cmd $*" >> "{clog}"
if [ "$1" = "power" ] && [ "$2" = "set-mode" ]; then
    if [ -f "{sd}/charging_refuse_bs" ]; then
        exit 0
    fi
    if [ "$3" = "1" ]; then
        printf "Battery saver state machine:\\n  Enabled=true\\n" > "{sd}/dumpsys_power_bs"
    else
        printf "Battery saver state machine:\\n  Enabled=false\\n" > "{sd}/dumpsys_power_bs"
    fi
    cat "{sd}/dumpsys_power_base" "{sd}/dumpsys_power_bs" > "{sd}/dumpsys_power" 2>/dev/null || true
elif [ "$1" = "nfc" ] && [ "$2" = "disable-nfc" ]; then
    if [ -f "{sd}/nfc_bounce_once" ]; then
        rm -f "{sd}/nfc_bounce_once"
        echo "mState=on" > "{sd}/dumpsys_nfc"
    else
        echo "mState=off" > "{sd}/dumpsys_nfc"
    fi
elif [ "$1" = "nfc" ] && [ "$2" = "enable-nfc" ]; then
    echo "mState=on" > "{sd}/dumpsys_nfc"
elif [ "$1" = "sensor_privacy" ]; then
    target_sensor="$4"
    if [ "$2" = "enable" ]; then new_st="1"; else new_st="2"; fi
    echo "$target_sensor:$new_st" >> "{sd}/sensor_changes"
fi
''')

        # Default fixtures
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
        (self.state_dir / "dumpsys_sensor").write_text(
            "users=[\n  {\n    user_id=0\n    sensors=[\n"
            "      {\n        sensor=1\n        toggles={\n          state_type=2\n        }\n      }\n"
            "      {\n        sensor=2\n        toggles={\n          state_type=2\n        }\n      }\n"
            "    ]\n  }\n]\n",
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
        (self.state_dir / "dumpsys_connectivity").write_text("", encoding="utf-8")
        (self.state_dir / "dumpsys_appops").write_text("", encoding="utf-8")
        (self.state_dir / "dumpsys_audio").write_text("mode=MODE_NORMAL\n", encoding="utf-8")

    def write_conf(self, content: str):
        self.conf_path.write_text(content, encoding="utf-8", newline="\n")

    def run_script(self, *args: str) -> subprocess.CompletedProcess:
        env = os.environ.copy()
        env["PATH"] = f"{to_posix(self.bin_dir)}:/usr/bin:/bin"
        env["PF_CONF"] = to_posix(self.conf_path)
        env["PF_STATE"] = to_posix(self.pf_state_path)
        env["PF_LOG"] = to_posix(self.pf_log_path)
        env["PF_SLEEP_CMD"] = "true"
        return subprocess.run(
            [MSYS_SH, to_posix(SCRIPT_PATH), *args],
            env=env,
            capture_output=True,
            text=True,
            encoding="utf-8",
        )

    def read_calls(self) -> str:
        return self.calls_log.read_text(encoding="utf-8") if self.calls_log.exists() else ""

    def test_01_status_parsing(self):
        r = self.run_script("status")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("wifi=enabled", r.stdout)
        self.assertIn("ssid=HomeWiFi", r.stdout)
        self.assertIn("bluetooth=disabled", r.stdout)  # BLE_ON maps to disabled
        self.assertIn("mobile_data=enabled", r.stdout)  # dual-SIM active subId=2 -> Phone Id=1
        self.assertIn("location=enabled", r.stdout)
        self.assertIn("nfc=enabled", r.stdout)
        self.assertIn("camera=enabled", r.stdout)
        self.assertIn("microphone=enabled", r.stdout)
        self.assertIn("airplane_mode=disabled", r.stdout)
        self.assertIn("battery_saver=disabled", r.stdout)

    def test_02_wifi_exempt_ssid_skips_disable(self):
        self.write_conf('WIFI_EXEMPT_SSIDS="HomeWiFi,WorkWiFi"\nWIFI_ONLY_IF_UNUSED=0\n')
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("svc wifi disable", self.read_calls())

    def test_03_hotspot_active_skips_wifi_data_airplane(self):
        (self.state_dir / "dumpsys_tethering").write_text(
            "Tether state:\n  ap0 - TetheredState\n", encoding="utf-8"
        )
        self.write_conf("WIFI_DISABLE_ON_LOCK=1\nWIFI_ONLY_IF_UNUSED=0\nDATA_DISABLE_ON_LOCK=1\nAIRPLANE_ENABLE_ON_LOCK=1\n")
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.read_calls()
        self.assertNotIn("svc wifi disable", calls)
        self.assertNotIn("svc data disable", calls)
        self.assertNotIn("airplane-mode enable", calls)

    def test_04_exempt_foreground_app_skips_all_lock_actions(self):
        (self.state_dir / "dumpsys_activity").write_text(
            "topResumedActivity=ActivityRecord{123 u0 com.urbandroid.sleep/.Main t1}\n",
            encoding="utf-8",
        )
        self.write_conf('EXEMPT_APPS="com.urbandroid.sleep"\nWIFI_ONLY_IF_UNUSED=0\n')
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.read_calls().strip(), "")

    def test_05_nfc_auto_retry_on_bounce(self):
        (self.state_dir / "nfc_bounce_once").write_text("1", encoding="utf-8")
        self.write_conf("NFC_DISABLE_ON_LOCK=1\nNFC_AUTO_RETRY=1\n")
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.read_calls()
        self.assertGreaterEqual(calls.count("cmd nfc disable-nfc"), 2)

    def test_06_charging_skips_battery_saver(self):
        (self.state_dir / "dumpsys_power_base").write_text(
            "mWakefulness=Asleep\nmIsPowered=true\n", encoding="utf-8"
        )
        (self.state_dir / "dumpsys_power").write_text(
            (self.state_dir / "dumpsys_power_base").read_text(encoding="utf-8")
            + (self.state_dir / "dumpsys_power_bs").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        self.write_conf("BATTERY_SAVER_ENABLE_ON_LOCK=1\n")
        r = self.run_script("lock")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("cmd power set-mode 1", self.read_calls())

    def test_07_battery_saver_only_if_by_app(self):
        # Case A: enabled by PrivacyFlip -> disabled on unlock
        self.write_conf("BATTERY_SAVER_ENABLE_ON_LOCK=1\nBATTERY_SAVER_DISABLE_ON_UNLOCK=1\nBATTERY_SAVER_ONLY_IF_BY_APP=1\n")
        self.run_script("lock")
        self.calls_log.unlink(missing_ok=True)
        self.run_script("unlock")
        self.assertIn("cmd power set-mode 0", self.read_calls())

        # Case B: enabled manually by user -> NOT disabled on unlock
        self.pf_state_path.write_text("BY_APP_BATTERY_SAVER=0\n", encoding="utf-8")
        self.calls_log.unlink(missing_ok=True)
        self.run_script("unlock")
        self.assertNotIn("cmd power set-mode 0", self.read_calls())

    def test_08_mic_skipped_when_recording_active(self):
        (self.state_dir / "dumpsys_audio").write_text(
            "mode=MODE_NORMAL\n"
            "RecordingActivityMonitor dump time: 10:00:00\n"
            "  AudioRecordingConfiguration riid:42 session:123 pack:com.urbandroid.sleep silenced:false\n",
            encoding="utf-8",
        )
        self.write_conf("CAMERA_DISABLE_ON_LOCK=0\nMIC_DISABLE_ON_LOCK=1\nMIC_ONLY_IF_UNUSED=1\n")
        r = self.run_script("lock-sensors")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("cmd sensor_privacy enable 0 microphone", self.read_calls())

    def test_09_toggle_flips_enabled(self):
        self.write_conf("ENABLED=1\n")
        r1 = self.run_script("toggle")
        self.assertEqual(r1.returncode, 0, r1.stderr)
        self.assertIn("OFF", r1.stdout)
        self.assertIn("ENABLED=0", self.conf_path.read_text(encoding="utf-8"))

        r2 = self.run_script("toggle")
        self.assertEqual(r2.returncode, 0, r2.stderr)
        self.assertIn("ON", r2.stdout)
        self.assertIn("ENABLED=1", self.conf_path.read_text(encoding="utf-8"))

    def test_10_tasker_xml_valid(self):
        root = ET.parse(XML_PATH).getroot()
        self.assertEqual(root.tag, "TaskerData")
        self.assertEqual(list(root)[0].tag, "Project")
        self.assertEqual(root.attrib.get("tv"), "6.7.9")
        run_shells = root.findall(".//Action[code='123']")
        self.assertGreaterEqual(len(run_shells), 5)
        for act in run_shells:
            arg8 = act.find("./Int[@sr='arg8']")
            self.assertIsNotNone(arg8)
            self.assertEqual(arg8.attrib.get("val"), "1")


if __name__ == "__main__":
    unittest.main(verbosity=2)
