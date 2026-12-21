#!/system/bin/sh
# PrivacyFlip4Tasker core engine (POSIX sh compatible with Android toybox/mksh)
# Ported from https://github.com/dorumrr/privacyFlip (MIT License)

PF_CONF="${PF_CONF:-/sdcard/Tasker/configs/privacyflip.conf}"
PF_STATE="${PF_STATE:-/sdcard/Tasker/configs/privacyflip.state}"
PF_LOG="${PF_LOG:-/sdcard/Tasker/log/privacyflip.log}"
PF_SLEEP_CMD="${PF_SLEEP_CMD:-sleep}"

# ---------- Defaults (match config/privacyflip.conf.example) ----------
ENABLED=1
LOCK_DELAY=10
UNLOCK_DELAY=0
DEBUG_LOG=1
EXEMPT_APPS=""
WIFI_EXEMPT_SSIDS=""

WIFI_DISABLE_ON_LOCK=1
WIFI_ENABLE_ON_UNLOCK=1
WIFI_ONLY_IF_UNUSED=1
WIFI_ONLY_IF_NOT_ENABLED=1

BT_DISABLE_ON_LOCK=1
BT_ENABLE_ON_UNLOCK=1
BT_ONLY_IF_UNUSED=1
BT_ONLY_IF_NOT_ENABLED=1

DATA_DISABLE_ON_LOCK=0
DATA_ENABLE_ON_UNLOCK=0
DATA_ONLY_IF_UNUSED=1
DATA_ONLY_IF_NOT_ENABLED=1

LOCATION_DISABLE_ON_LOCK=1
LOCATION_ENABLE_ON_UNLOCK=1
LOCATION_ONLY_IF_UNUSED=1
LOCATION_ONLY_IF_NOT_ENABLED=1

NFC_DISABLE_ON_LOCK=1
NFC_ENABLE_ON_UNLOCK=1
NFC_AUTO_RETRY=1
NFC_ONLY_IF_NOT_ENABLED=1

CAMERA_DISABLE_ON_LOCK=1
CAMERA_ENABLE_ON_UNLOCK=1
CAMERA_ONLY_IF_NOT_ENABLED=1

MIC_DISABLE_ON_LOCK=0
MIC_ENABLE_ON_UNLOCK=0
MIC_ONLY_IF_UNUSED=1
MIC_ONLY_IF_NOT_ENABLED=1

AIRPLANE_ENABLE_ON_LOCK=0
AIRPLANE_DISABLE_ON_UNLOCK=0
AIRPLANE_ONLY_IF_BY_APP=1

BATTERY_SAVER_ENABLE_ON_LOCK=1
BATTERY_SAVER_DISABLE_ON_UNLOCK=1
BATTERY_SAVER_ONLY_IF_BY_APP=1

# State flags
BY_APP_WIFI=0
BY_APP_BT=0
BY_APP_DATA=0
BY_APP_LOCATION=0
BY_APP_NFC=0
BY_APP_CAMERA=0
BY_APP_MIC=0
BY_APP_AIRPLANE=0
BY_APP_BATTERY_SAVER=0

# ---------- Helpers ----------
ensure_parent_dir() {
    _dir=$(dirname "$1")
    [ -d "$_dir" ] || mkdir -p "$_dir" 2>/dev/null || true
}

log_msg() {
    _level="$1"
    shift
    _msg="$*"
    if [ "$DEBUG_LOG" = "1" ] || [ "$_level" = "ERR" ]; then
        ensure_parent_dir "$PF_LOG"
        _ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "0000-00-00 00:00:00")
        printf '%s [%s] %s\n' "$_ts" "$_level" "$_msg" >> "$PF_LOG" 2>/dev/null || true
    fi
}

load_config() {
    if [ -f "$PF_CONF" ]; then
        # shellcheck disable=SC1090
        . "$PF_CONF"
    fi
}

load_state() {
    if [ -f "$PF_STATE" ]; then
        # shellcheck disable=SC1090
        . "$PF_STATE"
    fi
}

save_state() {
    ensure_parent_dir "$PF_STATE"
    cat > "$PF_STATE" <<EOF
BY_APP_WIFI=$BY_APP_WIFI
BY_APP_BT=$BY_APP_BT
BY_APP_DATA=$BY_APP_DATA
BY_APP_LOCATION=$BY_APP_LOCATION
BY_APP_NFC=$BY_APP_NFC
BY_APP_CAMERA=$BY_APP_CAMERA
BY_APP_MIC=$BY_APP_MIC
BY_APP_AIRPLANE=$BY_APP_AIRPLANE
BY_APP_BATTERY_SAVER=$BY_APP_BATTERY_SAVER
EOF
}

csv_contains() {
    _haystack="$1"
    _needle="$2"
    [ -z "$_haystack" ] && return 1
    [ -z "$_needle" ] && return 1
    _old_ifs="$IFS"
    IFS=','
    for _item in $_haystack; do
        _trimmed=$(printf '%s' "$_item" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        if [ -n "$_trimmed" ] && [ "$_trimmed" = "$_needle" ]; then
            IFS="$_old_ifs"
            return 0
        fi
    done
    IFS="$_old_ifs"
    return 1
}

get_sdk_int() {
    _sdk=$(getprop ro.build.version.sdk 2>/dev/null | tr -d '\r ')
    case "$_sdk" in
        ''|*[!0-9]*) echo "0" ;;
        *) echo "$_sdk" ;;
    esac
}

# ---------- Status readers (stdout: enabled | disabled | unknown) ----------
get_wifi_state() {
    _out=$(dumpsys wifi 2>/dev/null | grep 'Wi-Fi is' | head -n 1 | tr '[:upper:]' '[:lower:]')
    case "$_out" in
        *"wi-fi is enabled"*) echo "enabled"; return 0 ;;
        *"wi-fi is disabled"*) echo "disabled"; return 0 ;;
    esac
    _val=$(settings get global wifi_on 2>/dev/null | tr -d '\r ')
    case "$_val" in
        1|2) echo "enabled" ;;
        0|3) echo "disabled" ;;
        *) echo "unknown" ;;
    esac
}

get_bt_state() {
    _out=$(dumpsys bluetooth_manager 2>/dev/null | grep -E '^ *(enabled|state):' | head -n 5 | tr '[:upper:]' '[:lower:]')
    _st=$(printf '%s\n' "$_out" | sed -nE 's/.*state:[[:space:]]*([a-z_]+).*/\1/p' | head -n 1)
    if [ -n "$_st" ]; then
        case "$_st" in
            on) echo "enabled"; return 0 ;;
            off|ble_on) echo "disabled"; return 0 ;;
            *) echo "unknown"; return 0 ;;
        esac
    fi
    _en=$(printf '%s\n' "$_out" | sed -nE 's/.*enabled:[[:space:]]*(true|false).*/\1/p' | head -n 1)
    if [ "$_en" = "true" ]; then
        echo "enabled"; return 0
    elif [ "$_en" = "false" ]; then
        echo "disabled"; return 0
    fi
    _val=$(settings get global bluetooth_on 2>/dev/null | tr -d '\r ')
    case "$_val" in
        1) echo "enabled" ;;
        0) echo "disabled" ;;
        *) echo "unknown" ;;
    esac
}

get_data_state() {
    _subid=$(dumpsys telephony.registry 2>/dev/null | grep -m1 'mActiveDataSubId=' | sed 's/.*=//' | tr -d '\r ')
    _phoneid=""
    _line=""
    if [ -n "$_subid" ]; then
        _phoneid=$(dumpsys telephony.registry 2>/dev/null | grep "phoneId=[0-9]* subId=$_subid " | sed -nE '$s/.*phoneId=([0-9]+).*/\1/p' | tr -d '\r ')
    fi
    if [ -n "$_phoneid" ] && [ -n "$_subid" ]; then
        _line=$(dumpsys telephony.registry 2>/dev/null | awk -v id="$_phoneid" -v s="$_subid" '
            /^ *Phone Id=/ {
                f = (id != "" && s ~ /^[0-9]+$/ && $0 ~ ("^ *Phone Id=" id "$"))
            }
            f && /mIsDataEnabled=/ { print; found=1; exit }
            END { if (found==0) exit 1 }
        ' 2>/dev/null)
    fi
    if [ -n "$_line" ]; then
        _val=$(echo "$_line" | tr '[:upper:]' '[:lower:]' | sed -nE 's/.*misdataenabled=(true|false).*/\1/p')
        if [ "$_val" = "true" ]; then echo "enabled"; return 0; fi
        if [ "$_val" = "false" ]; then echo "disabled"; return 0; fi
    fi
    case "$_subid" in
        ''|-*) : ;;
        *)
            _sv=$(settings get global "mobile_data$_subid" 2>/dev/null | tr -d '\r ')
            case "$_sv" in
                1) echo "enabled"; return 0 ;;
                0) echo "disabled"; return 0 ;;
            esac
            ;;
    esac
    _first=$(dumpsys telephony.registry 2>/dev/null | grep -m1 'mIsDataEnabled=' | tr '[:upper:]' '[:lower:]' | sed -nE 's/.*misdataenabled=(true|false).*/\1/p')
    if [ "$_first" = "true" ]; then echo "enabled"; return 0; fi
    if [ "$_first" = "false" ]; then echo "disabled"; return 0; fi
    _val=$(settings get global mobile_data 2>/dev/null | tr -d '\r ')
    case "$_val" in
        1) echo "enabled" ;;
        0) echo "disabled" ;;
        *) echo "unknown" ;;
    esac
}

get_location_state() {
    _val=$(settings get secure location_mode 2>/dev/null | tr -d '\r ')
    case "$_val" in
        0) echo "disabled" ;;
        1|2|3) echo "enabled" ;;
        *) echo "unknown" ;;
    esac
}

get_nfc_state() {
    _out=$(dumpsys nfc 2>/dev/null | grep 'mState=' | head -n 1 | tr '[:upper:]' '[:lower:]')
    case "$_out" in
        *"mstate=turning on"*|*"mstate=on"*) echo "enabled" ;;
        *"mstate=turning off"*|*"mstate=off"*) echo "disabled" ;;
        *) echo "unknown" ;;
    esac
}

# Sensor IDs in dumpsys sensor_privacy: 1 = microphone, 2 = camera
# state_type=1 means privacy ON (sensor disabled/blocked); state_type=2 means privacy OFF (sensor enabled/allowed)
get_sensor_state() {
    _sid="$1"
    _st=$(dumpsys sensor_privacy 2>/dev/null | awk -v sid="$_sid" '
        /user_id=0([^0-9]|$)/ { inu=1; ins=0; next }
        /user_id=[0-9]+/ { inu=0; ins=0; next }
        inu && $0 ~ ("sensor=" sid "([^0-9]|$)") { ins=1; next }
        inu && /sensor=[0-9]+/ { ins=0; next }
        inu && ins && /state_type=/ {
            val=$0
            sub(/.*state_type=/, "", val)
            gsub(/[^0-9]/, "", val)
            print val
            found=1
            exit
        }
        END { if (found==0) exit 1 }
    ' 2>/dev/null | tr -d '\r ')
    case "$_st" in
        1) echo "disabled" ;;
        2) echo "enabled" ;;
        *) echo "unknown" ;;
    esac
}

get_airplane_state() {
    _val=$(settings get global airplane_mode_on 2>/dev/null | tr -d '\r ')
    case "$_val" in
        1) echo "enabled" ;;
        0) echo "disabled" ;;
        *) echo "unknown" ;;
    esac
}

get_battery_saver_state() {
    _out=$(dumpsys power 2>/dev/null | grep -A3 'Battery saver state machine:' | grep -m1 'Enabled=' | tr '[:upper:]' '[:lower:]')
    _val=$(printf '%s\n' "$_out" | sed -nE 's/.*enabled=(true|false).*/\1/p')
    if [ "$_val" = "true" ]; then echo "enabled"; return 0; fi
    if [ "$_val" = "false" ]; then echo "disabled"; return 0; fi
    _low=$(settings get global low_power 2>/dev/null | tr -d '\r ')
    case "$_low" in
        1) echo "enabled" ;;
        0) echo "disabled" ;;
        *) echo "unknown" ;;
    esac
}

# ---------- Smart detection & exemption checks (0 = true, 1 = false) ----------
is_screen_locked() {
    _pwr=$(dumpsys power 2>/dev/null | grep -m1 'mWakefulness=')
    case "$_pwr" in
        *Asleep*|*Dozing*) return 0 ;;
    esac
    _win=$(dumpsys window 2>/dev/null | grep -E 'mDreamingLockscreen=|isStatusBarKeyguard=|mShowingLockscreen=')
    case "$_win" in
        *"mDreamingLockscreen=true"*|*"isStatusBarKeyguard=true"*|*"mShowingLockscreen=true"*) return 0 ;;
    esac
    return 1
}

get_foreground_pkg() {
    _line=$(dumpsys activity activities 2>/dev/null | grep -E 'mResumedActivity|topResumedActivity' | head -n 1)
    if [ -z "$_line" ]; then
        echo ""
        return 1
    fi
    _pkg=$(printf '%s\n' "$_line" | sed -nE 's/.*[[:space:]]([A-Za-z0-9._-]+)\/[A-Za-z0-9._$-]+.*/\1/p' | head -n 1 | tr -d '\r ')
    echo "$_pkg"
    [ -n "$_pkg" ]
}

is_exempt_app_foreground() {
    [ -z "$EXEMPT_APPS" ] && return 1
    _fg=$(get_foreground_pkg)
    if [ -n "$_fg" ] && csv_contains "$EXEMPT_APPS" "$_fg"; then
        log_msg "INFO" "Exempt foreground app active: $_fg"
        return 0
    fi
    return 1
}

is_hotspot_active() {
    _out=$(dumpsys tethering 2>/dev/null | grep -A6 'Tether state:')
    if printf '%s\n' "$_out" | grep -Eiq '(wlan[0-9]+|softap[0-9]+|ap[0-9]+|swlan0)[[:space:]]*-[[:space:]]*TetheredState'; then
        return 0
    fi
    return 1
}

get_wifi_ssid() {
    _line=$(dumpsys wifi 2>/dev/null | grep -m1 'mWifiInfo SSID:' | tr -d '\r')
    _ssid=$(printf '%s\n' "$_line" | sed -nE 's/.*SSID: "([^"]*)".*/\1/p')
    if [ "$_ssid" = "<unknown ssid>" ] || [ -z "$_ssid" ]; then
        echo ""
        return 1
    fi
    echo "$_ssid"
    return 0
}

is_wifi_ssid_exempt() {
    [ -z "$WIFI_EXEMPT_SSIDS" ] && return 1
    _ssid=$(get_wifi_ssid)
    if [ -n "$_ssid" ] && csv_contains "$WIFI_EXEMPT_SSIDS" "$_ssid"; then
        return 0
    fi
    return 1
}

is_wifi_connected() {
    _out=$(dumpsys connectivity 2>/dev/null | grep -E 'WIFI.*(CONNECTED|state)' | head -n 5 | tr '[:lower:]' '[:upper:]')
    case "$_out" in
        *"WIFI CONNECTED"*) return 0 ;;
    esac
    if printf '%s\n' "$_out" | grep -Eq 'WIFI.*CONNECTED'; then
        return 0
    fi
    if printf '%s\n' "$_out" | grep -q 'TRANSPORTS: WIFI' && printf '%s\n' "$_out" | grep -q 'VALIDATED'; then
        return 0
    fi
    return 1
}

is_bt_connected() {
    if dumpsys bluetooth_manager 2>/dev/null | grep -Eiq 'ConnectionState:[[:space:]]*STATE_CONNECTED|mConnectionState=2|CONNECTION_STATE_CONNECTED'; then
        return 0
    fi
    if dumpsys audio 2>/dev/null | grep -Eiq 'Devices:.*(bt_a2dp|bt_sco|ble_headset|ble_speaker|ble_broadcast)'; then
        return 0
    fi
    return 1
}

is_location_in_use() {
    _out=$(dumpsys appops 2>/dev/null | awk '
        /^    Package / {
            pkg = $0
            sub(/^    Package /, "", pkg)
            sub(/:$/, "", pkg)
        }
        /^      [^ ]/ {
            if ($0 ~ /^      (COARSE_LOCATION|FINE_LOCATION|MONITOR_LOCATION|MONITOR_HIGH_POWER_LOCATION) \(/) {
                inloc = 1
                sawblock = 1
            } else {
                inloc = 0
            }
        }
        inloc && pkg != "android" && /Running start at/ {
            print
            found = 1
        }
        inloc && pkg != "android" && /Access:/ && $0 ~ /\(-([0-9][0-9]?[0-9]?ms|[0-5]s[0-9]+ms)\)/ {
            print
            found = 1
        }
        END {
            if (found==0) {
                if (sawblock) print "NONE"
                else print "NOBLOCKS"
            }
        }
    ' 2>/dev/null)
    [ -n "$_out" ] || return 1
    case "$_out" in
        *NONE*|*NOBLOCKS*) return 1 ;;
        *) return 0 ;;
    esac
}

is_media_playing() {
    if dumpsys audio 2>/dev/null | grep -Eiq 'state:started|isMusicActive=true|AudioPlaybackConfiguration.*state:started'; then
        return 0
    fi
    return 1
}

is_mic_in_use() {
    # 1. Active phone or VoIP call (use current mAudioModeOwner, avoid historical event log lines)
    if dumpsys audio 2>/dev/null | grep -Eiq 'mAudioModeOwner:.*mMode=[23]|^mode=MODE_IN_CALL|^mode=MODE_IN_COMMUNICATION|^mode:MODE_IN_CALL|^mode:MODE_IN_COMMUNICATION'; then
        return 0
    fi
    # 2. Active background/foreground recording session (Sleep as Android, Pixel Recorder, etc.)
    _rec=$(dumpsys audio 2>/dev/null | awk '
        /RecordingActivityMonitor/ { inrec = 1; next }
        inrec && /^[A-Z][a-zA-Z]+ActivityMonitor|^[A-Za-z ]+dump:/ { inrec = 0 }
        inrec && /AudioRecordingConfiguration|rec update riid|session:|pack:/ {
            if ($0 !~ /silenced:true|release|stop/) {
                if ($0 ~ /AudioRecordingConfiguration|riid:|clientUid=|pack:/) {
                    found = 1
                    print
                }
            }
        }
        END { if (found==0) exit 1 }
    ' 2>/dev/null)
    if [ -n "$_rec" ]; then
        return 0
    fi
    return 1
}

is_charging() {
    _out=$(dumpsys power 2>/dev/null | grep -m1 'mIsPowered=' | tr '[:upper:]' '[:lower:]')
    case "$_out" in
        *"mispowered=true"*) return 0 ;;
    esac
    return 1
}

# ---------- Toggle executors ----------
set_wifi() {
    if [ "$1" = "enable" ]; then
        svc wifi enable >/dev/null 2>&1
    else
        svc wifi disable >/dev/null 2>&1
    fi
}

set_bt() {
    if [ "$1" = "enable" ]; then
        svc bluetooth enable >/dev/null 2>&1
    else
        svc bluetooth disable >/dev/null 2>&1
    fi
}

set_data() {
    if [ "$1" = "enable" ]; then
        svc data enable >/dev/null 2>&1
    else
        svc data disable >/dev/null 2>&1
    fi
}

set_location() {
    if [ "$1" = "enable" ]; then
        settings put secure location_mode 3 >/dev/null 2>&1
    else
        settings put secure location_mode 0 >/dev/null 2>&1
    fi
}

nfc_cmd_once() {
    _dir="$1"
    _sdk=$(get_sdk_int)
    if [ "$_sdk" -ge 35 ] 2>/dev/null; then
        if [ "$_dir" = "enable" ]; then
            cmd nfc enable-nfc >/dev/null 2>&1 || svc nfc enable >/dev/null 2>&1
        else
            cmd nfc disable-nfc '[persist]' >/dev/null 2>&1 || svc nfc disable >/dev/null 2>&1
        fi
    else
        if [ "$_dir" = "enable" ]; then
            svc nfc enable >/dev/null 2>&1 || cmd nfc enable >/dev/null 2>&1
        else
            svc nfc disable >/dev/null 2>&1 || cmd nfc disable >/dev/null 2>&1
        fi
    fi
}

set_nfc() {
    _dir="$1"
    nfc_cmd_once "$_dir"
    if [ "$_dir" = "disable" ] && [ "$NFC_AUTO_RETRY" = "1" ]; then
        "$PF_SLEEP_CMD" 0.5 2>/dev/null || sleep 1
        _st=$(get_nfc_state)
        if [ "$_st" = "enabled" ]; then
            log_msg "WARN" "NFC re-enabled right after disable; starting auto-retry"
            _attempt=1
            while [ "$_attempt" -le 3 ]; do
                nfc_cmd_once "disable"
                "$PF_SLEEP_CMD" 0.3 2>/dev/null || sleep 1
                _st=$(get_nfc_state)
                if [ "$_st" = "disabled" ]; then
                    log_msg "INFO" "NFC disabled on retry attempt $_attempt"
                    return 0
                fi
                _attempt=$((_attempt + 1))
            done
            log_msg "WARN" "NFC still did not read back as disabled after 3 retries (state=$_st)"
            return 1
        fi
    fi
    return 0
}

# set_sensor <camera|microphone> <enable|disable>
# enable = allow access (sensor_privacy disable); disable = block access (sensor_privacy enable)
set_sensor() {
    _name="$1"
    _action="$2"
    if [ "$_action" = "enable" ]; then
        cmd sensor_privacy disable 0 "$_name" >/dev/null 2>&1
    else
        cmd sensor_privacy enable 0 "$_name" >/dev/null 2>&1
    fi
}

set_airplane() {
    if [ "$1" = "enable" ]; then
        cmd connectivity airplane-mode enable >/dev/null 2>&1
    else
        cmd connectivity airplane-mode disable >/dev/null 2>&1
    fi
}

set_battery_saver() {
    if [ "$1" = "enable" ]; then
        cmd power set-mode 1 >/dev/null 2>&1
    else
        cmd power set-mode 0 >/dev/null 2>&1
    fi
}

# ---------- Subcommands ----------
cmd_lock_sensors() {
    if [ "$ENABLED" != "1" ]; then
        log_msg "INFO" "lock-sensors skipped: global ENABLED=0"
        return 0
    fi
    if is_exempt_app_foreground; then
        log_msg "INFO" "lock-sensors skipped: exempt app in foreground"
        return 0
    fi

    if [ "$CAMERA_DISABLE_ON_LOCK" = "1" ]; then
        _cam=$(get_sensor_state 2)
        if [ "$_cam" = "disabled" ]; then
            log_msg "INFO" "Camera already disabled"
        else
            if set_sensor camera disable; then
                BY_APP_CAMERA=1
                log_msg "INFO" "Camera disabled on lock"
            else
                log_msg "WARN" "Camera disable failed"
            fi
        fi
    fi

    if [ "$MIC_DISABLE_ON_LOCK" = "1" ]; then
        if [ "$MIC_ONLY_IF_UNUSED" = "1" ] && is_mic_in_use; then
            log_msg "INFO" "Microphone in use (call or active recording) - skipping disable"
        else
            _mic=$(get_sensor_state 1)
            if [ "$_mic" = "disabled" ]; then
                log_msg "INFO" "Microphone already disabled"
            else
                if set_sensor microphone disable; then
                    BY_APP_MIC=1
                    log_msg "INFO" "Microphone disabled on lock"
                else
                    log_msg "WARN" "Microphone disable failed"
                fi
            fi
        fi
    fi

    save_state
}

cmd_lock() {
    if [ "$ENABLED" != "1" ]; then
        log_msg "INFO" "lock skipped: global ENABLED=0"
        return 0
    fi
    if ! is_screen_locked; then
        log_msg "INFO" "lock aborted: screen is no longer locked"
        return 0
    fi
    if is_exempt_app_foreground; then
        log_msg "INFO" "lock skipped: exempt app in foreground"
        return 0
    fi

    _hotspot=0
    if is_hotspot_active; then
        _hotspot=1
        log_msg "INFO" "Hotspot active: skipping Wi-Fi, Mobile Data, and Airplane Mode"
    fi

    # Wi-Fi
    if [ "$WIFI_DISABLE_ON_LOCK" = "1" ]; then
        if [ "$_hotspot" = "1" ]; then
            log_msg "INFO" "Wi-Fi skipped (hotspot active)"
        elif is_wifi_ssid_exempt; then
            _ssid=$(get_wifi_ssid)
            log_msg "INFO" "Wi-Fi skipped (exempt SSID: $_ssid)"
        elif [ "$WIFI_ONLY_IF_UNUSED" = "1" ] && is_wifi_connected; then
            log_msg "INFO" "Wi-Fi skipped (connected)"
        else
            _ws=$(get_wifi_state)
            if [ "$_ws" = "disabled" ]; then
                log_msg "INFO" "Wi-Fi already disabled"
            else
                set_wifi disable
                BY_APP_WIFI=1
                log_msg "INFO" "Wi-Fi disabled on lock"
            fi
        fi
    fi

    # Bluetooth
    if [ "$BT_DISABLE_ON_LOCK" = "1" ]; then
        if [ "$BT_ONLY_IF_UNUSED" = "1" ] && is_bt_connected; then
            log_msg "INFO" "Bluetooth skipped (device connected)"
        else
            _bs=$(get_bt_state)
            if [ "$_bs" = "disabled" ]; then
                log_msg "INFO" "Bluetooth already disabled"
            else
                set_bt disable
                BY_APP_BT=1
                log_msg "INFO" "Bluetooth disabled on lock"
            fi
        fi
    fi

    # Mobile Data
    if [ "$DATA_DISABLE_ON_LOCK" = "1" ]; then
        if [ "$_hotspot" = "1" ]; then
            log_msg "INFO" "Mobile Data skipped (hotspot active)"
        elif [ "$DATA_ONLY_IF_UNUSED" = "1" ] && is_media_playing; then
            log_msg "INFO" "Mobile Data skipped (media playing)"
        else
            _ds=$(get_data_state)
            if [ "$_ds" = "disabled" ]; then
                log_msg "INFO" "Mobile Data already disabled"
            else
                set_data disable
                BY_APP_DATA=1
                log_msg "INFO" "Mobile Data disabled on lock"
            fi
        fi
    fi

    # Location
    if [ "$LOCATION_DISABLE_ON_LOCK" = "1" ]; then
        if [ "$LOCATION_ONLY_IF_UNUSED" = "1" ] && is_location_in_use; then
            log_msg "INFO" "Location skipped (in use)"
        else
            _ls=$(get_location_state)
            if [ "$_ls" = "disabled" ]; then
                log_msg "INFO" "Location already disabled"
            else
                set_location disable
                BY_APP_LOCATION=1
                log_msg "INFO" "Location disabled on lock"
            fi
        fi
    fi

    # NFC
    if [ "$NFC_DISABLE_ON_LOCK" = "1" ]; then
        _ns=$(get_nfc_state)
        if [ "$_ns" = "disabled" ]; then
            log_msg "INFO" "NFC already disabled"
        else
            if set_nfc disable; then
                BY_APP_NFC=1
                log_msg "INFO" "NFC disabled on lock"
            fi
        fi
    fi

    # Airplane Mode
    if [ "$AIRPLANE_ENABLE_ON_LOCK" = "1" ]; then
        if [ "$_hotspot" = "1" ]; then
            log_msg "INFO" "Airplane Mode skipped (hotspot active)"
        else
            _as=$(get_airplane_state)
            if [ "$_as" = "enabled" ]; then
                log_msg "INFO" "Airplane Mode already enabled"
            else
                set_airplane enable
                BY_APP_AIRPLANE=1
                log_msg "INFO" "Airplane Mode enabled on lock"
            fi
        fi
    fi

    # Battery Saver
    if [ "$BATTERY_SAVER_ENABLE_ON_LOCK" = "1" ]; then
        if is_charging; then
            log_msg "INFO" "Battery Saver skipped (device is charging)"
        else
            _bvs=$(get_battery_saver_state)
            if [ "$_bvs" = "enabled" ]; then
                log_msg "INFO" "Battery Saver already enabled"
            else
                set_battery_saver enable
                _after=$(get_battery_saver_state)
                if [ "$_after" = "enabled" ]; then
                    BY_APP_BATTERY_SAVER=1
                    log_msg "INFO" "Battery Saver enabled on lock"
                else
                    log_msg "WARN" "Battery Saver did not read back as enabled (state=$_after)"
                fi
            fi
        fi
    fi

    save_state
}

cmd_unlock() {
    if [ "$ENABLED" != "1" ]; then
        log_msg "INFO" "unlock skipped: global ENABLED=0"
        return 0
    fi

    if [ "$UNLOCK_DELAY" -gt 0 ] 2>/dev/null; then
        "$PF_SLEEP_CMD" "$UNLOCK_DELAY"
    fi

    # Restore sensors immediately
    if [ "$CAMERA_ENABLE_ON_UNLOCK" = "1" ]; then
        _cam=$(get_sensor_state 2)
        if [ "$CAMERA_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_cam" = "enabled" ]; then
            log_msg "INFO" "Camera already enabled on unlock"
        else
            set_sensor camera enable
            log_msg "INFO" "Camera enabled on unlock"
        fi
        BY_APP_CAMERA=0
    fi

    if [ "$MIC_ENABLE_ON_UNLOCK" = "1" ]; then
        _mic=$(get_sensor_state 1)
        if [ "$MIC_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_mic" = "enabled" ]; then
            log_msg "INFO" "Microphone already enabled on unlock"
        else
            set_sensor microphone enable
            log_msg "INFO" "Microphone enabled on unlock"
        fi
        BY_APP_MIC=0
    fi

    # Protection modes (turn OFF on unlock)
    if [ "$AIRPLANE_DISABLE_ON_UNLOCK" = "1" ]; then
        if [ "$AIRPLANE_ONLY_IF_BY_APP" = "1" ] && [ "$BY_APP_AIRPLANE" != "1" ]; then
            log_msg "INFO" "Airplane Mode left on (not enabled by PrivacyFlip)"
        else
            set_airplane disable
            log_msg "INFO" "Airplane Mode disabled on unlock"
        fi
        BY_APP_AIRPLANE=0
    fi

    if [ "$BATTERY_SAVER_DISABLE_ON_UNLOCK" = "1" ]; then
        if [ "$BATTERY_SAVER_ONLY_IF_BY_APP" = "1" ] && [ "$BY_APP_BATTERY_SAVER" != "1" ]; then
            log_msg "INFO" "Battery Saver left on (not enabled by PrivacyFlip)"
        else
            set_battery_saver disable
            log_msg "INFO" "Battery Saver disabled on unlock"
        fi
        BY_APP_BATTERY_SAVER=0
    fi

    # Regular radios & services
    if [ "$WIFI_ENABLE_ON_UNLOCK" = "1" ]; then
        _ws=$(get_wifi_state)
        if [ "$WIFI_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_ws" = "enabled" ]; then
            log_msg "INFO" "Wi-Fi already enabled on unlock"
        else
            set_wifi enable
            log_msg "INFO" "Wi-Fi enabled on unlock"
        fi
        BY_APP_WIFI=0
    fi

    if [ "$BT_ENABLE_ON_UNLOCK" = "1" ]; then
        _bs=$(get_bt_state)
        if [ "$BT_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_bs" = "enabled" ]; then
            log_msg "INFO" "Bluetooth already enabled on unlock"
        else
            set_bt enable
            log_msg "INFO" "Bluetooth enabled on unlock"
        fi
        BY_APP_BT=0
    fi

    if [ "$DATA_ENABLE_ON_UNLOCK" = "1" ]; then
        _ds=$(get_data_state)
        if [ "$DATA_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_ds" = "enabled" ]; then
            log_msg "INFO" "Mobile Data already enabled on unlock"
        else
            set_data enable
            log_msg "INFO" "Mobile Data enabled on unlock"
        fi
        BY_APP_DATA=0
    fi

    if [ "$LOCATION_ENABLE_ON_UNLOCK" = "1" ]; then
        _ls=$(get_location_state)
        if [ "$LOCATION_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_ls" = "enabled" ]; then
            log_msg "INFO" "Location already enabled on unlock"
        else
            set_location enable
            log_msg "INFO" "Location enabled on unlock"
        fi
        BY_APP_LOCATION=0
    fi

    if [ "$NFC_ENABLE_ON_UNLOCK" = "1" ]; then
        _ns=$(get_nfc_state)
        if [ "$NFC_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_ns" = "enabled" ]; then
            log_msg "INFO" "NFC already enabled on unlock"
        else
            set_nfc enable
            log_msg "INFO" "NFC enabled on unlock"
        fi
        BY_APP_NFC=0
    fi

    save_state
}

cmd_toggle() {
    ensure_parent_dir "$PF_CONF"
    if [ ! -f "$PF_CONF" ]; then
        echo "ENABLED=0" > "$PF_CONF"
        echo "PrivacyFlip: OFF"
        log_msg "INFO" "toggle: created config with ENABLED=0"
        return 0
    fi
    if [ "$ENABLED" = "1" ]; then
        _new=0
        _label="OFF"
    else
        _new=1
        _label="ON"
    fi
    if grep -q '^ENABLED=' "$PF_CONF"; then
        _tmp="${PF_CONF}.tmp"
        sed "s/^ENABLED=.*/ENABLED=$_new/" "$PF_CONF" > "$_tmp" && mv "$_tmp" "$PF_CONF"
    else
        printf '\nENABLED=%s\n' "$_new" >> "$PF_CONF"
    fi
    log_msg "INFO" "toggle: ENABLED=$_new"
    echo "PrivacyFlip: $_label"
}

cmd_status() {
    _ssid=$(get_wifi_ssid || true)
    _ssid_exempt="no"
    is_wifi_ssid_exempt && _ssid_exempt="yes"
    _hotspot="no"
    is_hotspot_active && _hotspot="yes"
    _wifi_conn="no"
    is_wifi_connected && _wifi_conn="yes"
    _bt_conn="no"
    is_bt_connected && _bt_conn="yes"
    _loc_use="no"
    is_location_in_use && _loc_use="yes"
    _media="no"
    is_media_playing && _media="yes"
    _mic_use="no"
    is_mic_in_use && _mic_use="yes"
    _chg="no"
    is_charging && _chg="yes"
    _fg=$(get_foreground_pkg || true)

    cat <<EOF
ENABLED=$ENABLED
LOCK_DELAY=$LOCK_DELAY
UNLOCK_DELAY=$UNLOCK_DELAY
wifi=$(get_wifi_state) (connected=$_wifi_conn, ssid=${_ssid:-none}, exempt=$_ssid_exempt)
bluetooth=$(get_bt_state) (connected=$_bt_conn)
mobile_data=$(get_data_state) (media_playing=$_media)
location=$(get_location_state) (in_use=$_loc_use)
nfc=$(get_nfc_state)
camera=$(get_sensor_state 2)
microphone=$(get_sensor_state 1) (in_use=$_mic_use)
airplane_mode=$(get_airplane_state)
battery_saver=$(get_battery_saver_state) (charging=$_chg)
hotspot_active=$_hotspot
foreground_pkg=${_fg:-none}
by_app=wifi:$BY_APP_WIFI,bt:$BY_APP_BT,data:$BY_APP_DATA,loc:$BY_APP_LOCATION,nfc:$BY_APP_NFC,cam:$BY_APP_CAMERA,mic:$BY_APP_MIC,air:$BY_APP_AIRPLANE,bs:$BY_APP_BATTERY_SAVER
EOF
}

# ---------- Main ----------
load_config
load_state

_cmd="${1:-status}"
case "$_cmd" in
    lock-sensors) cmd_lock_sensors ;;
    lock) cmd_lock ;;
    unlock) cmd_unlock ;;
    toggle) cmd_toggle ;;
    status) cmd_status ;;
    get-lock-delay) echo "$LOCK_DELAY" ;;
    *)
        echo "Usage: $0 {lock-sensors|lock|unlock|toggle|status|get-lock-delay}" >&2
        exit 2
        ;;
esac
