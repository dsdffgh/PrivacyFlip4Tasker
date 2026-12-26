#!/system/bin/sh
# PrivacyFlip4Tasker core engine (POSIX sh compatible with Android toybox/mksh)
# Ported from https://github.com/dorumrr/privacyFlip (MIT License)

PF_CONF="${PF_CONF:-/sdcard/Tasker/configs/privacyflip.conf}"
PF_STATE="${PF_STATE:-/sdcard/Tasker/configs/privacyflip.state}"
PF_LOG="${PF_LOG:-/sdcard/Tasker/log/privacyflip.log}"
PF_LOCKDIR="${PF_LOCKDIR:-$(dirname "$PF_STATE")/.privacyflip.lock}"
PF_GEN_FILE="${PF_GEN_FILE:-$(dirname "$PF_STATE")/.privacyflip.unlock_gen}"
PF_PENDING_FILE="${PF_PENDING_FILE:-$(dirname "$PF_STATE")/.privacyflip.pending}"
PF_FLIPENDO_FILE="${PF_FLIPENDO_FILE:-$(dirname "$PF_STATE")/.privacyflip.flipendo_checked}"
PF_RULES_FILE="${PF_RULES_FILE:-$(dirname "$PF_STATE")/privacyflip.rules.conf}"
PF_SLEEP_CMD="${PF_SLEEP_CMD:-sleep}"
PF_BOOT_ID_FILE="${PF_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"
PF_LOCK_STALE_SEC="${PF_LOCK_STALE_SEC:-180}"

# Optional Tasker native state overrides (avoid fragile dumpsys parsing when provided)
PF_ENV_BT_CONN="${PF_ENV_BT_CONN:-}"
PF_ENV_CHARGING="${PF_ENV_CHARGING:-}"
PF_ENV_WIFI_SSID="${PF_ENV_WIFI_SSID:-}"
PF_ENV_WIFI_CONN="${PF_ENV_WIFI_CONN:-}"
PF_ENV_GEN="${PF_ENV_GEN:-}"
PF_ENV_LOCKED="${PF_ENV_LOCKED:-}"
PF_ENV_ACTION_MODE="${PF_ENV_ACTION_MODE:-}"
PF_ENV_PENDING_ID="${PF_ENV_PENDING_ID:-}"
PF_ENV_SCREEN="${PF_ENV_SCREEN:-}"
PF_ENV_KEYG="${PF_ENV_KEYG:-}"

# ---------- Defaults (match config/privacyflip.conf.example) ----------
ENABLED=1
PRIVILEGE_BACKEND="auto"
ACTION_MODE="native"
KEEP_OFF_WHILE_LOCKED=0
MAX_REBLOCKS_PER_LOCK=5
LOCK_DELAY=10
UNLOCK_DELAY=0
DEBUG_LOG=1
MAX_LOG_LINES=300
RESTORE_ONLY_IF_BY_APP=1
SCREEN_LOCK_IMMEDIATE_COMPAT=1
LOCK_TRIGGER_MODE="auto"
EXEMPT_APPS=""
APP_FEATURE_EXEMPTIONS=""
APP_FEATURE_EXEMPT_INCLUDE_FGS=1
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
BATTERY_SAVER_EXEMPT_APPS="com.ollix.fogofworld"
BATTERY_SAVER_ALWAYS_WHITELIST_APPS=""
BATTERY_SAVER_PAUSE_ALL_APPS=1
BATTERY_SAVER_SKIP_WHEN_CHARGING=1

# Ownership state flags (1 = changed by PrivacyFlip4Tasker on lock)
BY_APP_WIFI=0
BY_APP_BT=0
BY_APP_DATA=0
BY_APP_LOCATION=0
BY_APP_NFC=0
BY_APP_CAMERA=0
BY_APP_MIC=0
BY_APP_AIRPLANE=0
BY_APP_BATTERY_SAVER=0
BY_APP_BS_CONSTANTS=0
ORIG_BS_CONSTANTS=""
TEMP_BS_WHITELIST_ADDED=""
REBLOCK_RUNS=0
STATE_BOOT_ID=""
STATE_LOCK_GEN=""

# Internal runtime state
_CACHE_DIR=""
_LOCK_HELD=0
_LOCK_TOKEN=""
_LOCK_GEN=""
_RESOLVED_BACKEND=""
_CACHED_FG_PKG=""
_CACHED_FG_PKG_SET=0
_EXEMPT_YES_FEATS=""
_EXEMPT_NO_FEATS=""

# ---------- Helpers ----------
ensure_parent_dir() {
    _dir=$(dirname "$1")
    [ -d "$_dir" ] || mkdir -p "$_dir" 2>/dev/null || true
}

init_cache_dir() {
    _base="${TMPDIR:-/data/local/tmp}"
    _try="${_base}/pf4t.$$"
    if mkdir -p "$_try" 2>/dev/null; then
        _CACHE_DIR="$_try"
        return 0
    fi
    _fallback="$(dirname "$PF_STATE")/.pf4t_cache.$$"
    if mkdir -p "$_fallback" 2>/dev/null; then
        _CACHE_DIR="$_fallback"
        return 0
    fi
    _CACHE_DIR=""
    return 1
}

release_lock() {
    if [ "$_LOCK_HELD" = "1" ] && [ -n "$_LOCK_TOKEN" ] && [ -f "$PF_LOCKDIR/token" ]; then
        _cur_tok=$(tr -d '\r ' < "$PF_LOCKDIR/token" 2>/dev/null || echo "")
        if [ "$_cur_tok" = "$_LOCK_TOKEN" ]; then
            rm -f "$PF_LOCKDIR/pid" "$PF_LOCKDIR/ts" "$PF_LOCKDIR/token" 2>/dev/null || true
            rmdir "$PF_LOCKDIR" 2>/dev/null || true
        else
            log_msg "WARN" "release_lock skipped: lock ownership changed"
        fi
    fi
    _LOCK_HELD=0
    _LOCK_TOKEN=""
}

cleanup() {
    release_lock
    if [ -n "$_CACHE_DIR" ] && [ -d "$_CACHE_DIR" ]; then
        rm -rf "$_CACHE_DIR" 2>/dev/null || true
    fi
}

trap cleanup EXIT INT TERM

acquire_lock() {
    ensure_parent_dir "$PF_LOCKDIR"
    _stale_sec="$PF_LOCK_STALE_SEC"
    case "$_stale_sec" in
        ''|*[!0-9]*) _stale_sec=180 ;;
    esac
    _tries=0
    while [ "$_tries" -lt 10 ]; do
        if mkdir "$PF_LOCKDIR" 2>/dev/null; then
            _LOCK_TOKEN="$$_$(date +%s 2>/dev/null || echo 0)_${_tries}"
            echo "$$" > "$PF_LOCKDIR/pid" 2>/dev/null || true
            date +%s > "$PF_LOCKDIR/ts" 2>/dev/null || true
            echo "$_LOCK_TOKEN" > "$PF_LOCKDIR/token" 2>/dev/null || true
            _LOCK_HELD=1
            return 0
        fi
        # Reclaim dead-PID lock immediately or stale lock older than PF_LOCK_STALE_SEC atomically
        _reclaim=0
        _lpid=""
        if [ -f "$PF_LOCKDIR/pid" ]; then
            _lpid=$(tr -d '\r ' < "$PF_LOCKDIR/pid" 2>/dev/null || echo "")
            case "$_lpid" in
                ''|*[!0-9]*) _lpid="" ;;
            esac
            if [ -n "$_lpid" ] && [ "$_lpid" -gt 0 ] 2>/dev/null; then
                _kerr=$(kill -0 "$_lpid" 2>&1)
                _krc=$?
                if [ "$_krc" -eq 0 ]; then
                    _pid_alive=1
                else
                    case "$_kerr" in
                        *perm*|*Perm*) _pid_alive=1 ;;
                        *) _pid_alive=0 ;;
                    esac
                fi
                if [ "$_pid_alive" = "0" ]; then
                    _reclaim=1
                fi
            fi
        fi
        if [ "$_reclaim" = "0" ] && [ -f "$PF_LOCKDIR/ts" ]; then
            _now=$(date +%s 2>/dev/null || echo 0)
            _lts=$(tr -d '\r ' < "$PF_LOCKDIR/ts" 2>/dev/null || echo 0)
            case "$_lts" in
                ''|*[!0-9]*) _lts=0 ;;
            esac
            if [ "$_now" -gt 0 ] && [ "$_lts" -gt 0 ] && [ $((_now - _lts)) -gt "$_stale_sec" ]; then
                _reclaim=1
            fi
        fi
        if [ "$_reclaim" = "1" ]; then
            _rec_dir="${PF_LOCKDIR}.reclaim.$$"
            if mv "$PF_LOCKDIR" "$_rec_dir" 2>/dev/null; then
                rm -rf "$_rec_dir" 2>/dev/null || true
            fi
            continue
        fi
        "$PF_SLEEP_CMD" 0.2 2>/dev/null || sleep 1
        _tries=$((_tries + 1))
    done
    log_msg "WARN" "Could not acquire lock $PF_LOCKDIR after 10 attempts"
    return 1
}

# Prints path to cached dumpsys output file (stdout); never stores large output in shell variables.
cached_dumpsys() {
    if [ -z "$_CACHE_DIR" ]; then
        init_cache_dir || true
    fi
    _safe=$(echo "$*" | tr '. ' '__')
    _file="$_CACHE_DIR/${_safe}.txt"
    if [ ! -f "$_file" ]; then
        dumpsys "$@" > "$_file" 2>/dev/null || : > "$_file"
    fi
    echo "$_file"
}

trim_log() {
    [ -f "$PF_LOG" ] || return 0
    _max="$MAX_LOG_LINES"
    case "$_max" in
        ''|*[!0-9]*) _max=300 ;;
    esac
    [ "$_max" -lt 10 ] && _max=10
    _lines=$(wc -l < "$PF_LOG" 2>/dev/null | tr -d '\r ' || echo 0)
    case "$_lines" in
        ''|*[!0-9]*) _lines=0 ;;
    esac
    if [ "$_lines" -gt "$_max" ]; then
        _keep=200
        [ "$_keep" -ge "$_max" ] && _keep=$((_max / 2))
        _tmp="${PF_LOG}.tmp.$$"
        tail -n "$_keep" "$PF_LOG" > "$_tmp" 2>/dev/null && mv -f "$_tmp" "$PF_LOG" 2>/dev/null || rm -f "$_tmp" 2>/dev/null
    fi
}

log_msg() {
    _level="$1"
    shift
    _msg="$*"
    if [ "$DEBUG_LOG" = "1" ] || [ "$_level" = "ERR" ]; then
        ensure_parent_dir "$PF_LOG"
        _ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "0000-00-00 00:00:00")
        echo "$_ts [$_level] $_msg" >> "$PF_LOG" 2>/dev/null || true
        trim_log
    fi
}

# Safe KEY=VALUE parser: handles Windows CRLF, comments, quotes, no code execution.
_strip_quotes() {
    _v="$1"
    case "$_v" in
        \"*\") _v="${_v#\"}"; _v="${_v%\"}" ;;
        \'*\') _v="${_v#\'}"; _v="${_v%\'}" ;;
    esac
    echo "$_v"
}

_assign_kv() {
    _scope="$1"
    _k="$2"
    _v="$3"
    if [ "$_scope" = "conf" ]; then
        case "$_k" in
            ENABLED) ENABLED="$_v" ;;
            PRIVILEGE_BACKEND) PRIVILEGE_BACKEND="$_v" ;;
            ACTION_MODE) ACTION_MODE="$_v" ;;
            KEEP_OFF_WHILE_LOCKED) KEEP_OFF_WHILE_LOCKED="$_v" ;;
            MAX_REBLOCKS_PER_LOCK) MAX_REBLOCKS_PER_LOCK="$_v" ;;
            LOCK_DELAY) LOCK_DELAY="$_v" ;;
            UNLOCK_DELAY) UNLOCK_DELAY="$_v" ;;
            DEBUG_LOG) DEBUG_LOG="$_v" ;;
            MAX_LOG_LINES) MAX_LOG_LINES="$_v" ;;
            RESTORE_ONLY_IF_BY_APP) RESTORE_ONLY_IF_BY_APP="$_v" ;;
            SCREEN_LOCK_IMMEDIATE_COMPAT) SCREEN_LOCK_IMMEDIATE_COMPAT="$_v" ;;
            LOCK_TRIGGER_MODE) LOCK_TRIGGER_MODE="$_v" ;;
            EXEMPT_APPS) EXEMPT_APPS="$_v" ;;
            APP_FEATURE_EXEMPTIONS) APP_FEATURE_EXEMPTIONS="$_v" ;;
            APP_FEATURE_EXEMPT_INCLUDE_FGS) APP_FEATURE_EXEMPT_INCLUDE_FGS="$_v" ;;
            WIFI_EXEMPT_SSIDS) WIFI_EXEMPT_SSIDS="$_v" ;;
            WIFI_DISABLE_ON_LOCK) WIFI_DISABLE_ON_LOCK="$_v" ;;
            WIFI_ENABLE_ON_UNLOCK) WIFI_ENABLE_ON_UNLOCK="$_v" ;;
            WIFI_ONLY_IF_UNUSED) WIFI_ONLY_IF_UNUSED="$_v" ;;
            WIFI_ONLY_IF_NOT_ENABLED) WIFI_ONLY_IF_NOT_ENABLED="$_v" ;;
            BT_DISABLE_ON_LOCK) BT_DISABLE_ON_LOCK="$_v" ;;
            BT_ENABLE_ON_UNLOCK) BT_ENABLE_ON_UNLOCK="$_v" ;;
            BT_ONLY_IF_UNUSED) BT_ONLY_IF_UNUSED="$_v" ;;
            BT_ONLY_IF_NOT_ENABLED) BT_ONLY_IF_NOT_ENABLED="$_v" ;;
            DATA_DISABLE_ON_LOCK) DATA_DISABLE_ON_LOCK="$_v" ;;
            DATA_ENABLE_ON_UNLOCK) DATA_ENABLE_ON_UNLOCK="$_v" ;;
            DATA_ONLY_IF_UNUSED) DATA_ONLY_IF_UNUSED="$_v" ;;
            DATA_ONLY_IF_NOT_ENABLED) DATA_ONLY_IF_NOT_ENABLED="$_v" ;;
            LOCATION_DISABLE_ON_LOCK) LOCATION_DISABLE_ON_LOCK="$_v" ;;
            LOCATION_ENABLE_ON_UNLOCK) LOCATION_ENABLE_ON_UNLOCK="$_v" ;;
            LOCATION_ONLY_IF_UNUSED) LOCATION_ONLY_IF_UNUSED="$_v" ;;
            LOCATION_ONLY_IF_NOT_ENABLED) LOCATION_ONLY_IF_NOT_ENABLED="$_v" ;;
            NFC_DISABLE_ON_LOCK) NFC_DISABLE_ON_LOCK="$_v" ;;
            NFC_ENABLE_ON_UNLOCK) NFC_ENABLE_ON_UNLOCK="$_v" ;;
            NFC_AUTO_RETRY) NFC_AUTO_RETRY="$_v" ;;
            NFC_ONLY_IF_NOT_ENABLED) NFC_ONLY_IF_NOT_ENABLED="$_v" ;;
            CAMERA_DISABLE_ON_LOCK) CAMERA_DISABLE_ON_LOCK="$_v" ;;
            CAMERA_ENABLE_ON_UNLOCK) CAMERA_ENABLE_ON_UNLOCK="$_v" ;;
            CAMERA_ONLY_IF_NOT_ENABLED) CAMERA_ONLY_IF_NOT_ENABLED="$_v" ;;
            MIC_DISABLE_ON_LOCK) MIC_DISABLE_ON_LOCK="$_v" ;;
            MIC_ENABLE_ON_UNLOCK) MIC_ENABLE_ON_UNLOCK="$_v" ;;
            MIC_ONLY_IF_UNUSED) MIC_ONLY_IF_UNUSED="$_v" ;;
            MIC_ONLY_IF_NOT_ENABLED) MIC_ONLY_IF_NOT_ENABLED="$_v" ;;
            AIRPLANE_ENABLE_ON_LOCK) AIRPLANE_ENABLE_ON_LOCK="$_v" ;;
            AIRPLANE_DISABLE_ON_UNLOCK) AIRPLANE_DISABLE_ON_UNLOCK="$_v" ;;
            AIRPLANE_ONLY_IF_BY_APP) AIRPLANE_ONLY_IF_BY_APP="$_v" ;;
            BATTERY_SAVER_ENABLE_ON_LOCK) BATTERY_SAVER_ENABLE_ON_LOCK="$_v" ;;
            BATTERY_SAVER_DISABLE_ON_UNLOCK) BATTERY_SAVER_DISABLE_ON_UNLOCK="$_v" ;;
            BATTERY_SAVER_ONLY_IF_BY_APP) BATTERY_SAVER_ONLY_IF_BY_APP="$_v" ;;
            BATTERY_SAVER_EXEMPT_APPS) BATTERY_SAVER_EXEMPT_APPS="$_v" ;;
            BATTERY_SAVER_ALWAYS_WHITELIST_APPS) BATTERY_SAVER_ALWAYS_WHITELIST_APPS="$_v" ;;
            BATTERY_SAVER_PAUSE_ALL_APPS) BATTERY_SAVER_PAUSE_ALL_APPS="$_v" ;;
            BATTERY_SAVER_SKIP_WHEN_CHARGING) BATTERY_SAVER_SKIP_WHEN_CHARGING="$_v" ;;
        esac
    elif [ "$_scope" = "state" ]; then
        case "$_k" in
            BY_APP_WIFI) BY_APP_WIFI="$_v" ;;
            BY_APP_BT) BY_APP_BT="$_v" ;;
            BY_APP_DATA) BY_APP_DATA="$_v" ;;
            BY_APP_LOCATION) BY_APP_LOCATION="$_v" ;;
            BY_APP_NFC) BY_APP_NFC="$_v" ;;
            BY_APP_CAMERA) BY_APP_CAMERA="$_v" ;;
            BY_APP_MIC) BY_APP_MIC="$_v" ;;
            BY_APP_AIRPLANE) BY_APP_AIRPLANE="$_v" ;;
            BY_APP_BATTERY_SAVER) BY_APP_BATTERY_SAVER="$_v" ;;
            BY_APP_BS_CONSTANTS) BY_APP_BS_CONSTANTS="$_v" ;;
            ORIG_BS_CONSTANTS) ORIG_BS_CONSTANTS="$_v" ;;
            TEMP_BS_WHITELIST_ADDED) TEMP_BS_WHITELIST_ADDED="$_v" ;;
            REBLOCK_RUNS) REBLOCK_RUNS="$_v" ;;
            STATE_BOOT_ID) STATE_BOOT_ID="$_v" ;;
            STATE_LOCK_GEN) STATE_LOCK_GEN="$_v" ;;
        esac
    elif [ "$_scope" = "pending" ]; then
        case "$_k" in
            PENDING_OP) PENDING_OP="$_v" ;;
            PENDING_GEN) PENDING_GEN="$_v" ;;
            PENDING_ID) PENDING_ID="$_v" ;;
            PENDING_ITEMS) PENDING_ITEMS="$_v" ;;
        esac
    fi
}

_PF_CR=$(printf '\r')

_load_kv_file() {
    _path="$1"
    _scope="$2"
    [ -f "$_path" ] || return 0
    while IFS= read -r _raw || [ -n "$_raw" ]; do
        _line="${_raw%$_PF_CR}"
        # Trim leading/trailing whitespace
        _line="${_line#"${_line%%[![:space:]]*}"}"
        _line="${_line%"${_line##*[![:space:]]}"}"
        case "$_line" in
            ''|\#*) continue ;;
            *=*)
                _k="${_line%%=*}"
                _v="${_line#*=}"
                _k="${_k%"${_k##*[![:space:]]}"}"
                _v="${_v#"${_v%%[![:space:]]*}"}"
                case "$_v" in
                    \"*\") _v="${_v#\"}"; _v="${_v%\"}" ;;
                    \'*\') _v="${_v#\'}"; _v="${_v%\'}" ;;
                esac
                _assign_kv "$_scope" "$_k" "$_v"
                ;;
        esac
    done < "$_path"
}

load_config() {
    _load_kv_file "$PF_CONF" "conf"
}

_validate_bool() {
    _vk="$1"
    _vv="$2"
    _vd="$3"
    if [ "$_vv" != "0" ] && [ "$_vv" != "1" ]; then
        log_msg "WARN" "Invalid bool $_vk=$_vv; defaulting to $_vd"
        _assign_kv "conf" "$_vk" "$_vd"
    fi
}

_validate_int_range() {
    _vk="$1"
    _vv="$2"
    _vmin="$3"
    _vmax="$4"
    _vd="$5"
    case "$_vv" in
        ''|*[!0-9]*)
            log_msg "WARN" "Invalid int $_vk=$_vv; defaulting to $_vd"
            _assign_kv "conf" "$_vk" "$_vd"
            return 0
            ;;
    esac
    if [ "$_vv" -lt "$_vmin" ] 2>/dev/null || [ "$_vv" -gt "$_vmax" ] 2>/dev/null; then
        log_msg "WARN" "Out-of-range $_vk=$_vv (expected $_vmin..$_vmax); defaulting to $_vd"
        _assign_kv "conf" "$_vk" "$_vd"
    fi
}

validate_config() {
    _validate_bool ENABLED "$ENABLED" 1
    _validate_bool KEEP_OFF_WHILE_LOCKED "$KEEP_OFF_WHILE_LOCKED" 0
    _validate_bool DEBUG_LOG "$DEBUG_LOG" 1
    _validate_bool RESTORE_ONLY_IF_BY_APP "$RESTORE_ONLY_IF_BY_APP" 1
    _validate_bool SCREEN_LOCK_IMMEDIATE_COMPAT "$SCREEN_LOCK_IMMEDIATE_COMPAT" 1
    _validate_bool APP_FEATURE_EXEMPT_INCLUDE_FGS "$APP_FEATURE_EXEMPT_INCLUDE_FGS" 1
    _validate_bool WIFI_DISABLE_ON_LOCK "$WIFI_DISABLE_ON_LOCK" 1
    _validate_bool WIFI_ENABLE_ON_UNLOCK "$WIFI_ENABLE_ON_UNLOCK" 1
    _validate_bool WIFI_ONLY_IF_UNUSED "$WIFI_ONLY_IF_UNUSED" 1
    _validate_bool WIFI_ONLY_IF_NOT_ENABLED "$WIFI_ONLY_IF_NOT_ENABLED" 1
    _validate_bool BT_DISABLE_ON_LOCK "$BT_DISABLE_ON_LOCK" 1
    _validate_bool BT_ENABLE_ON_UNLOCK "$BT_ENABLE_ON_UNLOCK" 1
    _validate_bool BT_ONLY_IF_UNUSED "$BT_ONLY_IF_UNUSED" 1
    _validate_bool BT_ONLY_IF_NOT_ENABLED "$BT_ONLY_IF_NOT_ENABLED" 1
    _validate_bool DATA_DISABLE_ON_LOCK "$DATA_DISABLE_ON_LOCK" 0
    _validate_bool DATA_ENABLE_ON_UNLOCK "$DATA_ENABLE_ON_UNLOCK" 0
    _validate_bool DATA_ONLY_IF_UNUSED "$DATA_ONLY_IF_UNUSED" 1
    _validate_bool DATA_ONLY_IF_NOT_ENABLED "$DATA_ONLY_IF_NOT_ENABLED" 1
    _validate_bool LOCATION_DISABLE_ON_LOCK "$LOCATION_DISABLE_ON_LOCK" 1
    _validate_bool LOCATION_ENABLE_ON_UNLOCK "$LOCATION_ENABLE_ON_UNLOCK" 1
    _validate_bool LOCATION_ONLY_IF_UNUSED "$LOCATION_ONLY_IF_UNUSED" 1
    _validate_bool LOCATION_ONLY_IF_NOT_ENABLED "$LOCATION_ONLY_IF_NOT_ENABLED" 1
    _validate_bool NFC_DISABLE_ON_LOCK "$NFC_DISABLE_ON_LOCK" 1
    _validate_bool NFC_ENABLE_ON_UNLOCK "$NFC_ENABLE_ON_UNLOCK" 1
    _validate_bool NFC_AUTO_RETRY "$NFC_AUTO_RETRY" 1
    _validate_bool NFC_ONLY_IF_NOT_ENABLED "$NFC_ONLY_IF_NOT_ENABLED" 1
    _validate_bool CAMERA_DISABLE_ON_LOCK "$CAMERA_DISABLE_ON_LOCK" 1
    _validate_bool CAMERA_ENABLE_ON_UNLOCK "$CAMERA_ENABLE_ON_UNLOCK" 1
    _validate_bool CAMERA_ONLY_IF_NOT_ENABLED "$CAMERA_ONLY_IF_NOT_ENABLED" 1
    _validate_bool MIC_DISABLE_ON_LOCK "$MIC_DISABLE_ON_LOCK" 0
    _validate_bool MIC_ENABLE_ON_UNLOCK "$MIC_ENABLE_ON_UNLOCK" 0
    _validate_bool MIC_ONLY_IF_UNUSED "$MIC_ONLY_IF_UNUSED" 1
    _validate_bool MIC_ONLY_IF_NOT_ENABLED "$MIC_ONLY_IF_NOT_ENABLED" 1
    _validate_bool AIRPLANE_ENABLE_ON_LOCK "$AIRPLANE_ENABLE_ON_LOCK" 0
    _validate_bool AIRPLANE_DISABLE_ON_UNLOCK "$AIRPLANE_DISABLE_ON_UNLOCK" 0
    _validate_bool AIRPLANE_ONLY_IF_BY_APP "$AIRPLANE_ONLY_IF_BY_APP" 1
    _validate_bool BATTERY_SAVER_ENABLE_ON_LOCK "$BATTERY_SAVER_ENABLE_ON_LOCK" 1
    _validate_bool BATTERY_SAVER_DISABLE_ON_UNLOCK "$BATTERY_SAVER_DISABLE_ON_UNLOCK" 1
    _validate_bool BATTERY_SAVER_ONLY_IF_BY_APP "$BATTERY_SAVER_ONLY_IF_BY_APP" 1
    _validate_bool BATTERY_SAVER_PAUSE_ALL_APPS "$BATTERY_SAVER_PAUSE_ALL_APPS" 1
    _validate_bool BATTERY_SAVER_SKIP_WHEN_CHARGING "$BATTERY_SAVER_SKIP_WHEN_CHARGING" 1

    _validate_int_range "LOCK_DELAY" "$LOCK_DELAY" 0 3600 10
    _validate_int_range "UNLOCK_DELAY" "$UNLOCK_DELAY" 0 3600 0
    _validate_int_range "MAX_REBLOCKS_PER_LOCK" "$MAX_REBLOCKS_PER_LOCK" 1 50 5
    _validate_int_range "MAX_LOG_LINES" "$MAX_LOG_LINES" 50 5000 300

    case "$ACTION_MODE" in
        native|shell) : ;;
        *)
            log_msg "WARN" "Invalid ACTION_MODE=$ACTION_MODE; defaulting to native"
            ACTION_MODE="native"
            ;;
    esac
    case "$PRIVILEGE_BACKEND" in
        auto|root|shizuku|direct) : ;;
        *)
            log_msg "WARN" "Invalid PRIVILEGE_BACKEND=$PRIVILEGE_BACKEND; defaulting to auto"
            PRIVILEGE_BACKEND="auto"
            ;;
    esac
    case "$LOCK_TRIGGER_MODE" in
        auto|screen_off|keyguard) : ;;
        *)
            log_msg "WARN" "Invalid LOCK_TRIGGER_MODE=$LOCK_TRIGGER_MODE; defaulting to auto"
            LOCK_TRIGGER_MODE="auto"
            ;;
    esac
}

get_boot_id() {
    if [ -r "$PF_BOOT_ID_FILE" ]; then
        tr -d '\r\n ' < "$PF_BOOT_ID_FILE" 2>/dev/null || echo ""
    else
        echo ""
    fi
}

load_state() {
    _load_kv_file "$PF_STATE" "state"
    _cur_boot=$(get_boot_id)
    if [ -n "$_cur_boot" ] && [ -n "$STATE_BOOT_ID" ] && [ "$_cur_boot" != "$STATE_BOOT_ID" ]; then
        log_msg "INFO" "boot_id changed ($STATE_BOOT_ID -> $_cur_boot); cleared stale ownership state"
        BY_APP_WIFI=0
        BY_APP_BT=0
        BY_APP_DATA=0
        BY_APP_LOCATION=0
        BY_APP_NFC=0
        BY_APP_CAMERA=0
        BY_APP_MIC=0
        BY_APP_AIRPLANE=0
        BY_APP_BATTERY_SAVER=0
        BY_APP_BS_CONSTANTS=0
        ORIG_BS_CONSTANTS=""
        TEMP_BS_WHITELIST_ADDED=""
        REBLOCK_RUNS=0
        STATE_LOCK_GEN=""
        STATE_BOOT_ID="$_cur_boot"
        clear_pending
        save_state
    fi
}

effective_action_mode() {
    case "$PF_ENV_ACTION_MODE" in
        native|shell) echo "$PF_ENV_ACTION_MODE"; return 0 ;;
    esac
    case "$ACTION_MODE" in
        shell) echo "shell" ;;
        *) echo "native" ;;
    esac
}

PENDING_OP=""
PENDING_GEN=""
PENDING_ID=""
PENDING_ITEMS=""

save_pending() {
    _op="$1"
    _gen="$2"
    _id="$3"
    _items="$4"
    ensure_parent_dir "$PF_PENDING_FILE"
    _tmp="${PF_PENDING_FILE}.tmp.$$"
    cat > "$_tmp" <<EOF
PENDING_OP=$_op
PENDING_GEN=$_gen
PENDING_ID=$_id
PENDING_ITEMS=$_items
EOF
    mv -f "$_tmp" "$PF_PENDING_FILE"
}

load_pending() {
    PENDING_OP=""
    PENDING_GEN=""
    PENDING_ID=""
    PENDING_ITEMS=""
    _load_kv_file "$PF_PENDING_FILE" "pending"
}

clear_pending() {
    rm -f "$PF_PENDING_FILE" 2>/dev/null || true
}

reconcile_interrupted_pending_on_unlock() {
    [ -f "$PF_PENDING_FILE" ] || return 0
    load_pending
    if [ "$PENDING_OP" = "lock" ] && [ -n "$PENDING_ITEMS" ]; then
        _changed=0
        for _tok in $PENDING_ITEMS; do
            case "$_tok" in
                WIFI=disable)
                    invalidate_cache wifi
                    [ "$(get_wifi_state)" = "disabled" ] && BY_APP_WIFI=1 && _changed=1
                    ;;
                BT=disable)
                    invalidate_cache bluetooth_manager
                    [ "$(get_bt_state)" = "disabled" ] && BY_APP_BT=1 && _changed=1
                    ;;
                DATA=disable)
                    invalidate_cache telephony.registry
                    [ "$(get_data_state)" = "disabled" ] && BY_APP_DATA=1 && _changed=1
                    ;;
                LOCATION=disable)
                    [ "$(get_location_state)" = "disabled" ] && BY_APP_LOCATION=1 && _changed=1
                    ;;
                NFC=disable)
                    invalidate_cache nfc
                    [ "$(get_nfc_state)" = "disabled" ] && BY_APP_NFC=1 && _changed=1
                    ;;
                AIRPLANE=enable)
                    [ "$(get_airplane_state)" = "enabled" ] && BY_APP_AIRPLANE=1 && _changed=1
                    ;;
                BATTERY_SAVER=enable)
                    invalidate_cache power
                    [ "$(get_battery_saver_state)" = "enabled" ] && BY_APP_BATTERY_SAVER=1 && _changed=1
                    ;;
            esac
        done
        if [ "$_changed" = "1" ]; then
            log_msg "INFO" "reconciled interrupted pending lock items before unlock"
            save_state
        fi
    fi
    clear_pending
}

save_state() {
    ensure_parent_dir "$PF_STATE"
    _cur_boot=$(get_boot_id)
    [ -n "$_cur_boot" ] && STATE_BOOT_ID="$_cur_boot"
    _tmp="${PF_STATE}.tmp.$$"
    cat > "$_tmp" <<EOF
BY_APP_WIFI=$BY_APP_WIFI
BY_APP_BT=$BY_APP_BT
BY_APP_DATA=$BY_APP_DATA
BY_APP_LOCATION=$BY_APP_LOCATION
BY_APP_NFC=$BY_APP_NFC
BY_APP_CAMERA=$BY_APP_CAMERA
BY_APP_MIC=$BY_APP_MIC
BY_APP_AIRPLANE=$BY_APP_AIRPLANE
BY_APP_BATTERY_SAVER=$BY_APP_BATTERY_SAVER
BY_APP_BS_CONSTANTS=$BY_APP_BS_CONSTANTS
ORIG_BS_CONSTANTS=$ORIG_BS_CONSTANTS
TEMP_BS_WHITELIST_ADDED=$TEMP_BS_WHITELIST_ADDED
REBLOCK_RUNS=$REBLOCK_RUNS
STATE_BOOT_ID=$STATE_BOOT_ID
STATE_LOCK_GEN=$STATE_LOCK_GEN
EOF
    mv -f "$_tmp" "$PF_STATE"
}

csv_contains() {
    _haystack="$1"
    _needle="$2"
    [ -z "$_haystack" ] && return 1
    [ -z "$_needle" ] && return 1
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _item in $_haystack; do
        _trimmed="${_item#"${_item%%[![:space:]]*}"}"
        _trimmed="${_trimmed%"${_trimmed##*[![:space:]]}"}"
        if [ -n "$_trimmed" ] && [ "$_trimmed" = "$_needle" ]; then
            IFS="$_old_ifs"
            set +f
            return 0
        fi
    done
    IFS="$_old_ifs"
    set +f
    return 1
}

get_sdk_int() {
    _sdk=$(getprop ro.build.version.sdk 2>/dev/null | tr -d '\r ')
    case "$_sdk" in
        ''|*[!0-9]*) echo "0" ;;
        *) echo "$_sdk" ;;
    esac
}

# ---------- Multi-backend privilege detection ----------
# Priority in auto mode: root (uid 0) > root-su (su -c) > shizuku (uid 2000) > none.
# Note: Dhizuku uses Android Device Owner Java Binder APIs and cannot be invoked from pure shell.
detect_backend() {
    if [ -n "$_RESOLVED_BACKEND" ]; then
        echo "$_RESOLVED_BACKEND"
        return 0
    fi
    _uid=$(id -u 2>/dev/null | tr -d '\r ')
    case "$PRIVILEGE_BACKEND" in
        direct)
            _RESOLVED_BACKEND="direct"
            ;;
        shizuku)
            if [ "$_uid" = "2000" ] || [ "$_uid" = "0" ]; then
                _RESOLVED_BACKEND="shizuku"
            else
                _RESOLVED_BACKEND="none"
            fi
            ;;
        root)
            if [ "$_uid" = "0" ]; then
                _RESOLVED_BACKEND="root"
            elif command -v su >/dev/null 2>&1 && [ "$(su -c 'id -u' 2>/dev/null | tr -d '\r ')" = "0" ]; then
                _RESOLVED_BACKEND="root-su"
            else
                _RESOLVED_BACKEND="none"
            fi
            ;;
        *)
            if [ "$_uid" = "0" ]; then
                _RESOLVED_BACKEND="root"
            elif command -v su >/dev/null 2>&1 && [ "$(su -c 'id -u' 2>/dev/null | tr -d '\r ')" = "0" ]; then
                _RESOLVED_BACKEND="root-su"
            elif [ "$_uid" = "2000" ]; then
                _RESOLVED_BACKEND="shizuku"
            else
                _RESOLVED_BACKEND="none"
            fi
            ;;
    esac
    echo "$_RESOLVED_BACKEND"
}

has_privilege() {
    _b=$(detect_backend)
    [ "$_b" != "none" ]
}

_sh_quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

run_priv() {
    _b=$(detect_backend)
    if [ "$_b" = "root-su" ]; then
        _qcmd=""
        for _arg in "$@"; do
            _qa=$(_sh_quote "$_arg")
            if [ -z "$_qcmd" ]; then
                _qcmd="$_qa"
            else
                _qcmd="$_qcmd $_qa"
            fi
        done
        su -c "$_qcmd"
    else
        "$@"
    fi
}

cmd_check_privilege() {
    _b=$(detect_backend)
    if [ "$_b" != "none" ]; then
        echo "BACKEND=$_b"
        echo "PRIVILEGE_OK=1"
        return 0
    fi
    echo "BACKEND=none"
    echo "PRIVILEGE_OK=0"
    return 1
}

# ---------- Generation (supersede) helpers ----------
record_unlock_gen() {
    ensure_parent_dir "$PF_GEN_FILE"
    _g="$1"
    case "$_g" in
        ''|*[!0-9]*)
            _prev=$(read_unlock_gen)
            _now=$(date +%s 2>/dev/null || echo 0)
            if [ "$_now" -gt "$_prev" ] 2>/dev/null; then
                _g="$_now"
            else
                _g=$((_prev + 1))
            fi
            ;;
    esac
    _tmp="${PF_GEN_FILE}.tmp.$$"
    echo "$_g" > "$_tmp" && mv -f "$_tmp" "$PF_GEN_FILE"
}

read_unlock_gen() {
    if [ -f "$PF_GEN_FILE" ]; then
        _ug=$(tr -d '\r ' < "$PF_GEN_FILE" 2>/dev/null || echo 0)
        case "$_ug" in
            ''|*[!0-9]*) echo 0 ;;
            *) echo "$_ug" ;;
        esac
    else
        echo 0
    fi
}

is_superseded() {
    if [ -n "$_LOCK_GEN" ]; then
        case "$_LOCK_GEN" in
            *[!0-9]*) : ;;
            *)
                _ug=$(read_unlock_gen)
                if [ "$_ug" -ge "$_LOCK_GEN" ] 2>/dev/null; then
                    log_msg "INFO" "lock aborted: superseded by unlock gen $_ug >= lock gen $_LOCK_GEN"
                    return 0
                fi
                ;;
        esac
    fi
    return 1
}

# Invalidate cached dumpsys for a service after mutating it
invalidate_cache() {
    [ -z "$_CACHE_DIR" ] && return 0
    _safe=$(echo "$1" | tr '. ' '__')
    rm -f "$_CACHE_DIR/${_safe}.txt" 2>/dev/null || true
    case "$1" in
        "activity activities"|"activity services"|"")
            _CACHED_FG_PKG=""
            _CACHED_FG_PKG_SET=0
            _EXEMPT_YES_FEATS=""
            _EXEMPT_NO_FEATS=""
            ;;
    esac
}

# verify_state <getter_cmd> <expected_state> [attempts] [delay_sec] [cache_svc]
verify_state() {
    _getter="$1"
    _expected="$2"
    _attempts="${3:-3}"
    _delay="${4:-0.3}"
    _cache_svc="${5:-}"
    _i=1
    while [ "$_i" -le "$_attempts" ]; do
        [ -n "$_cache_svc" ] && invalidate_cache "$_cache_svc"
        # shellcheck disable=SC2086
        _cur=$($_getter)
        if [ "$_cur" = "$_expected" ]; then
            return 0
        fi
        if [ "$_i" -lt "$_attempts" ]; then
            "$PF_SLEEP_CMD" "$_delay" 2>/dev/null || sleep 1
        fi
        _i=$((_i + 1))
    done
    return 1
}

# ---------- Status readers (stdout: enabled | disabled | unknown) ----------
get_wifi_state() {
    _f=$(cached_dumpsys wifi)
    _out=$(grep 'Wi-Fi is' "$_f" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]')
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
    _f=$(cached_dumpsys bluetooth_manager)
    _st=$(grep -Ei '^ *state:' "$_f" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]' | sed -nE 's/.*state:[[:space:]]*([a-z_]+).*/\1/p')
    if [ -n "$_st" ]; then
        case "$_st" in
            on) echo "enabled"; return 0 ;;
            off|ble_on) echo "disabled"; return 0 ;;
            *) echo "unknown"; return 0 ;;
        esac
    fi
    _en=$(grep -Ei '^ *enabled:' "$_f" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]' | sed -nE 's/.*enabled:[[:space:]]*(true|false).*/\1/p')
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
    _f=$(cached_dumpsys telephony.registry)
    _subid=$(grep -m1 'mActiveDataSubId=' "$_f" 2>/dev/null | sed 's/.*=//' | tr -d '\r ')
    _phoneid=""
    _line=""
    if [ -n "$_subid" ]; then
        _phoneid=$(grep "phoneId=[0-9]* subId=$_subid " "$_f" 2>/dev/null | sed -nE '$s/.*phoneId=([0-9]+).*/\1/p' | tr -d '\r ')
    fi
    if [ -n "$_phoneid" ] && [ -n "$_subid" ]; then
        _line=$(awk -v id="$_phoneid" -v s="$_subid" '
            /^ *Phone Id=/ {
                f = (id != "" && s ~ /^[0-9]+$/ && $0 ~ ("^ *Phone Id=" id "$"))
            }
            f && /mIsDataEnabled=/ { print; found=1; exit }
            END { if (found==0) exit 1 }
        ' "$_f" 2>/dev/null)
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
    _first=$(grep -m1 'mIsDataEnabled=' "$_f" 2>/dev/null | tr '[:upper:]' '[:lower:]' | sed -nE 's/.*misdataenabled=(true|false).*/\1/p')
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
    _f=$(cached_dumpsys nfc)
    _out=$(grep 'mState=' "$_f" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]')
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
    _f=$(cached_dumpsys sensor_privacy)
    _st=$(awk -v sid="$_sid" '
        /SENSOR PRIVACY MANAGER STATE/ { saw_hdr=1 }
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
        END {
            if (found==0) {
                if (saw_hdr) print "DEFAULT_ALLOWED"
                else exit 1
            }
        }
    ' "$_f" 2>/dev/null | tr -d '\r ')
    case "$_st" in
        1) echo "disabled" ;;
        2|DEFAULT_ALLOWED) echo "enabled" ;;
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
    _f=$(cached_dumpsys power)
    _val=$(grep -A3 'Battery saver state machine:' "$_f" 2>/dev/null | grep -m1 'Enabled=' | tr '[:upper:]' '[:lower:]' | sed -nE 's/.*enabled=(true|false).*/\1/p')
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
    case "$LOCK_TRIGGER_MODE" in
        screen_off)
            if [ "$PF_ENV_SCREEN" = "off" ]; then return 0; fi
            if [ "$PF_ENV_SCREEN" = "on" ]; then return 1; fi
            _pf=$(cached_dumpsys power)
            if [ ! -s "$_pf" ]; then
                log_msg "WARN" "is_screen_locked: dumpsys power empty; fail-closed (locked)"
                return 0
            fi
            _pwr=$(grep -m1 'mWakefulness=' "$_pf" 2>/dev/null)
            case "$_pwr" in
                *Asleep*|*Dozing*) return 0 ;;
                *mWakefulness=*) return 1 ;;
            esac
            return 0
            ;;
        keyguard)
            if [ "$PF_ENV_KEYG" = "on" ]; then return 0; fi
            if [ "$PF_ENV_KEYG" = "off" ]; then return 1; fi
            _wf=$(cached_dumpsys window)
            if [ ! -s "$_wf" ]; then
                log_msg "WARN" "is_screen_locked: dumpsys window empty; fail-closed (locked)"
                return 0
            fi
            if grep -Eq 'mDreamingLockscreen=true|isStatusBarKeyguard=true|mShowingLockscreen=true' "$_wf" 2>/dev/null; then
                return 0
            fi
            return 1
            ;;
        *)
            if [ "$SCREEN_LOCK_IMMEDIATE_COMPAT" = "1" ] && [ "$PF_ENV_SCREEN" = "off" ]; then
                return 0
            fi
            if [ "$PF_ENV_KEYG" = "on" ]; then
                return 0
            fi
            _pf=$(cached_dumpsys power)
            _pwr=$(grep -m1 'mWakefulness=' "$_pf" 2>/dev/null)
            case "$_pwr" in
                *Asleep*|*Dozing*) return 0 ;;
            esac
            _wf=$(cached_dumpsys window)
            if grep -Eq 'mDreamingLockscreen=true|isStatusBarKeyguard=true|mShowingLockscreen=true' "$_wf" 2>/dev/null; then
                return 0
            fi
            if [ ! -s "$_pf" ] && [ ! -s "$_wf" ]; then
                if [ "$PF_ENV_SCREEN" = "on" ] && [ "$PF_ENV_KEYG" = "off" ]; then
                    return 1
                fi
                log_msg "WARN" "is_screen_locked: power & window dumpsys empty; fail-closed (locked)"
                return 0
            fi
            return 1
            ;;
    esac
}

get_foreground_pkg() {
    if [ "$_CACHED_FG_PKG_SET" = "1" ]; then
        if [ -n "$_CACHED_FG_PKG" ]; then
            echo "$_CACHED_FG_PKG"
            return 0
        fi
        echo ""
        return 1
    fi
    _f=$(cached_dumpsys activity activities)
    _line=$(grep -E 'mResumedActivity|topResumedActivity' "$_f" 2>/dev/null | head -n 1)
    _pkg=""
    if [ -n "$_line" ]; then
        _pkg=$(echo "$_line" | sed -nE 's/.*[[:space:]]([A-Za-z0-9._-]+)\/[A-Za-z0-9._$-]+.*/\1/p' | head -n 1 | tr -d '\r ')
    fi
    if [ -z "$_pkg" ]; then
        _line=$(grep -E 'mFocusedApp=' "$_f" 2>/dev/null | grep -v 'mFocusedApp=null' | head -n 1)
        if [ -n "$_line" ]; then
            _pkg=$(echo "$_line" | sed -nE 's/.*[[:space:]]([A-Za-z0-9._-]+)\/[A-Za-z0-9._$-]+.*/\1/p' | head -n 1 | tr -d '\r ')
        fi
    fi
    if [ -z "$_pkg" ]; then
        _line=$(grep -E 'topDisplayFocusedRootTask=|mLastFocusedRootTask=' "$_f" 2>/dev/null | head -n 1)
        if [ -n "$_line" ]; then
            _pkg=$(echo "$_line" | sed -nE 's/.*A=[0-9]+:([A-Za-z0-9._-]+).*/\1/p' | head -n 1 | tr -d '\r ')
        fi
    fi
    if [ -z "$_pkg" ]; then
        _line=$(grep -E 'mLastPausedActivity:' "$_f" 2>/dev/null | grep -v 'isRemovalRequested' | head -n 1)
        if [ -n "$_line" ]; then
            _pkg=$(echo "$_line" | sed -nE 's/.*[[:space:]]([A-Za-z0-9._-]+)\/[A-Za-z0-9._$-]+.*/\1/p' | head -n 1 | tr -d '\r ')
        fi
    fi
    _CACHED_FG_PKG="$_pkg"
    _CACHED_FG_PKG_SET=1
    if [ -n "$_pkg" ]; then
        echo "$_pkg"
        return 0
    fi
    echo ""
    return 1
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
    _f=$(cached_dumpsys tethering)
    if grep -A6 'Tether state:' "$_f" 2>/dev/null | grep -Eiq '(wlan[0-9]+|softap[0-9]+|ap[0-9]+|swlan0)[[:space:]]*-[[:space:]]*TetheredState'; then
        return 0
    fi
    return 1
}

get_wifi_ssid() {
    case "$PF_ENV_WIFI_SSID" in
        ''|'%'*|'<unknown ssid>') : ;;
        *) echo "$PF_ENV_WIFI_SSID"; return 0 ;;
    esac
    _f=$(cached_dumpsys wifi)
    _line=$(grep -m1 'mWifiInfo SSID:' "$_f" 2>/dev/null | tr -d '\r')
    _ssid=$(echo "$_line" | sed -nE 's/.*SSID: "([^"]*)".*/\1/p')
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

# ---------- Tri-state usage checks (stdout: active | inactive | unknown) ----------
_should_skip_by_usage() {
    _check_fn="$1"
    _label="$2"
    _ust=$($_check_fn)
    case "$_ust" in
        active)
            log_msg "INFO" "$_label skipped (active/in use)"
            return 0
            ;;
        unknown)
            log_msg "WARN" "$_label skipped (state unknown - fail-safe)"
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

check_wifi_connected() {
    if [ "$PF_ENV_WIFI_CONN" = "1" ]; then echo "active"; return 0; fi
    if [ "$PF_ENV_WIFI_CONN" = "0" ]; then echo "inactive"; return 0; fi
    _f=$(cached_dumpsys connectivity)
    if [ ! -s "$_f" ]; then
        echo "unknown"
        return 0
    fi
    _out=$(grep -E 'WIFI.*(CONNECTED|state)' "$_f" 2>/dev/null | head -n 5 | tr '[:lower:]' '[:upper:]')
    if echo "$_out" | grep -Eq 'WIFI.*CONNECTED'; then
        echo "active"
        return 0
    fi
    if echo "$_out" | grep -q 'TRANSPORTS: WIFI' && echo "$_out" | grep -q 'VALIDATED'; then
        echo "active"
        return 0
    fi
    if grep -Eiq 'NetworkAgentInfo|Active default network|Current Networks|NetworkRequest|mNetworkInfo|Transports:' "$_f" 2>/dev/null; then
        echo "inactive"
    else
        echo "unknown"
    fi
}

is_wifi_connected() {
    [ "$(check_wifi_connected)" = "active" ]
}

check_bt_connected() {
    # Prefer Tasker native Bluetooth Connected state when passed
    if [ "$PF_ENV_BT_CONN" = "1" ]; then echo "active"; return 0; fi
    if [ "$PF_ENV_BT_CONN" = "0" ]; then echo "inactive"; return 0; fi
    _f=$(cached_dumpsys bluetooth_manager)
    if [ -s "$_f" ] && grep -Eiq '^ *ConnectionState:[[:space:]]*STATE_CONNECTED|^ *mConnectionState=2' "$_f" 2>/dev/null; then
        echo "active"
        return 0
    fi
    _af=$(cached_dumpsys audio)
    if [ -s "$_af" ] && grep -Eiq 'Devices:.*(bt_a2dp|bt_sco|ble_headset|ble_speaker|ble_broadcast)' "$_af" 2>/dev/null; then
        echo "active"
        return 0
    fi
    if [ -s "$_f" ] && grep -Eiq '^ *state:|^ *enabled:|^ *ConnectionState:|^ *mConnectionState=' "$_f" 2>/dev/null; then
        echo "inactive"
    else
        echo "unknown"
    fi
}

is_bt_connected() {
    [ "$(check_bt_connected)" = "active" ]
}

check_location_in_use() {
    _f=$(cached_dumpsys appops)
    if [ ! -s "$_f" ]; then
        echo "unknown"
        return 0
    fi
    _out=$(awk '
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
    ' "$_f" 2>/dev/null)
    if [ -z "$_out" ]; then
        echo "unknown"
        return 0
    fi
    case "$_out" in
        *NOBLOCKS*) echo "unknown" ;;
        *NONE*) echo "inactive" ;;
        *) echo "active" ;;
    esac
}

is_location_in_use() {
    [ "$(check_location_in_use)" = "active" ]
}

# Parse ONLY active players under PlaybackActivityMonitor (ignore historical events: log).
check_media_playing() {
    _f=$(cached_dumpsys audio)
    if [ ! -s "$_f" ]; then
        echo "unknown"
        return 0
    fi
    _hit=$(awk '
        /PlaybackActivityMonitor/ { inpb = 1; inplayers = 0; next }
        inpb && /^[[:space:]]*players:/ { inplayers = 1; next }
        inpb && inplayers && /^[[:space:]]*(events:|ducked players|faded out players|muted player|banned uids:|playback listeners:)/ { inplayers = 0; inpb = 0; next }
        inpb && inplayers && /state:started/ { found = 1; print; exit }
        /isMusicActive=true/ { found = 1; print; exit }
        END { if (found==0) exit 1 }
    ' "$_f" 2>/dev/null)
    if [ -n "$_hit" ]; then
        echo "active"
    elif grep -Eiq 'PlaybackActivityMonitor|isMusicActive=' "$_f" 2>/dev/null; then
        echo "inactive"
    else
        echo "unknown"
    fi
}

is_media_playing() {
    [ "$(check_media_playing)" = "active" ]
}

# Parse ONLY current audio mode owner and active RecordingActivityMonitor section (ignore historical events: log).
check_mic_in_use() {
    _f=$(cached_dumpsys audio)
    if [ ! -s "$_f" ]; then
        echo "unknown"
        return 0
    fi
    if grep -Eiq 'mAudioModeOwner:.*mMode=(2|3|MODE_IN_CALL|MODE_IN_COMMUNICATION)|^mode=MODE_IN_CALL|^mode=MODE_IN_COMMUNICATION|^mode:MODE_IN_CALL|^mode:MODE_IN_COMMUNICATION' "$_f" 2>/dev/null; then
        echo "active"
        return 0
    fi
    _rec=$(awk '
        /RecordingActivityMonitor/ { inrec = 1; inevents = 0; next }
        inrec && /^[[:space:]]*(events:|rec update|Log:)/ { inevents = 1; next }
        inrec && /^[A-Z][a-zA-Z]+ActivityMonitor|^[A-Za-z ]+dump:/ { inrec = 0; inevents = 0; next }
        inrec && inevents == 0 && /AudioRecordingConfiguration/ {
            if ($0 !~ /silenced:true|release|stop/) {
                found = 1
                print
                exit
            }
        }
        END { if (found==0) exit 1 }
    ' "$_f" 2>/dev/null)
    if [ -n "$_rec" ]; then
        echo "active"
    elif grep -Eiq 'mAudioModeOwner|RecordingActivityMonitor|Audio mode:' "$_f" 2>/dev/null; then
        echo "inactive"
    else
        echo "unknown"
    fi
}

is_mic_in_use() {
    [ "$(check_mic_in_use)" = "active" ]
}

check_charging() {
    # Prefer Tasker native Power state when passed
    if [ "$PF_ENV_CHARGING" = "1" ]; then echo "active"; return 0; fi
    if [ "$PF_ENV_CHARGING" = "0" ]; then echo "inactive"; return 0; fi
    _f=$(cached_dumpsys power)
    if [ ! -s "$_f" ]; then
        echo "unknown"
        return 0
    fi
    _mp=$(grep -m1 'mIsPowered=' "$_f" 2>/dev/null | tr '[:upper:]' '[:lower:]')
    case "$_mp" in
        *mIsPowered=true*|*mispowered=true*) echo "active" ;;
        *mIsPowered=false*|*mispowered=false*) echo "inactive" ;;
        *) echo "unknown" ;;
    esac
}

is_charging() {
    [ "$(check_charging)" = "active" ]
}

# Returns 0 if given package has an active foreground service (isForeground=true).
is_pkg_running_fgs() {
    _fgs_pkg="$1"
    [ -z "$_fgs_pkg" ] && return 1
    _sf=$(cached_dumpsys activity services)
    [ -s "$_sf" ] || return 1
    awk -v target="$_fgs_pkg" '
        /ServiceRecord\{/ {
            in_target = (index($0, " " target "/") > 0)
            next
        }
        /^  \* / {
            in_target = 0
            next
        }
        in_target && /isForeground=true/ {
            found = 1
            exit
        }
        END { if (found == 0) exit 1 }
    ' "$_sf" 2>/dev/null
}

_normalize_feature_name() {
    _raw_f=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$_raw_f" in
        wifi) echo "wifi" ;;
        bt|bluetooth) echo "bt" ;;
        data|mobile_data) echo "data" ;;
        location|loc) echo "location" ;;
        nfc) echo "nfc" ;;
        camera|cam) echo "camera" ;;
        mic|microphone) echo "mic" ;;
        airplane|airplane_mode) echo "airplane" ;;
        battery_saver|bs) echo "battery_saver" ;;
        bs_wl|bs_whitelist|battery_saver_whitelist) echo "bs_wl" ;;
        all) echo "all" ;;
        *) echo "" ;;
    esac
}

# Returns 0 if <feature_key> is exempted by APP_FEATURE_EXEMPTIONS rules (pkg:feat1+feat2,...).
is_feature_exempt_by_app() {
    _target_feat=$(_normalize_feature_name "$1")
    [ -z "$_target_feat" ] && return 1
    [ -z "$APP_FEATURE_EXEMPTIONS" ] && return 1
    case " $_EXEMPT_YES_FEATS " in
        *" $_target_feat "*) return 0 ;;
    esac
    case " $_EXEMPT_NO_FEATS " in
        *" $_target_feat "*) return 1 ;;
    esac
    _fg_pkg=$(get_foreground_pkg || true)
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _rule in $APP_FEATURE_EXEMPTIONS; do
        _rule="${_rule#"${_rule%%[![:space:]]*}"}"
        _rule="${_rule%"${_rule##*[![:space:]]}"}"
        case "$_rule" in
            *:*)
                _rpkg="${_rule%%:*}"
                _rfeats="${_rule#*:}"
                _rpkg="${_rpkg#"${_rpkg%%[![:space:]]*}"}"
                _rpkg="${_rpkg%"${_rpkg##*[![:space:]]}"}"
                ;;
            *)
                continue
                ;;
        esac
        _rscope="default"
        case "$_rpkg" in
            *@fg)
                _rscope="fg"
                _rpkg="${_rpkg%@fg}"
                ;;
            *@run)
                _rscope="run"
                _rpkg="${_rpkg%@run}"
                ;;
        esac
        [ -z "$_rpkg" ] && continue
        [ -z "$_rfeats" ] && continue
        _feat_matched=0
        _old_ifs2="$IFS"
        IFS='+'
        for _rf in $_rfeats; do
            _rf="${_rf#"${_rf%%[![:space:]]*}"}"
            _rf="${_rf%"${_rf##*[![:space:]]}"}"
            _nfeat=$(_normalize_feature_name "$_rf")
            if [ "$_nfeat" = "all" ] || [ "$_nfeat" = "$_target_feat" ]; then
                _feat_matched=1
                break
            fi
        done
        IFS="$_old_ifs2"
        if [ "$_feat_matched" = "1" ]; then
            if [ -n "$_fg_pkg" ] && [ "$_fg_pkg" = "$_rpkg" ]; then
                IFS="$_old_ifs"
                set +f
                _EXEMPT_YES_FEATS="$_EXEMPT_YES_FEATS $_target_feat"
                log_msg "INFO" "$_target_feat skipped (app feature exemption foreground: $_rpkg)"
                return 0
            fi
            _check_fgs=0
            if [ "$_rscope" = "run" ]; then
                _check_fgs=1
            elif [ "$_rscope" = "default" ] && [ "$APP_FEATURE_EXEMPT_INCLUDE_FGS" = "1" ]; then
                _check_fgs=1
            fi
            if [ "$_check_fgs" = "1" ] && is_pkg_running_fgs "$_rpkg"; then
                IFS="$_old_ifs"
                set +f
                _EXEMPT_YES_FEATS="$_EXEMPT_YES_FEATS $_target_feat"
                log_msg "INFO" "$_target_feat skipped (app feature exemption foreground service: $_rpkg)"
                return 0
            fi
        fi
    done
    IFS="$_old_ifs"
    set +f
    _EXEMPT_NO_FEATS="$_EXEMPT_NO_FEATS $_target_feat"
    return 1
}

# Returns 0 if any package in BATTERY_SAVER_EXEMPT_APPS is in foreground OR running an active foreground service.
is_bs_exempt_app_running() {
    [ -z "$BATTERY_SAVER_EXEMPT_APPS" ] && return 1
    _fg=$(get_foreground_pkg || true)
    if [ -n "$_fg" ] && csv_contains "$BATTERY_SAVER_EXEMPT_APPS" "$_fg"; then
        log_msg "INFO" "Battery Saver exempt foreground app active: $_fg"
        return 0
    fi
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _pkg in $BATTERY_SAVER_EXEMPT_APPS; do
        _pkg="${_pkg#"${_pkg%%[![:space:]]*}"}"
        _pkg="${_pkg%"${_pkg##*[![:space:]]}"}"
        [ -z "$_pkg" ] && continue
        if is_pkg_running_fgs "$_pkg"; then
            IFS="$_old_ifs"
            set +f
            log_msg "INFO" "Battery Saver exempt foreground service active: $_pkg"
            return 0
        fi
    done
    IFS="$_old_ifs"
    set +f
    return 1
}

# Merge key=val pairs into existing battery_saver_constants without dropping OEM keys.
merge_bs_constants() {
    _existing="$1"
    _overrides="$2"
    [ "$_existing" = "null" ] && _existing=""
    awk -v ex="$_existing" -v ov="$_overrides" '
        BEGIN {
            no = split(ov, ova, ",")
            for (i = 1; i <= no; i++) {
                if (ova[i] == "") continue
                p = index(ova[i], "=")
                if (p > 0) {
                    k = substr(ova[i], 1, p - 1)
                    ovk[k] = 1
                }
            }
            out = ""
            if (ex != "") {
                ne = split(ex, exa, ",")
                for (i = 1; i <= ne; i++) {
                    item = exa[i]
                    gsub(/^[ \t\r]+|[ \t\r]+$/, "", item)
                    if (item == "") continue
                    p = index(item, "=")
                    k = (p > 0) ? substr(item, 1, p - 1) : item
                    if (!(k in ovk)) {
                        out = (out == "") ? item : (out "," item)
                    }
                }
            }
            for (i = 1; i <= no; i++) {
                item = ova[i]
                gsub(/^[ \t\r]+|[ \t\r]+$/, "", item)
                if (item == "") continue
                out = (out == "") ? item : (out "," item)
            }
            print out
        }
    '
}

ensure_bs_always_whitelist() {
    [ -z "$BATTERY_SAVER_ALWAYS_WHITELIST_APPS" ] && return 0
    _wl_file=$(cached_dumpsys deviceidle whitelist)
    _wl_added=""
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _wpkg in $BATTERY_SAVER_ALWAYS_WHITELIST_APPS; do
        _wpkg="${_wpkg#"${_wpkg%%[![:space:]]*}"}"
        _wpkg="${_wpkg%"${_wpkg##*[![:space:]]}"}"
        [ -z "$_wpkg" ] && continue
        if [ -s "$_wl_file" ] && grep -q ",${_wpkg}," "$_wl_file" 2>/dev/null; then
            continue
        fi
        run_priv cmd deviceidle whitelist "+$_wpkg" >/dev/null 2>&1 || true
        if [ -z "$_wl_added" ]; then
            _wl_added="$_wpkg"
        else
            _wl_added="$_wl_added,$_wpkg"
        fi
    done
    IFS="$_old_ifs"
    set +f
    if [ -n "$_wl_added" ]; then
        invalidate_cache "deviceidle whitelist"
        log_msg "INFO" "Ensured Battery Saver always-whitelist: $_wl_added"
    fi
    return 0
}

apply_temp_bs_whitelist() {
    [ -z "$APP_FEATURE_EXEMPTIONS" ] && return 0
    _wl_file=$(cached_dumpsys deviceidle whitelist)
    _fg_pkg=$(get_foreground_pkg || true)
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _rule in $APP_FEATURE_EXEMPTIONS; do
        _rule="${_rule#"${_rule%%[![:space:]]*}"}"
        _rule="${_rule%"${_rule##*[![:space:]]}"}"
        case "$_rule" in
            *:*)
                _rpkg="${_rule%%:*}"
                _rfeats="${_rule#*:}"
                _rpkg="${_rpkg#"${_rpkg%%[![:space:]]*}"}"
                _rpkg="${_rpkg%"${_rpkg##*[![:space:]]}"}"
                ;;
            *) continue ;;
        esac
        _rscope="default"
        case "$_rpkg" in
            *@fg) _rscope="fg"; _rpkg="${_rpkg%@fg}" ;;
            *@run) _rscope="run"; _rpkg="${_rpkg%@run}" ;;
        esac
        [ -z "$_rpkg" ] && continue
        [ -z "$_rfeats" ] && continue
        _has_bswl=0
        _old_ifs2="$IFS"
        IFS='+'
        for _rf in $_rfeats; do
            _rf="${_rf#"${_rf%%[![:space:]]*}"}"
            _rf="${_rf%"${_rf##*[![:space:]]}"}"
            _nfeat=$(_normalize_feature_name "$_rf")
            if [ "$_nfeat" = "bs_wl" ]; then
                _has_bswl=1
                break
            fi
        done
        IFS="$_old_ifs2"
        [ "$_has_bswl" = "1" ] || continue
        _matched=0
        if [ -n "$_fg_pkg" ] && [ "$_fg_pkg" = "$_rpkg" ]; then
            _matched=1
        else
            _check_fgs=0
            if [ "$_rscope" = "run" ]; then
                _check_fgs=1
            elif [ "$_rscope" = "default" ] && [ "$APP_FEATURE_EXEMPT_INCLUDE_FGS" = "1" ]; then
                _check_fgs=1
            fi
            if [ "$_check_fgs" = "1" ] && is_pkg_running_fgs "$_rpkg"; then
                _matched=1
            fi
        fi
        [ "$_matched" = "1" ] || continue
        if [ -s "$_wl_file" ] && grep -q ",${_rpkg}," "$_wl_file" 2>/dev/null; then
            continue
        fi
        if csv_contains "$BATTERY_SAVER_ALWAYS_WHITELIST_APPS" "$_rpkg"; then
            continue
        fi
        if csv_contains "$TEMP_BS_WHITELIST_ADDED" "$_rpkg"; then
            continue
        fi
        run_priv cmd deviceidle whitelist "+$_rpkg" >/dev/null 2>&1 || true
        if [ -z "$TEMP_BS_WHITELIST_ADDED" ]; then
            TEMP_BS_WHITELIST_ADDED="$_rpkg"
        else
            TEMP_BS_WHITELIST_ADDED="${TEMP_BS_WHITELIST_ADDED},${_rpkg}"
        fi
        log_msg "INFO" "Temporarily whitelisted $_rpkg from Battery Saver"
    done
    IFS="$_old_ifs"
    set +f
    return 0
}

restore_temp_bs_whitelist() {
    [ -z "$TEMP_BS_WHITELIST_ADDED" ] && return 0
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _wpkg in $TEMP_BS_WHITELIST_ADDED; do
        _wpkg="${_wpkg#"${_wpkg%%[![:space:]]*}"}"
        _wpkg="${_wpkg%"${_wpkg##*[![:space:]]}"}"
        [ -z "$_wpkg" ] && continue
        run_priv cmd deviceidle whitelist "-$_wpkg" >/dev/null 2>&1 || true
        log_msg "INFO" "Removed temporary Battery Saver whitelist: $_wpkg"
    done
    IFS="$_old_ifs"
    set +f
    TEMP_BS_WHITELIST_ADDED=""
    return 0
}

is_flipendo_aggressive() {
    command -v content >/dev/null 2>&1 || return 1
    _fres=$(content call --uri content://com.google.android.flipendo.api --method get_flipendo_state 2>/dev/null || true)
    case "$_fres" in
        *is_flipendo_aggressive=true*) return 0 ;;
        *) return 1 ;;
    esac
}

apply_bs_pause_policy() {
    ensure_bs_always_whitelist || true
    apply_temp_bs_whitelist || true
    _cur_boot=$(get_boot_id || true)
    _flip_checked=""
    [ -f "$PF_FLIPENDO_FILE" ] && _flip_checked=$(cat "$PF_FLIPENDO_FILE" 2>/dev/null | tr -d '\r\n ')
    if [ "${PF_CHECK_FLIPENDO:-0}" = "1" ] || [ -z "$_cur_boot" ] || [ "$_flip_checked" != "$_cur_boot" ]; then
        if is_flipendo_aggressive; then
            if [ -n "$BATTERY_SAVER_ALWAYS_WHITELIST_APPS" ] || [ -n "$TEMP_BS_WHITELIST_ADDED" ]; then
                log_msg "WARN" "Pixel Extreme Battery Saver (Flipendo) is active: it suspends apps independently of deviceidle whitelist and cannot be overridden by shell/Shizuku. Add exempt apps to Extreme Battery Saver Essential apps or switch to Standard Battery Saver."
            fi
        fi
        if [ -n "$_cur_boot" ]; then
            ensure_parent_dir "$PF_FLIPENDO_FILE"
            printf '%s\n' "$_cur_boot" > "$PF_FLIPENDO_FILE" 2>/dev/null || true
        fi
    fi
    _cur=$(settings get global battery_saver_constants 2>/dev/null | tr -d '\r')
    if [ "$BY_APP_BS_CONSTANTS" != "1" ]; then
        if [ -z "$_cur" ] || [ "$_cur" = "null" ]; then
            ORIG_BS_CONSTANTS="__NULL__"
        else
            ORIG_BS_CONSTANTS="$_cur"
        fi
    fi
    if [ "$BATTERY_SAVER_PAUSE_ALL_APPS" = "0" ]; then
        _ovr="force_all_apps_standby=false,force_background_check=false,enable_firewall=false"
    else
        _ovr="force_all_apps_standby=true,force_background_check=true"
    fi
    if is_feature_exempt_by_app "location"; then
        _ovr="${_ovr},location_mode=0"
        log_msg "INFO" "Setting battery_saver_constants location_mode=0 to preserve GPS for exempt app"
    fi
    _merged=$(merge_bs_constants "$_cur" "$_ovr")
    if run_priv settings put global battery_saver_constants "$_merged" >/dev/null 2>&1; then
        BY_APP_BS_CONSTANTS=1
        log_msg "INFO" "Applied battery_saver_constants (pause_all=$BATTERY_SAVER_PAUSE_ALL_APPS): $_merged"
        return 0
    fi
    log_msg "WARN" "Failed to apply battery_saver_constants"
    return 1
}

restore_bs_pause_policy() {
    restore_temp_bs_whitelist || true
    [ "$BY_APP_BS_CONSTANTS" = "1" ] || return 0
    if [ -z "$ORIG_BS_CONSTANTS" ] || [ "$ORIG_BS_CONSTANTS" = "__NULL__" ]; then
        run_priv settings delete global battery_saver_constants >/dev/null 2>&1 || true
        log_msg "INFO" "Restored battery_saver_constants (deleted)"
    else
        run_priv settings put global battery_saver_constants "$ORIG_BS_CONSTANTS" >/dev/null 2>&1 || true
        log_msg "INFO" "Restored battery_saver_constants to original value"
    fi
    BY_APP_BS_CONSTANTS=0
    ORIG_BS_CONSTANTS=""
}

# ---------- Toggle executors ----------
set_wifi() {
    # Wait briefly if Wi-Fi is mid-transition to avoid stressing OEM drivers (e.g. ColorOS 13).
    _wtry=0
    while [ "$_wtry" -lt 3 ]; do
        invalidate_cache wifi
        _wcur=$(get_wifi_state)
        [ "$_wcur" = "enabled" ] || [ "$_wcur" = "disabled" ] && break
        "$PF_SLEEP_CMD" 1 2>/dev/null || sleep 1
        _wtry=$((_wtry + 1))
    done

    _sdk=$(get_sdk_int)
    if [ "$_sdk" -ge 30 ] 2>/dev/null; then
        if [ "$1" = "enable" ]; then
            run_priv cmd wifi set-wifi-enabled enabled >/dev/null 2>&1 || run_priv svc wifi enable >/dev/null 2>&1
        else
            run_priv cmd wifi set-wifi-enabled disabled >/dev/null 2>&1 || run_priv svc wifi disable >/dev/null 2>&1
        fi
    else
        if [ "$1" = "enable" ]; then
            run_priv svc wifi enable >/dev/null 2>&1
        else
            run_priv svc wifi disable >/dev/null 2>&1
        fi
    fi
    _rc=$?
    invalidate_cache wifi
    return $_rc
}

set_bt() {
    if [ "$1" = "enable" ]; then
        run_priv svc bluetooth enable >/dev/null 2>&1
    else
        run_priv svc bluetooth disable >/dev/null 2>&1
    fi
    _rc=$?
    invalidate_cache bluetooth_manager
    return $_rc
}

set_data() {
    if [ "$1" = "enable" ]; then
        run_priv svc data enable >/dev/null 2>&1
    else
        run_priv svc data disable >/dev/null 2>&1
    fi
    _rc=$?
    invalidate_cache telephony.registry
    return $_rc
}

set_location() {
    if [ "$1" = "enable" ]; then
        run_priv settings put secure location_mode 3 >/dev/null 2>&1
    else
        run_priv settings put secure location_mode 0 >/dev/null 2>&1
    fi
}

nfc_cmd_once() {
    _dir="$1"
    _sdk=$(get_sdk_int)
    if [ "$_sdk" -ge 35 ] 2>/dev/null; then
        if [ "$_dir" = "enable" ]; then
            run_priv cmd nfc enable-nfc >/dev/null 2>&1 || run_priv svc nfc enable >/dev/null 2>&1
        else
            run_priv cmd nfc disable-nfc '[persist]' >/dev/null 2>&1 || run_priv svc nfc disable >/dev/null 2>&1
        fi
    else
        if [ "$_dir" = "enable" ]; then
            run_priv svc nfc enable >/dev/null 2>&1 || run_priv cmd nfc enable >/dev/null 2>&1
        else
            run_priv svc nfc disable >/dev/null 2>&1 || run_priv cmd nfc disable >/dev/null 2>&1
        fi
    fi
    _rc=$?
    invalidate_cache nfc
    return $_rc
}

set_nfc() {
    _dir="$1"
    nfc_cmd_once "$_dir" || return 1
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
        run_priv cmd sensor_privacy disable 0 "$_name" >/dev/null 2>&1
    else
        run_priv cmd sensor_privacy enable 0 "$_name" >/dev/null 2>&1
    fi
    _rc=$?
    invalidate_cache sensor_privacy
    return $_rc
}

set_airplane() {
    if [ "$1" = "enable" ]; then
        run_priv cmd connectivity airplane-mode enable >/dev/null 2>&1
    else
        run_priv cmd connectivity airplane-mode disable >/dev/null 2>&1
    fi
}

set_battery_saver() {
    if [ "$1" = "enable" ]; then
        run_priv cmd power set-mode 1 >/dev/null 2>&1
    else
        run_priv cmd power set-mode 0 >/dev/null 2>&1
    fi
    _rc=$?
    invalidate_cache power
    return $_rc
}

# ---------- Subcommands ----------
cmd_lock_sensors() {
    if [ "$ENABLED" != "1" ]; then
        log_msg "INFO" "lock-sensors skipped: global ENABLED=0"
        return 0
    fi
    acquire_lock || return 1
    load_state
    _fg_dbg=$(get_foreground_pkg || true)
    [ -z "$_fg_dbg" ] && _fg_dbg="none"
    log_msg "INFO" "lock-sensors start (gen=$_LOCK_GEN screen=$PF_ENV_SCREEN keyg=$PF_ENV_KEYG fg=$_fg_dbg)"
    if is_superseded; then
        return 0
    fi
    if is_exempt_app_foreground; then
        log_msg "INFO" "lock-sensors skipped: exempt app in foreground"
        return 0
    fi

    if [ "$CAMERA_DISABLE_ON_LOCK" = "1" ]; then
        if is_feature_exempt_by_app "camera"; then
            :
        else
            _cam=$(get_sensor_state 2)
            if [ "$_cam" = "enabled" ]; then
                set_sensor camera disable
                if verify_state "get_sensor_state 2" "disabled" 2 0.2 "sensor_privacy"; then
                    BY_APP_CAMERA=1
                    log_msg "INFO" "Camera disabled on lock"
                else
                    if [ "$SCREEN_LOCK_IMMEDIATE_COMPAT" = "1" ]; then
                        log_msg "WARN" "Camera did not read back as disabled (Android may block sensor_privacy under immediate keyguard lock; radios/services will continue); ownership not claimed"
                    else
                        log_msg "WARN" "Camera did not read back as disabled; ownership not claimed"
                    fi
                fi
            else
                log_msg "INFO" "Camera skipped (state=$_cam)"
            fi
        fi
    fi

    if is_superseded; then
        save_state
        return 0
    fi

    if [ "$MIC_DISABLE_ON_LOCK" = "1" ]; then
        if is_feature_exempt_by_app "mic"; then
            :
        elif [ "$MIC_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_mic_in_use "Microphone"; then
            :
        else
            _mic=$(get_sensor_state 1)
            if [ "$_mic" = "enabled" ]; then
                set_sensor microphone disable
                if verify_state "get_sensor_state 1" "disabled" 2 0.2 "sensor_privacy"; then
                    BY_APP_MIC=1
                    log_msg "INFO" "Microphone disabled on lock"
                else
                    if [ "$SCREEN_LOCK_IMMEDIATE_COMPAT" = "1" ]; then
                        log_msg "WARN" "Microphone did not read back as disabled (Android may block sensor_privacy under immediate keyguard lock; radios/services will continue); ownership not claimed"
                    else
                        log_msg "WARN" "Microphone did not read back as disabled; ownership not claimed"
                    fi
                fi
            else
                log_msg "INFO" "Microphone skipped (state=$_mic)"
            fi
        fi
    fi

    save_state
    return 0
}

_lock_abort_if_stale() {
    if is_superseded; then
        save_state
        return 0
    fi
    if ! is_screen_locked; then
        log_msg "INFO" "lock aborted mid-flight: screen is no longer locked"
        save_state
        return 0
    fi
    return 1
}

cmd_lock() {
    if [ "$ENABLED" != "1" ]; then
        log_msg "INFO" "lock skipped: global ENABLED=0"
        return 0
    fi
    acquire_lock || return 1
    load_state
    if is_superseded; then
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

    # Fresh lock cycle resets the reblock counter and records generation
    REBLOCK_RUNS=0
    [ -n "$_LOCK_GEN" ] && STATE_LOCK_GEN="$_LOCK_GEN"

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
        elif is_feature_exempt_by_app "wifi"; then
            :
        elif [ "$WIFI_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_wifi_connected "Wi-Fi"; then
            :
        else
            _ws=$(get_wifi_state)
            if [ "$_ws" = "enabled" ]; then
                set_wifi disable
                if verify_state "get_wifi_state" "disabled" 3 0.3 "wifi"; then
                    BY_APP_WIFI=1
                    log_msg "INFO" "Wi-Fi disabled on lock"
                else
                    log_msg "WARN" "Wi-Fi did not read back as disabled; ownership not claimed"
                fi
            else
                log_msg "INFO" "Wi-Fi skipped (state=$_ws)"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    # Bluetooth
    if [ "$BT_DISABLE_ON_LOCK" = "1" ]; then
        if is_feature_exempt_by_app "bt"; then
            :
        elif [ "$BT_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_bt_connected "Bluetooth"; then
            :
        else
            _bs=$(get_bt_state)
            if [ "$_bs" = "enabled" ]; then
                set_bt disable
                if verify_state "get_bt_state" "disabled" 3 0.3 "bluetooth_manager"; then
                    BY_APP_BT=1
                    log_msg "INFO" "Bluetooth disabled on lock"
                else
                    log_msg "WARN" "Bluetooth did not read back as disabled; ownership not claimed"
                fi
            else
                log_msg "INFO" "Bluetooth skipped (state=$_bs)"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    # Mobile Data
    if [ "$DATA_DISABLE_ON_LOCK" = "1" ]; then
        if [ "$_hotspot" = "1" ]; then
            log_msg "INFO" "Mobile Data skipped (hotspot active)"
        elif is_feature_exempt_by_app "data"; then
            :
        elif [ "$DATA_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_media_playing "Mobile Data (media)"; then
            :
        else
            _ds=$(get_data_state)
            if [ "$_ds" = "enabled" ]; then
                set_data disable
                if verify_state "get_data_state" "disabled" 3 0.3 "telephony.registry"; then
                    BY_APP_DATA=1
                    log_msg "INFO" "Mobile Data disabled on lock"
                else
                    log_msg "WARN" "Mobile Data did not read back as disabled; ownership not claimed"
                fi
            else
                log_msg "INFO" "Mobile Data skipped (state=$_ds)"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    # Location
    if [ "$LOCATION_DISABLE_ON_LOCK" = "1" ]; then
        if is_feature_exempt_by_app "location"; then
            :
        elif [ "$LOCATION_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_location_in_use "Location"; then
            :
        else
            _ls=$(get_location_state)
            if [ "$_ls" = "enabled" ]; then
                set_location disable
                if verify_state "get_location_state" "disabled" 2 0.2 ""; then
                    BY_APP_LOCATION=1
                    log_msg "INFO" "Location disabled on lock"
                else
                    log_msg "WARN" "Location did not read back as disabled; ownership not claimed"
                fi
            else
                log_msg "INFO" "Location skipped (state=$_ls)"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    # NFC
    if [ "$NFC_DISABLE_ON_LOCK" = "1" ]; then
        if is_feature_exempt_by_app "nfc"; then
            :
        else
            _ns=$(get_nfc_state)
            if [ "$_ns" = "enabled" ]; then
                set_nfc disable
                if verify_state "get_nfc_state" "disabled" 4 0.4 "nfc"; then
                    BY_APP_NFC=1
                    log_msg "INFO" "NFC disabled on lock"
                else
                    log_msg "WARN" "NFC did not read back as disabled; ownership not claimed"
                fi
            else
                log_msg "INFO" "NFC skipped (state=$_ns)"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    # Airplane Mode
    if [ "$AIRPLANE_ENABLE_ON_LOCK" = "1" ]; then
        if [ "$_hotspot" = "1" ]; then
            log_msg "INFO" "Airplane Mode skipped (hotspot active)"
        elif is_feature_exempt_by_app "airplane"; then
            :
        else
            _as=$(get_airplane_state)
            if [ "$_as" = "disabled" ]; then
                set_airplane enable
                if verify_state "get_airplane_state" "enabled" 3 0.3 ""; then
                    BY_APP_AIRPLANE=1
                    log_msg "INFO" "Airplane Mode enabled on lock"
                else
                    log_msg "WARN" "Airplane Mode did not read back as enabled; ownership not claimed"
                fi
            else
                log_msg "INFO" "Airplane Mode skipped (state=$_as)"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    # Battery Saver
    if [ "$BATTERY_SAVER_ENABLE_ON_LOCK" = "1" ]; then
        if is_feature_exempt_by_app "battery_saver"; then
            :
        elif [ "$BATTERY_SAVER_SKIP_WHEN_CHARGING" = "1" ] && _should_skip_by_usage check_charging "Battery Saver (charging)"; then
            :
        elif is_bs_exempt_app_running; then
            log_msg "INFO" "Battery Saver skipped (exempt app running)"
        else
            _bvs=$(get_battery_saver_state)
            if [ "$_bvs" = "disabled" ]; then
                apply_bs_pause_policy || true
                set_battery_saver enable
                if verify_state "get_battery_saver_state" "enabled" 3 0.3 "power"; then
                    BY_APP_BATTERY_SAVER=1
                    log_msg "INFO" "Battery Saver enabled on lock"
                else
                    restore_bs_pause_policy
                    log_msg "WARN" "Battery Saver did not read back as enabled; ownership not claimed"
                fi
            else
                log_msg "INFO" "Battery Saver skipped (state=$_bvs)"
            fi
        fi
    fi

    save_state
}

_should_restore() {
    _by_app="$1"
    _only_flag="$2"
    if [ "$_only_flag" = "1" ] && [ "$_by_app" != "1" ]; then
        return 1
    fi
    return 0
}

has_any_owned_feature() {
    [ "$BY_APP_WIFI" = "1" ] && return 0
    [ "$BY_APP_BT" = "1" ] && return 0
    [ "$BY_APP_DATA" = "1" ] && return 0
    [ "$BY_APP_LOCATION" = "1" ] && return 0
    [ "$BY_APP_NFC" = "1" ] && return 0
    [ "$BY_APP_CAMERA" = "1" ] && return 0
    [ "$BY_APP_MIC" = "1" ] && return 0
    [ "$BY_APP_AIRPLANE" = "1" ] && return 0
    [ "$BY_APP_BATTERY_SAVER" = "1" ] && return 0
    [ "${BY_APP_BS_CONSTANTS:-0}" = "1" ] && return 0
    [ -n "${TEMP_BS_WHITELIST_ADDED:-}" ] && return 0
    return 1
}

cmd_unlock() {
    _after_native="${1:-0}"
    # Record unlock generation BEFORE acquiring lock so any in-flight lock aborts promptly.
    record_unlock_gen "$PF_ENV_GEN"

    if [ "$ENABLED" = "1" ] && [ "$UNLOCK_DELAY" -gt 0 ] 2>/dev/null; then
        "$PF_SLEEP_CMD" "$UNLOCK_DELAY"
    fi

    acquire_lock || return 1
    load_state
    reconcile_interrupted_pending_on_unlock

    _restore_only_reg="$RESTORE_ONLY_IF_BY_APP"
    _restore_only_air="$AIRPLANE_ONLY_IF_BY_APP"
    _restore_only_bs="$BATTERY_SAVER_ONLY_IF_BY_APP"
    if [ "$ENABLED" != "1" ]; then
        if ! has_any_owned_feature; then
            log_msg "INFO" "unlock skipped: global ENABLED=0 and no residual owned features"
            return 0
        fi
        _restore_only_reg=1
        _restore_only_air=1
        _restore_only_bs=1
        log_msg "INFO" "global ENABLED=0: restoring only residual features owned by PrivacyFlip"
    fi
    REBLOCK_RUNS=0

    # Restore sensors immediately
    if [ "$CAMERA_ENABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_CAMERA" "$_restore_only_reg"; then
            _cam=$(get_sensor_state 2)
            if [ "$CAMERA_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_cam" = "enabled" ]; then
                BY_APP_CAMERA=0
                log_msg "INFO" "Camera already enabled on unlock"
            else
                set_sensor camera enable
                if verify_state "get_sensor_state 2" "enabled" 2 0.2 "sensor_privacy"; then
                    BY_APP_CAMERA=0
                    log_msg "INFO" "Camera enabled on unlock"
                else
                    log_msg "WARN" "Camera still not enabled after unlock attempt; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "Camera left as-is on unlock (not disabled by PrivacyFlip)"
        fi
    fi

    if [ "$MIC_ENABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_MIC" "$_restore_only_reg"; then
            _mic=$(get_sensor_state 1)
            if [ "$MIC_ONLY_IF_NOT_ENABLED" = "1" ] && [ "$_mic" = "enabled" ]; then
                BY_APP_MIC=0
                log_msg "INFO" "Microphone already enabled on unlock"
            else
                set_sensor microphone enable
                if verify_state "get_sensor_state 1" "enabled" 2 0.2 "sensor_privacy"; then
                    BY_APP_MIC=0
                    log_msg "INFO" "Microphone enabled on unlock"
                else
                    log_msg "WARN" "Microphone still not enabled after unlock attempt; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "Microphone left as-is on unlock (not disabled by PrivacyFlip)"
        fi
    fi

    # Protection modes (turn OFF on unlock; keep BY_APP=1 if disable fails)
    if [ "$AIRPLANE_DISABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_AIRPLANE" "$_restore_only_air"; then
            _as=$(get_airplane_state)
            if [ "$_as" = "disabled" ]; then
                BY_APP_AIRPLANE=0
                log_msg "INFO" "Airplane Mode already disabled on unlock"
            else
                set_airplane disable
                if verify_state "get_airplane_state" "disabled" 3 0.3 ""; then
                    BY_APP_AIRPLANE=0
                    log_msg "INFO" "Airplane Mode disabled on unlock"
                else
                    log_msg "WARN" "Airplane Mode disable failed on unlock; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "Airplane Mode left on (not enabled by PrivacyFlip)"
        fi
    fi

    if [ "$BATTERY_SAVER_DISABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_BATTERY_SAVER" "$_restore_only_bs"; then
            _bvs=$(get_battery_saver_state)
            if [ "$_bvs" = "disabled" ]; then
                BY_APP_BATTERY_SAVER=0
                restore_bs_pause_policy
                log_msg "INFO" "Battery Saver already disabled on unlock"
            else
                set_battery_saver disable
                if verify_state "get_battery_saver_state" "disabled" 3 0.3 "power"; then
                    BY_APP_BATTERY_SAVER=0
                    restore_bs_pause_policy
                    log_msg "INFO" "Battery Saver disabled on unlock"
                else
                    log_msg "WARN" "Battery Saver disable failed on unlock; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "Battery Saver left on (not enabled by PrivacyFlip)"
        fi
    fi
    if [ "$BY_APP_BS_CONSTANTS" = "1" ] && [ "$(get_battery_saver_state)" = "disabled" ]; then
        restore_bs_pause_policy
    elif [ -n "$TEMP_BS_WHITELIST_ADDED" ]; then
        restore_temp_bs_whitelist
    fi

    # Regular radios & services
    if [ "$WIFI_ENABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_WIFI" "$_restore_only_reg"; then
            invalidate_cache wifi
            _ws=$(get_wifi_state)
            if [ "$_ws" = "enabled" ] && { [ "$_after_native" = "1" ] || [ "$WIFI_ONLY_IF_NOT_ENABLED" = "1" ]; }; then
                BY_APP_WIFI=0
                log_msg "INFO" "Wi-Fi already enabled on unlock"
            else
                set_wifi enable
                if verify_state "get_wifi_state" "enabled" 3 0.3 "wifi"; then
                    BY_APP_WIFI=0
                    log_msg "INFO" "Wi-Fi enabled on unlock"
                else
                    log_msg "WARN" "Wi-Fi enable failed on unlock; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "Wi-Fi left as-is on unlock (not disabled by PrivacyFlip)"
        fi
    fi

    if [ "$BT_ENABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_BT" "$_restore_only_reg"; then
            invalidate_cache bluetooth_manager
            _bs=$(get_bt_state)
            if [ "$_bs" = "enabled" ] && { [ "$_after_native" = "1" ] || [ "$BT_ONLY_IF_NOT_ENABLED" = "1" ]; }; then
                BY_APP_BT=0
                log_msg "INFO" "Bluetooth already enabled on unlock"
            else
                set_bt enable
                if verify_state "get_bt_state" "enabled" 3 0.3 "bluetooth_manager"; then
                    BY_APP_BT=0
                    log_msg "INFO" "Bluetooth enabled on unlock"
                else
                    log_msg "WARN" "Bluetooth enable failed on unlock; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "Bluetooth left as-is on unlock (not disabled by PrivacyFlip)"
        fi
    fi

    if [ "$DATA_ENABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_DATA" "$_restore_only_reg"; then
            invalidate_cache telephony.registry
            _ds=$(get_data_state)
            if [ "$_ds" = "enabled" ] && { [ "$_after_native" = "1" ] || [ "$DATA_ONLY_IF_NOT_ENABLED" = "1" ]; }; then
                BY_APP_DATA=0
                log_msg "INFO" "Mobile Data already enabled on unlock"
            else
                set_data enable
                if verify_state "get_data_state" "enabled" 3 0.3 "telephony.registry"; then
                    BY_APP_DATA=0
                    log_msg "INFO" "Mobile Data enabled on unlock"
                else
                    log_msg "WARN" "Mobile Data enable failed on unlock; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "Mobile Data left as-is on unlock (not disabled by PrivacyFlip)"
        fi
    fi

    if [ "$LOCATION_ENABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_LOCATION" "$_restore_only_reg"; then
            _ls=$(get_location_state)
            if [ "$_ls" = "enabled" ] && { [ "$_after_native" = "1" ] || [ "$LOCATION_ONLY_IF_NOT_ENABLED" = "1" ]; }; then
                BY_APP_LOCATION=0
                log_msg "INFO" "Location already enabled on unlock"
            else
                set_location enable
                if verify_state "get_location_state" "enabled" 2 0.2 ""; then
                    BY_APP_LOCATION=0
                    log_msg "INFO" "Location enabled on unlock"
                else
                    log_msg "WARN" "Location enable failed on unlock; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "Location left as-is on unlock (not disabled by PrivacyFlip)"
        fi
    fi

    if [ "$NFC_ENABLE_ON_UNLOCK" = "1" ]; then
        if _should_restore "$BY_APP_NFC" "$_restore_only_reg"; then
            invalidate_cache nfc
            _ns=$(get_nfc_state)
            if [ "$_ns" = "enabled" ] && { [ "$_after_native" = "1" ] || [ "$NFC_ONLY_IF_NOT_ENABLED" = "1" ]; }; then
                BY_APP_NFC=0
                log_msg "INFO" "NFC already enabled on unlock"
            else
                set_nfc enable
                if verify_state "get_nfc_state" "enabled" 4 0.4 "nfc"; then
                    BY_APP_NFC=0
                    log_msg "INFO" "NFC enabled on unlock"
                else
                    log_msg "WARN" "NFC enable failed on unlock; keeping ownership"
                fi
            fi
        else
            log_msg "INFO" "NFC left as-is on unlock (not disabled by PrivacyFlip)"
        fi
    fi

    save_state
}

cmd_reblock() {
    if [ "$ENABLED" != "1" ]; then
        log_msg "INFO" "reblock skipped: global ENABLED=0"
        return 0
    fi
    if [ "$KEEP_OFF_WHILE_LOCKED" != "1" ]; then
        log_msg "INFO" "reblock skipped: KEEP_OFF_WHILE_LOCKED=0"
        return 0
    fi
    acquire_lock || return 1
    load_state
    if is_superseded; then
        return 0
    fi
    if ! is_screen_locked; then
        log_msg "INFO" "reblock skipped: screen is not locked"
        return 0
    fi
    _runs="$REBLOCK_RUNS"
    case "$_runs" in
        ''|*[!0-9]*) _runs=0 ;;
    esac
    _cap="$MAX_REBLOCKS_PER_LOCK"
    case "$_cap" in
        ''|*[!0-9]*) _cap=5 ;;
    esac
    if [ "$_runs" -ge "$_cap" ]; then
        log_msg "INFO" "reblock skipped: reached cap ($_runs/$_cap)"
        return 0
    fi
    if is_exempt_app_foreground; then
        log_msg "INFO" "reblock skipped: exempt app in foreground"
        return 0
    fi

    _hotspot=0
    if is_hotspot_active; then
        _hotspot=1
    fi
    _acted=0

    # Re-disable only features currently owned by PrivacyFlip4Tasker (BY_APP_*=1).
    # Camera and microphone are intentionally skipped: Android refuses sensor privacy toggles while locked.
    if [ "$WIFI_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_WIFI" = "1" ]; then
        if [ "$_hotspot" != "1" ] && ! is_wifi_ssid_exempt && ! is_feature_exempt_by_app "wifi"; then
            if [ "$WIFI_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_wifi_connected "reblock Wi-Fi"; then
                :
            elif [ "$(get_wifi_state)" = "enabled" ]; then
                set_wifi disable
                if verify_state "get_wifi_state" "disabled" 3 0.3 "wifi"; then
                    _acted=1
                    log_msg "INFO" "reblock: Wi-Fi re-disabled"
                fi
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    if [ "$BT_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_BT" = "1" ]; then
        if is_feature_exempt_by_app "bt"; then
            :
        elif [ "$BT_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_bt_connected "reblock Bluetooth"; then
            :
        elif [ "$(get_bt_state)" = "enabled" ]; then
            set_bt disable
            if verify_state "get_bt_state" "disabled" 3 0.3 "bluetooth_manager"; then
                _acted=1
                log_msg "INFO" "reblock: Bluetooth re-disabled"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    if [ "$DATA_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_DATA" = "1" ]; then
        if [ "$_hotspot" != "1" ] && ! is_feature_exempt_by_app "data"; then
            if [ "$DATA_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_media_playing "reblock Mobile Data (media)"; then
                :
            elif [ "$(get_data_state)" = "enabled" ]; then
                set_data disable
                if verify_state "get_data_state" "disabled" 3 0.3 "telephony.registry"; then
                    _acted=1
                    log_msg "INFO" "reblock: Mobile Data re-disabled"
                fi
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    if [ "$LOCATION_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_LOCATION" = "1" ]; then
        if is_feature_exempt_by_app "location"; then
            :
        elif [ "$LOCATION_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_location_in_use "reblock Location"; then
            :
        elif [ "$(get_location_state)" = "enabled" ]; then
            set_location disable
            if verify_state "get_location_state" "disabled" 2 0.2 ""; then
                _acted=1
                log_msg "INFO" "reblock: Location re-disabled"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    if [ "$NFC_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_NFC" = "1" ]; then
        if ! is_feature_exempt_by_app "nfc" && [ "$(get_nfc_state)" = "enabled" ]; then
            set_nfc disable
            if verify_state "get_nfc_state" "disabled" 4 0.4 "nfc"; then
                _acted=1
                log_msg "INFO" "reblock: NFC re-disabled"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    if [ "$AIRPLANE_ENABLE_ON_LOCK" = "1" ] && [ "$BY_APP_AIRPLANE" = "1" ]; then
        if [ "$_hotspot" != "1" ] && ! is_feature_exempt_by_app "airplane" && [ "$(get_airplane_state)" = "disabled" ]; then
            set_airplane enable
            if verify_state "get_airplane_state" "enabled" 3 0.3 ""; then
                _acted=1
                log_msg "INFO" "reblock: Airplane Mode re-enabled"
            fi
        fi
    fi

    _lock_abort_if_stale && return 0

    if [ "$BATTERY_SAVER_ENABLE_ON_LOCK" = "1" ] && [ "$BY_APP_BATTERY_SAVER" = "1" ]; then
        if ! is_feature_exempt_by_app "battery_saver" && ! { [ "$BATTERY_SAVER_SKIP_WHEN_CHARGING" = "1" ] && _should_skip_by_usage check_charging "reblock Battery Saver (charging)"; } && ! is_bs_exempt_app_running && [ "$(get_battery_saver_state)" = "disabled" ]; then
            apply_bs_pause_policy || true
            set_battery_saver enable
            if verify_state "get_battery_saver_state" "enabled" 3 0.3 "power"; then
                _acted=1
                log_msg "INFO" "reblock: Battery Saver re-enabled"
            else
                restore_bs_pause_policy
            fi
        fi
    fi

    if [ "$_acted" = "1" ]; then
        REBLOCK_RUNS=$((_runs + 1))
        log_msg "INFO" "reblock completed (run $REBLOCK_RUNS/$_cap)"
    fi
    save_state
}

# ---------- Native-first plan / commit subcommands ----------
_append_item() {
    if [ -z "$_plan_items" ]; then
        _plan_items="$1"
    else
        _plan_items="$_plan_items $1"
    fi
}

cmd_plan_lock() {
    if [ "$ENABLED" != "1" ]; then
        clear_pending
        log_msg "INFO" "plan-lock result: MODE=skip reason=disabled"
        echo "MODE=skip"
        return 0
    fi
    if [ "$(effective_action_mode)" = "shell" ]; then
        clear_pending
        log_msg "INFO" "plan-lock result: MODE=shell"
        echo "MODE=shell"
        return 0
    fi
    acquire_lock || return 1
    load_state
    log_msg "INFO" "plan-lock start (gen=$_LOCK_GEN screen=$PF_ENV_SCREEN keyg=$PF_ENV_KEYG chg=$PF_ENV_CHARGING bt_conn=$PF_ENV_BT_CONN)"
    if is_superseded; then
        clear_pending
        log_msg "INFO" "plan-lock result: MODE=skip reason=superseded"
        echo "MODE=skip"
        return 0
    fi
    if ! is_screen_locked; then
        clear_pending
        log_msg "INFO" "plan-lock result: MODE=skip reason=not_locked"
        echo "MODE=skip"
        return 0
    fi
    if is_exempt_app_foreground; then
        clear_pending
        log_msg "INFO" "plan-lock result: MODE=skip reason=exempt_app"
        echo "MODE=skip"
        return 0
    fi

    _hotspot=0
    is_hotspot_active && _hotspot=1
    _plan_items=""

    if [ "$WIFI_DISABLE_ON_LOCK" = "1" ] && [ "$_hotspot" != "1" ] && ! is_wifi_ssid_exempt && ! is_feature_exempt_by_app "wifi"; then
        if ! { [ "$WIFI_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_wifi_connected "plan-lock Wi-Fi"; }; then
            [ "$(get_wifi_state)" = "enabled" ] && _append_item "WIFI=disable"
        fi
    fi
    if [ "$BT_DISABLE_ON_LOCK" = "1" ] && ! is_feature_exempt_by_app "bt"; then
        if ! { [ "$BT_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_bt_connected "plan-lock Bluetooth"; }; then
            [ "$(get_bt_state)" = "enabled" ] && _append_item "BT=disable"
        fi
    fi
    if [ "$DATA_DISABLE_ON_LOCK" = "1" ] && [ "$_hotspot" != "1" ] && ! is_feature_exempt_by_app "data"; then
        if ! { [ "$DATA_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_media_playing "plan-lock Mobile Data (media)"; }; then
            [ "$(get_data_state)" = "enabled" ] && _append_item "DATA=disable"
        fi
    fi
    if [ "$LOCATION_DISABLE_ON_LOCK" = "1" ] && ! is_feature_exempt_by_app "location"; then
        if ! { [ "$LOCATION_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_location_in_use "plan-lock Location"; }; then
            [ "$(get_location_state)" = "enabled" ] && _append_item "LOCATION=disable"
        fi
    fi
    if [ "$NFC_DISABLE_ON_LOCK" = "1" ] && ! is_feature_exempt_by_app "nfc"; then
        [ "$(get_nfc_state)" = "enabled" ] && _append_item "NFC=disable"
    fi
    if [ "$AIRPLANE_ENABLE_ON_LOCK" = "1" ] && [ "$_hotspot" != "1" ] && ! is_feature_exempt_by_app "airplane"; then
        [ "$(get_airplane_state)" = "disabled" ] && _append_item "AIRPLANE=enable"
    fi
    if [ "$BATTERY_SAVER_ENABLE_ON_LOCK" = "1" ] && ! is_feature_exempt_by_app "battery_saver" && ! { [ "$BATTERY_SAVER_SKIP_WHEN_CHARGING" = "1" ] && _should_skip_by_usage check_charging "plan-lock Battery Saver (charging)"; } && ! is_bs_exempt_app_running; then
        if [ "$(get_battery_saver_state)" = "disabled" ]; then
            apply_bs_pause_policy || true
            _append_item "BATTERY_SAVER=enable"
            save_state
        fi
    fi

    _plan_id="${_LOCK_GEN:-0}_$$_$(date +%s 2>/dev/null || echo 0)"
    save_pending "lock" "$_LOCK_GEN" "$_plan_id" "$_plan_items"
    log_msg "INFO" "plan-lock result: MODE=native id=$_plan_id items=[$_plan_items]"
    echo "MODE=native"
    echo "PLAN_ID=$_plan_id"
    for _tok in $_plan_items; do
        echo "$_tok"
    done
}

_commit_one_lock_item() {
    _tok="$1"
    case "$_tok" in
        WIFI=disable)
            invalidate_cache wifi
            if [ "$(get_wifi_state)" = "disabled" ]; then
                BY_APP_WIFI=1
                log_msg "INFO" "Wi-Fi disabled via Tasker native action"
            else
                set_wifi disable
                if verify_state "get_wifi_state" "disabled" 3 0.3 "wifi"; then
                    BY_APP_WIFI=1
                    log_msg "INFO" "Wi-Fi disabled via shell fallback"
                else
                    log_msg "WARN" "Wi-Fi did not read back as disabled; ownership not claimed"
                fi
            fi
            ;;
        BT=disable)
            invalidate_cache bluetooth_manager
            if [ "$(get_bt_state)" = "disabled" ]; then
                BY_APP_BT=1
                log_msg "INFO" "Bluetooth disabled via Tasker native action"
            else
                set_bt disable
                if verify_state "get_bt_state" "disabled" 3 0.3 "bluetooth_manager"; then
                    BY_APP_BT=1
                    log_msg "INFO" "Bluetooth disabled via shell fallback"
                else
                    log_msg "WARN" "Bluetooth did not read back as disabled; ownership not claimed"
                fi
            fi
            ;;
        DATA=disable)
            invalidate_cache telephony.registry
            if [ "$(get_data_state)" = "disabled" ]; then
                BY_APP_DATA=1
                log_msg "INFO" "Mobile Data disabled via Tasker native action"
            else
                set_data disable
                if verify_state "get_data_state" "disabled" 3 0.3 "telephony.registry"; then
                    BY_APP_DATA=1
                    log_msg "INFO" "Mobile Data disabled via shell fallback"
                else
                    log_msg "WARN" "Mobile Data did not read back as disabled; ownership not claimed"
                fi
            fi
            ;;
        LOCATION=disable)
            if [ "$(get_location_state)" = "disabled" ]; then
                BY_APP_LOCATION=1
                log_msg "INFO" "Location disabled via Tasker native action"
            else
                set_location disable
                if verify_state "get_location_state" "disabled" 2 0.2 ""; then
                    BY_APP_LOCATION=1
                    log_msg "INFO" "Location disabled via shell fallback"
                else
                    log_msg "WARN" "Location did not read back as disabled; ownership not claimed"
                fi
            fi
            ;;
        NFC=disable)
            invalidate_cache nfc
            if [ "$(get_nfc_state)" = "disabled" ]; then
                BY_APP_NFC=1
                log_msg "INFO" "NFC disabled via Tasker native action"
            else
                set_nfc disable
                if verify_state "get_nfc_state" "disabled" 4 0.4 "nfc"; then
                    BY_APP_NFC=1
                    log_msg "INFO" "NFC disabled via shell fallback"
                else
                    log_msg "WARN" "NFC did not read back as disabled; ownership not claimed"
                fi
            fi
            ;;
        AIRPLANE=enable)
            if [ "$(get_airplane_state)" = "enabled" ]; then
                BY_APP_AIRPLANE=1
                log_msg "INFO" "Airplane Mode enabled via Tasker native action"
            else
                set_airplane enable
                if verify_state "get_airplane_state" "enabled" 3 0.3 ""; then
                    BY_APP_AIRPLANE=1
                    log_msg "INFO" "Airplane Mode enabled via shell fallback"
                else
                    log_msg "WARN" "Airplane Mode did not read back as enabled; ownership not claimed"
                fi
            fi
            ;;
        BATTERY_SAVER=enable)
            invalidate_cache power
            if [ "$(get_battery_saver_state)" = "enabled" ]; then
                BY_APP_BATTERY_SAVER=1
                log_msg "INFO" "Battery Saver enabled via Tasker native action"
            else
                apply_bs_pause_policy || true
                set_battery_saver enable
                if verify_state "get_battery_saver_state" "enabled" 3 0.3 "power"; then
                    BY_APP_BATTERY_SAVER=1
                    log_msg "INFO" "Battery Saver enabled via shell fallback"
                else
                    restore_bs_pause_policy
                    log_msg "WARN" "Battery Saver did not read back as enabled; ownership not claimed"
                fi
            fi
            ;;
    esac
}

cmd_commit_lock() {
    if [ "$ENABLED" != "1" ]; then
        clear_pending
        log_msg "INFO" "commit-lock skipped: global ENABLED=0"
        return 0
    fi
    acquire_lock || return 1
    if [ "$(effective_action_mode)" = "shell" ]; then
        log_msg "WARN" "commit-lock aborted: effective action mode is shell (no implicit fallback)"
        return 0
    fi
    if [ ! -f "$PF_PENDING_FILE" ]; then
        log_msg "WARN" "commit-lock aborted: pending file missing (no implicit fallback)"
        return 0
    fi
    load_pending
    if [ "$PENDING_OP" != "lock" ]; then
        log_msg "WARN" "commit-lock aborted: pending op mismatch (expected=lock actual=$PENDING_OP)"
        return 0
    fi
    if [ -n "$_LOCK_GEN" ] && [ -n "$PENDING_GEN" ] && [ "$PENDING_GEN" != "$_LOCK_GEN" ]; then
        log_msg "WARN" "commit-lock aborted: pending gen mismatch (expected=$_LOCK_GEN actual=$PENDING_GEN)"
        return 0
    fi
    if [ -n "$PF_ENV_PENDING_ID" ] && [ "$PENDING_ID" != "$PF_ENV_PENDING_ID" ]; then
        log_msg "WARN" "commit-lock aborted: pending id mismatch (expected=$PF_ENV_PENDING_ID actual=$PENDING_ID)"
        return 0
    fi
    _items="$PENDING_ITEMS"
    log_msg "INFO" "commit-lock start (gen=$_LOCK_GEN pid=$PF_ENV_PENDING_ID items=[$_items])"
    clear_pending
    load_state
    if is_superseded || ! is_screen_locked; then
        log_msg "INFO" "commit-lock aborted: superseded or screen unlocked"
        save_state
        return 0
    fi
    REBLOCK_RUNS=0
    [ -n "$_LOCK_GEN" ] && STATE_LOCK_GEN="$_LOCK_GEN"
    for _tok in $_items; do
        _lock_abort_if_stale && return 0
        _commit_one_lock_item "$_tok"
    done
    save_state
}

cmd_plan_unlock() {
    record_unlock_gen "$PF_ENV_GEN"
    acquire_lock || return 1
    load_state
    reconcile_interrupted_pending_on_unlock

    _restore_only_reg="$RESTORE_ONLY_IF_BY_APP"
    _restore_only_air="$AIRPLANE_ONLY_IF_BY_APP"
    _restore_only_bs="$BATTERY_SAVER_ONLY_IF_BY_APP"
    if [ "$ENABLED" != "1" ]; then
        if ! has_any_owned_feature; then
            echo "MODE=skip"
            return 0
        fi
        _restore_only_reg=1
        _restore_only_air=1
        _restore_only_bs=1
    fi
    if [ "$(effective_action_mode)" = "shell" ]; then
        echo "MODE=shell"
        return 0
    fi

    _plan_items=""
    if [ "$AIRPLANE_DISABLE_ON_UNLOCK" = "1" ] && _should_restore "$BY_APP_AIRPLANE" "$_restore_only_air"; then
        [ "$(get_airplane_state)" != "disabled" ] && _append_item "AIRPLANE=disable"
    fi
    if [ "$BATTERY_SAVER_DISABLE_ON_UNLOCK" = "1" ] && _should_restore "$BY_APP_BATTERY_SAVER" "$_restore_only_bs"; then
        [ "$(get_battery_saver_state)" != "disabled" ] && _append_item "BATTERY_SAVER=disable"
    fi
    if [ "$WIFI_ENABLE_ON_UNLOCK" = "1" ] && _should_restore "$BY_APP_WIFI" "$_restore_only_reg"; then
        [ "$(get_wifi_state)" != "enabled" ] && _append_item "WIFI=enable"
    fi
    if [ "$BT_ENABLE_ON_UNLOCK" = "1" ] && _should_restore "$BY_APP_BT" "$_restore_only_reg"; then
        [ "$(get_bt_state)" != "enabled" ] && _append_item "BT=enable"
    fi
    if [ "$DATA_ENABLE_ON_UNLOCK" = "1" ] && _should_restore "$BY_APP_DATA" "$_restore_only_reg"; then
        [ "$(get_data_state)" != "enabled" ] && _append_item "DATA=enable"
    fi
    if [ "$LOCATION_ENABLE_ON_UNLOCK" = "1" ] && _should_restore "$BY_APP_LOCATION" "$_restore_only_reg"; then
        [ "$(get_location_state)" != "enabled" ] && _append_item "LOCATION=enable"
    fi
    if [ "$NFC_ENABLE_ON_UNLOCK" = "1" ] && _should_restore "$BY_APP_NFC" "$_restore_only_reg"; then
        [ "$(get_nfc_state)" != "enabled" ] && _append_item "NFC=enable"
    fi

    log_msg "INFO" "plan-unlock result: MODE=native items=[$_plan_items]"
    echo "MODE=native"
    for _tok in $_plan_items; do
        echo "$_tok"
    done
}

cmd_commit_unlock() {
    cmd_unlock 1
}

cmd_plan_reblock() {
    if [ "$ENABLED" != "1" ] || [ "$KEEP_OFF_WHILE_LOCKED" != "1" ]; then
        clear_pending
        echo "MODE=skip"
        return 0
    fi
    if [ "$(effective_action_mode)" = "shell" ]; then
        clear_pending
        echo "MODE=shell"
        return 0
    fi
    acquire_lock || return 1
    load_state
    if is_superseded || ! is_screen_locked || is_exempt_app_foreground; then
        clear_pending
        echo "MODE=skip"
        return 0
    fi
    _runs="$REBLOCK_RUNS"
    case "$_runs" in ''|*[!0-9]*) _runs=0 ;; esac
    _cap="$MAX_REBLOCKS_PER_LOCK"
    case "$_cap" in ''|*[!0-9]*) _cap=5 ;; esac
    if [ "$_runs" -ge "$_cap" ]; then
        clear_pending
        echo "MODE=skip"
        return 0
    fi

    _hotspot=0
    is_hotspot_active && _hotspot=1
    _plan_items=""

    if [ "$WIFI_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_WIFI" = "1" ] && [ "$_hotspot" != "1" ] && ! is_feature_exempt_by_app "wifi" && ! is_wifi_ssid_exempt; then
        if ! { [ "$WIFI_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_wifi_connected "plan-reblock Wi-Fi"; }; then
            [ "$(get_wifi_state)" = "enabled" ] && _append_item "WIFI=disable"
        fi
    fi
    if [ "$BT_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_BT" = "1" ] && ! is_feature_exempt_by_app "bt"; then
        if ! { [ "$BT_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_bt_connected "plan-reblock Bluetooth"; }; then
            [ "$(get_bt_state)" = "enabled" ] && _append_item "BT=disable"
        fi
    fi
    if [ "$DATA_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_DATA" = "1" ] && [ "$_hotspot" != "1" ] && ! is_feature_exempt_by_app "data"; then
        if ! { [ "$DATA_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_media_playing "plan-reblock Mobile Data (media)"; }; then
            [ "$(get_data_state)" = "enabled" ] && _append_item "DATA=disable"
        fi
    fi
    if [ "$LOCATION_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_LOCATION" = "1" ] && ! is_feature_exempt_by_app "location"; then
        if ! { [ "$LOCATION_ONLY_IF_UNUSED" = "1" ] && _should_skip_by_usage check_location_in_use "plan-reblock Location"; }; then
            [ "$(get_location_state)" = "enabled" ] && _append_item "LOCATION=disable"
        fi
    fi
    if [ "$NFC_DISABLE_ON_LOCK" = "1" ] && [ "$BY_APP_NFC" = "1" ] && ! is_feature_exempt_by_app "nfc"; then
        [ "$(get_nfc_state)" = "enabled" ] && _append_item "NFC=disable"
    fi
    if [ "$AIRPLANE_ENABLE_ON_LOCK" = "1" ] && [ "$BY_APP_AIRPLANE" = "1" ] && [ "$_hotspot" != "1" ] && ! is_feature_exempt_by_app "airplane"; then
        [ "$(get_airplane_state)" = "disabled" ] && _append_item "AIRPLANE=enable"
    fi
    if [ "$BATTERY_SAVER_ENABLE_ON_LOCK" = "1" ] && [ "$BY_APP_BATTERY_SAVER" = "1" ] && ! is_feature_exempt_by_app "battery_saver" && ! _should_skip_by_usage check_charging "plan-reblock Battery Saver (charging)" && ! is_bs_exempt_app_running; then
        if [ "$(get_battery_saver_state)" = "disabled" ]; then
            apply_bs_pause_policy || true
            _append_item "BATTERY_SAVER=enable"
            save_state
        fi
    fi

    _plan_id="${_LOCK_GEN:-0}_$$_$(date +%s 2>/dev/null || echo 0)"
    save_pending "reblock" "$_LOCK_GEN" "$_plan_id" "$_plan_items"
    echo "MODE=native"
    echo "PLAN_ID=$_plan_id"
    for _tok in $_plan_items; do
        echo "$_tok"
    done
}

cmd_commit_reblock() {
    if [ "$ENABLED" != "1" ] || [ "$KEEP_OFF_WHILE_LOCKED" != "1" ]; then
        clear_pending
        return 0
    fi
    acquire_lock || return 1
    if [ "$(effective_action_mode)" = "shell" ]; then
        log_msg "WARN" "commit-reblock aborted: effective action mode is shell (no implicit fallback)"
        return 0
    fi
    if [ ! -f "$PF_PENDING_FILE" ]; then
        log_msg "WARN" "commit-reblock aborted: pending file missing (no implicit fallback)"
        return 0
    fi
    load_pending
    if [ "$PENDING_OP" != "reblock" ]; then
        log_msg "WARN" "commit-reblock aborted: pending op mismatch (expected=reblock actual=$PENDING_OP)"
        return 0
    fi
    if [ -n "$_LOCK_GEN" ] && [ -n "$PENDING_GEN" ] && [ "$PENDING_GEN" != "$_LOCK_GEN" ]; then
        log_msg "WARN" "commit-reblock aborted: pending gen mismatch (expected=$_LOCK_GEN actual=$PENDING_GEN)"
        return 0
    fi
    if [ -n "$PF_ENV_PENDING_ID" ] && [ "$PENDING_ID" != "$PF_ENV_PENDING_ID" ]; then
        log_msg "WARN" "commit-reblock aborted: pending id mismatch (expected=$PF_ENV_PENDING_ID actual=$PENDING_ID)"
        return 0
    fi
    _items="$PENDING_ITEMS"
    log_msg "INFO" "commit-lock start (gen=$_LOCK_GEN pid=$PF_ENV_PENDING_ID items=[$_items])"
    clear_pending
    load_state
    if is_superseded || ! is_screen_locked; then
        return 0
    fi
    _runs="$REBLOCK_RUNS"
    case "$_runs" in ''|*[!0-9]*) _runs=0 ;; esac
    _cap="$MAX_REBLOCKS_PER_LOCK"
    case "$_cap" in ''|*[!0-9]*) _cap=5 ;; esac
    if [ "$_runs" -ge "$_cap" ]; then
        return 0
    fi
    _acted=0
    for _tok in $_items; do
        _lock_abort_if_stale && return 0
        case "$_tok" in
            WIFI=disable)
                invalidate_cache wifi
                if [ "$(get_wifi_state)" = "disabled" ]; then
                    _acted=1; log_msg "INFO" "reblock: Wi-Fi re-disabled via native action"
                else
                    set_wifi disable
                    verify_state "get_wifi_state" "disabled" 3 0.3 "wifi" && _acted=1 && log_msg "INFO" "reblock: Wi-Fi re-disabled via shell fallback"
                fi
                ;;
            BT=disable)
                invalidate_cache bluetooth_manager
                if [ "$(get_bt_state)" = "disabled" ]; then
                    _acted=1; log_msg "INFO" "reblock: Bluetooth re-disabled via native action"
                else
                    set_bt disable
                    verify_state "get_bt_state" "disabled" 3 0.3 "bluetooth_manager" && _acted=1 && log_msg "INFO" "reblock: Bluetooth re-disabled via shell fallback"
                fi
                ;;
            DATA=disable)
                invalidate_cache telephony.registry
                if [ "$(get_data_state)" = "disabled" ]; then
                    _acted=1; log_msg "INFO" "reblock: Mobile Data re-disabled via native action"
                else
                    set_data disable
                    verify_state "get_data_state" "disabled" 3 0.3 "telephony.registry" && _acted=1 && log_msg "INFO" "reblock: Mobile Data re-disabled via shell fallback"
                fi
                ;;
            LOCATION=disable)
                if [ "$(get_location_state)" = "disabled" ]; then
                    _acted=1; log_msg "INFO" "reblock: Location re-disabled via native action"
                else
                    set_location disable
                    verify_state "get_location_state" "disabled" 2 0.2 "" && _acted=1 && log_msg "INFO" "reblock: Location re-disabled via shell fallback"
                fi
                ;;
            NFC=disable)
                invalidate_cache nfc
                if [ "$(get_nfc_state)" = "disabled" ]; then
                    _acted=1; log_msg "INFO" "reblock: NFC re-disabled via native action"
                else
                    set_nfc disable
                    verify_state "get_nfc_state" "disabled" 4 0.4 "nfc" && _acted=1 && log_msg "INFO" "reblock: NFC re-disabled via shell fallback"
                fi
                ;;
            AIRPLANE=enable)
                if [ "$(get_airplane_state)" = "enabled" ]; then
                    _acted=1; log_msg "INFO" "reblock: Airplane Mode re-enabled via native action"
                else
                    set_airplane enable
                    verify_state "get_airplane_state" "enabled" 3 0.3 "" && _acted=1 && log_msg "INFO" "reblock: Airplane Mode re-enabled via shell fallback"
                fi
                ;;
            BATTERY_SAVER=enable)
                invalidate_cache power
                if [ "$(get_battery_saver_state)" = "enabled" ]; then
                    _acted=1; log_msg "INFO" "reblock: Battery Saver re-enabled via native action"
                else
                    apply_bs_pause_policy || true
                    set_battery_saver enable
                    if verify_state "get_battery_saver_state" "enabled" 3 0.3 "power"; then
                        _acted=1; log_msg "INFO" "reblock: Battery Saver re-enabled via shell fallback"
                    else
                        restore_bs_pause_policy
                    fi
                fi
                ;;
        esac
    done
    if [ "$_acted" = "1" ]; then
        REBLOCK_RUNS=$((_runs + 1))
        log_msg "INFO" "commit-reblock completed (run $REBLOCK_RUNS/$_cap)"
    fi
    save_state
}

cmd_toggle() {
    # Guard against turning protection OFF while locked (matches upstream TileTurnOffNeedsUnlock).
    if [ "$ENABLED" = "1" ]; then
        if [ "$PF_ENV_LOCKED" = "1" ] || { [ "$PF_ENV_LOCKED" != "0" ] && is_screen_locked; }; then
            echo "PrivacyFlip: LOCKED (unlock to disable)"
            log_msg "INFO" "toggle blocked: cannot disable while screen is locked"
            return 1
        fi
    fi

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
    _tmp="${PF_CONF}.tmp.$$"
    if grep -q '^ENABLED=' "$PF_CONF"; then
        sed "s/^ENABLED=.*/ENABLED=$_new/" "$PF_CONF" > "$_tmp" && mv -f "$_tmp" "$PF_CONF"
    else
        cat "$PF_CONF" > "$_tmp"
        printf '\nENABLED=%s\n' "$_new" >> "$_tmp"
        mv -f "$_tmp" "$PF_CONF"
    fi
    log_msg "INFO" "toggle: ENABLED=$_new"
    echo "PrivacyFlip: $_label"
}

cmd_tile_state() {
    if [ "$ENABLED" != "1" ]; then
        echo "inactive"
    elif has_privilege; then
        echo "active"
    else
        echo "unavailable"
    fi
}

cmd_doctor() {
    _sdk=$(get_sdk_int)
    _uid=$(id -u 2>/dev/null | tr -d '\r ')
    _su_bin=$(command -v su 2>/dev/null || true)
    [ -z "$_su_bin" ] && _su_bin="none"
    _conf_exists="no"
    [ -f "$PF_CONF" ] && _conf_exists="yes"
    _state_exists="no"
    [ -f "$PF_STATE" ] && _state_exists="yes"
    _lock_present="no"
    [ -d "$PF_LOCKDIR" ] && _lock_present="yes"

    # Non-mutating dumpsys readability check
    _empty_svcs=""
    for _svc in wifi bluetooth_manager telephony.registry nfc sensor_privacy power window activity tethering appops audio; do
        _f=$(cached_dumpsys "$_svc")
        if [ ! -s "$_f" ]; then
            if [ -z "$_empty_svcs" ]; then
                _empty_svcs="$_svc"
            else
                _empty_svcs="$_empty_svcs,$_svc"
            fi
        fi
    done
    if [ -z "$_empty_svcs" ]; then
        _dumpsys_check="ok"
    else
        _dumpsys_check="empty:$_empty_svcs"
    fi

    # sensor_privacy probe
    _spf=$(cached_dumpsys sensor_privacy)
    if grep -q 'user_id=0' "$_spf" 2>/dev/null && grep -q 'state_type=' "$_spf" 2>/dev/null; then
        _sp_probe="populated"
    elif grep -q 'SENSOR PRIVACY MANAGER STATE' "$_spf" 2>/dev/null; then
        _sp_probe="header_only (default allowed; shell toggle may be restricted on this ROM)"
    else
        _sp_probe="empty"
    fi

    # NFC shell command probe (read-only help)
    _nfc_help=$(cmd nfc help 2>&1 || true)
    case "$_nfc_help" in
        *"enable-nfc"*|*"disable-nfc"*) _nfc_probe="cmd_nfc_v35" ;;
        *"No shell command implementation"*) _nfc_probe="no_shell_impl" ;;
        *) _nfc_probe="legacy_or_other" ;;
    esac

    # Location read
    _loc_val=$(settings get secure location_mode 2>/dev/null | tr -d '\r ')
    [ -z "$_loc_val" ] && _loc_val="unknown"

    # Tasker WRITE_SECURE_SETTINGS check
    _tasker_pkg=$(dumpsys package net.dinglisch.android.taskerm 2>/dev/null || true)
    if [ -z "$_tasker_pkg" ] || ! echo "$_tasker_pkg" | grep -q 'Package \[net.dinglisch.android.taskerm\]'; then
        _tasker_wss="not_installed"
    elif echo "$_tasker_pkg" | grep -q 'android.permission.WRITE_SECURE_SETTINGS: granted=true'; then
        _tasker_wss="granted"
    else
        _tasker_wss="denied (grant: adb shell pm grant net.dinglisch.android.taskerm android.permission.WRITE_SECURE_SETTINGS)"
    fi

    # Tasker Settings helper app check (needed for native Wi-Fi on Android 10+)
    _ts_pkg=$(pm list packages com.joaomgcd.taskersettings 2>/dev/null | tr -d '\r ')
    case "$_ts_pkg" in
        *"package:com.joaomgcd.taskersettings"*) _ts_state="installed" ;;
        *) _ts_state="not_installed (optional; Shizuku/Root fallback handles Wi-Fi)" ;;
    esac

    # Legacy original PrivacyFlip conflict check
    _legacy_pkg=$(dumpsys package io.github.dorumrr.privacyflip 2>/dev/null || true)
    if [ -z "$_legacy_pkg" ] || ! echo "$_legacy_pkg" | grep -q 'Package \[io.github.dorumrr.privacyflip\]'; then
        _legacy_state="absent"
    elif echo "$_legacy_pkg" | grep -Eq 'enabled=(2|3|4)([^0-9]|$)'; then
        _legacy_state="disabled_safe"
    else
        _legacy_state="WARNING_ENABLED (freeze or uninstall original app to avoid radio conflicts)"
    fi

    cat <<EOF
SDK_INT=$_sdk
UID=${_uid:-unknown}
PRIVILEGE_BACKEND=$PRIVILEGE_BACKEND (active=$(detect_backend))
SU_BIN=$_su_bin
ACTION_MODE=$ACTION_MODE (effective=$(effective_action_mode))
CONFIG_FILE=$PF_CONF (exists=$_conf_exists, ENABLED=$ENABLED, KEEP_OFF_WHILE_LOCKED=$KEEP_OFF_WHILE_LOCKED)
STATE_FILE=$PF_STATE (exists=$_state_exists)
LOCK_DIR=$PF_LOCKDIR (present=$_lock_present)
DUMPSYS_CHECK=$_dumpsys_check
SENSOR_PRIVACY_PROBE=$_sp_probe
NFC_CMD_PROBE=$_nfc_probe
LOCATION_SETTING_READ=$_loc_val
TASKER_WRITE_SECURE_SETTINGS=$_tasker_wss
TASKER_SETTINGS_APP=$_ts_state
LEGACY_PRIVACYFLIP_CONFLICT=$_legacy_state
EOF
}

cmd_status() {
    _ssid=$(get_wifi_ssid || true)
    _ssid_exempt="no"
    is_wifi_ssid_exempt && _ssid_exempt="yes"
    _hotspot="no"
    is_hotspot_active && _hotspot="yes"
    case "$(check_wifi_connected)" in
        active) _wifi_conn="yes" ;;
        inactive) _wifi_conn="no" ;;
        *) _wifi_conn="unknown" ;;
    esac
    case "$(check_bt_connected)" in
        active) _bt_conn="yes" ;;
        inactive) _bt_conn="no" ;;
        *) _bt_conn="unknown" ;;
    esac
    case "$(check_location_in_use)" in
        active) _loc_use="yes" ;;
        inactive) _loc_use="no" ;;
        *) _loc_use="unknown" ;;
    esac
    case "$(check_media_playing)" in
        active) _media="yes" ;;
        inactive) _media="no" ;;
        *) _media="unknown" ;;
    esac
    case "$(check_mic_in_use)" in
        active) _mic_use="yes" ;;
        inactive) _mic_use="no" ;;
        *) _mic_use="unknown" ;;
    esac
    case "$(check_charging)" in
        active) _chg="yes" ;;
        inactive) _chg="no" ;;
        *) _chg="unknown" ;;
    esac
    _bs_ex="no"
    is_bs_exempt_app_running && _bs_ex="yes"
    _fg=$(get_foreground_pkg || true)

    cat <<EOF
ENABLED=$ENABLED
PRIVILEGE_BACKEND=$PRIVILEGE_BACKEND (active=$(detect_backend))
ACTION_MODE=$ACTION_MODE (effective=$(effective_action_mode))
LOCK_TRIGGER_MODE=$LOCK_TRIGGER_MODE (immediate_compat=$SCREEN_LOCK_IMMEDIATE_COMPAT)
LOCK_DELAY=$LOCK_DELAY
UNLOCK_DELAY=$UNLOCK_DELAY
RESTORE_ONLY_IF_BY_APP=$RESTORE_ONLY_IF_BY_APP
KEEP_OFF_WHILE_LOCKED=$KEEP_OFF_WHILE_LOCKED (runs=$REBLOCK_RUNS/$MAX_REBLOCKS_PER_LOCK)
BATTERY_SAVER_PAUSE_ALL_APPS=$BATTERY_SAVER_PAUSE_ALL_APPS
BATTERY_SAVER_SKIP_WHEN_CHARGING=$BATTERY_SAVER_SKIP_WHEN_CHARGING
APP_FEATURE_EXEMPTIONS=$APP_FEATURE_EXEMPTIONS (include_fgs=$APP_FEATURE_EXEMPT_INCLUDE_FGS)
wifi=$(get_wifi_state) (connected=$_wifi_conn, ssid=${_ssid:-none}, exempt=$_ssid_exempt)
bluetooth=$(get_bt_state) (connected=$_bt_conn)
mobile_data=$(get_data_state) (media_playing=$_media)
location=$(get_location_state) (in_use=$_loc_use)
nfc=$(get_nfc_state)
camera=$(get_sensor_state 2)
microphone=$(get_sensor_state 1) (in_use=$_mic_use)
airplane_mode=$(get_airplane_state)
battery_saver=$(get_battery_saver_state) (charging=$_chg, bs_exempt_running=$_bs_ex)
hotspot_active=$_hotspot
foreground_pkg=${_fg:-none}
by_app=wifi:$BY_APP_WIFI,bt:$BY_APP_BT,data:$BY_APP_DATA,loc:$BY_APP_LOCATION,nfc:$BY_APP_NFC,cam:$BY_APP_CAMERA,mic:$BY_APP_MIC,air:$BY_APP_AIRPLANE,bs:$BY_APP_BATTERY_SAVER
EOF
}

# ---------- Interactive config subcommands (for Tasker PF_Settings) ----------
_onoff() {
    if [ "$1" = "1" ]; then
        echo "[ON]"
    else
        echo "[OFF]"
    fi
}

_csv_preview() {
    if [ -z "$1" ]; then
        echo "(empty)"
    else
        echo "$1" | tr ',' '|' | sed 's/|/ | /g'
    fi
}

_sanitize_conf_val() {
    printf '%s' "$1" | tr -d '\r\n"`$;' | tr -d "'"
}

_conf_key_type() {
    case "$1" in
        ENABLED|KEEP_OFF_WHILE_LOCKED|DEBUG_LOG|RESTORE_ONLY_IF_BY_APP|\
        SCREEN_LOCK_IMMEDIATE_COMPAT|APP_FEATURE_EXEMPT_INCLUDE_FGS|\
        WIFI_DISABLE_ON_LOCK|WIFI_ENABLE_ON_UNLOCK|WIFI_ONLY_IF_UNUSED|WIFI_ONLY_IF_NOT_ENABLED|\
        BT_DISABLE_ON_LOCK|BT_ENABLE_ON_UNLOCK|BT_ONLY_IF_UNUSED|BT_ONLY_IF_NOT_ENABLED|\
        DATA_DISABLE_ON_LOCK|DATA_ENABLE_ON_UNLOCK|DATA_ONLY_IF_UNUSED|DATA_ONLY_IF_NOT_ENABLED|\
        LOCATION_DISABLE_ON_LOCK|LOCATION_ENABLE_ON_UNLOCK|LOCATION_ONLY_IF_UNUSED|LOCATION_ONLY_IF_NOT_ENABLED|\
        NFC_DISABLE_ON_LOCK|NFC_ENABLE_ON_UNLOCK|NFC_AUTO_RETRY|NFC_ONLY_IF_NOT_ENABLED|\
        CAMERA_DISABLE_ON_LOCK|CAMERA_ENABLE_ON_UNLOCK|CAMERA_ONLY_IF_NOT_ENABLED|\
        MIC_DISABLE_ON_LOCK|MIC_ENABLE_ON_UNLOCK|MIC_ONLY_IF_UNUSED|MIC_ONLY_IF_NOT_ENABLED|\
        AIRPLANE_ENABLE_ON_LOCK|AIRPLANE_DISABLE_ON_UNLOCK|AIRPLANE_ONLY_IF_BY_APP|\
        BATTERY_SAVER_ENABLE_ON_LOCK|BATTERY_SAVER_DISABLE_ON_UNLOCK|BATTERY_SAVER_ONLY_IF_BY_APP|BATTERY_SAVER_PAUSE_ALL_APPS|BATTERY_SAVER_SKIP_WHEN_CHARGING)
            echo "bool" ;;
        LOCK_DELAY|UNLOCK_DELAY|MAX_LOG_LINES|MAX_REBLOCKS_PER_LOCK)
            echo "int" ;;
        ACTION_MODE)
            echo "action_mode" ;;
        PRIVILEGE_BACKEND)
            echo "backend" ;;
        LOCK_TRIGGER_MODE)
            echo "lock_trigger_mode" ;;
        EXEMPT_APPS|APP_FEATURE_EXEMPTIONS|BATTERY_SAVER_EXEMPT_APPS|BATTERY_SAVER_ALWAYS_WHITELIST_APPS|WIFI_EXEMPT_SSIDS)
            echo "str" ;;
        *)
            echo "invalid" ;;
    esac
}

_get_conf_val() {
    case "$1" in
        ENABLED) echo "$ENABLED" ;;
        PRIVILEGE_BACKEND) echo "$PRIVILEGE_BACKEND" ;;
        ACTION_MODE) echo "$ACTION_MODE" ;;
        LOCK_TRIGGER_MODE) echo "$LOCK_TRIGGER_MODE" ;;
        SCREEN_LOCK_IMMEDIATE_COMPAT) echo "$SCREEN_LOCK_IMMEDIATE_COMPAT" ;;
        KEEP_OFF_WHILE_LOCKED) echo "$KEEP_OFF_WHILE_LOCKED" ;;
        MAX_REBLOCKS_PER_LOCK) echo "$MAX_REBLOCKS_PER_LOCK" ;;
        LOCK_DELAY) echo "$LOCK_DELAY" ;;
        UNLOCK_DELAY) echo "$UNLOCK_DELAY" ;;
        DEBUG_LOG) echo "$DEBUG_LOG" ;;
        MAX_LOG_LINES) echo "$MAX_LOG_LINES" ;;
        RESTORE_ONLY_IF_BY_APP) echo "$RESTORE_ONLY_IF_BY_APP" ;;
        EXEMPT_APPS) echo "$EXEMPT_APPS" ;;
        APP_FEATURE_EXEMPTIONS) echo "$APP_FEATURE_EXEMPTIONS" ;;
        APP_FEATURE_EXEMPT_INCLUDE_FGS) echo "$APP_FEATURE_EXEMPT_INCLUDE_FGS" ;;
        WIFI_EXEMPT_SSIDS) echo "$WIFI_EXEMPT_SSIDS" ;;
        WIFI_DISABLE_ON_LOCK) echo "$WIFI_DISABLE_ON_LOCK" ;;
        WIFI_ENABLE_ON_UNLOCK) echo "$WIFI_ENABLE_ON_UNLOCK" ;;
        WIFI_ONLY_IF_UNUSED) echo "$WIFI_ONLY_IF_UNUSED" ;;
        WIFI_ONLY_IF_NOT_ENABLED) echo "$WIFI_ONLY_IF_NOT_ENABLED" ;;
        BT_DISABLE_ON_LOCK) echo "$BT_DISABLE_ON_LOCK" ;;
        BT_ENABLE_ON_UNLOCK) echo "$BT_ENABLE_ON_UNLOCK" ;;
        BT_ONLY_IF_UNUSED) echo "$BT_ONLY_IF_UNUSED" ;;
        BT_ONLY_IF_NOT_ENABLED) echo "$BT_ONLY_IF_NOT_ENABLED" ;;
        DATA_DISABLE_ON_LOCK) echo "$DATA_DISABLE_ON_LOCK" ;;
        DATA_ENABLE_ON_UNLOCK) echo "$DATA_ENABLE_ON_UNLOCK" ;;
        DATA_ONLY_IF_UNUSED) echo "$DATA_ONLY_IF_UNUSED" ;;
        DATA_ONLY_IF_NOT_ENABLED) echo "$DATA_ONLY_IF_NOT_ENABLED" ;;
        LOCATION_DISABLE_ON_LOCK) echo "$LOCATION_DISABLE_ON_LOCK" ;;
        LOCATION_ENABLE_ON_UNLOCK) echo "$LOCATION_ENABLE_ON_UNLOCK" ;;
        LOCATION_ONLY_IF_UNUSED) echo "$LOCATION_ONLY_IF_UNUSED" ;;
        LOCATION_ONLY_IF_NOT_ENABLED) echo "$LOCATION_ONLY_IF_NOT_ENABLED" ;;
        NFC_DISABLE_ON_LOCK) echo "$NFC_DISABLE_ON_LOCK" ;;
        NFC_ENABLE_ON_UNLOCK) echo "$NFC_ENABLE_ON_UNLOCK" ;;
        NFC_AUTO_RETRY) echo "$NFC_AUTO_RETRY" ;;
        NFC_ONLY_IF_NOT_ENABLED) echo "$NFC_ONLY_IF_NOT_ENABLED" ;;
        CAMERA_DISABLE_ON_LOCK) echo "$CAMERA_DISABLE_ON_LOCK" ;;
        CAMERA_ENABLE_ON_UNLOCK) echo "$CAMERA_ENABLE_ON_UNLOCK" ;;
        CAMERA_ONLY_IF_NOT_ENABLED) echo "$CAMERA_ONLY_IF_NOT_ENABLED" ;;
        MIC_DISABLE_ON_LOCK) echo "$MIC_DISABLE_ON_LOCK" ;;
        MIC_ENABLE_ON_UNLOCK) echo "$MIC_ENABLE_ON_UNLOCK" ;;
        MIC_ONLY_IF_UNUSED) echo "$MIC_ONLY_IF_UNUSED" ;;
        MIC_ONLY_IF_NOT_ENABLED) echo "$MIC_ONLY_IF_NOT_ENABLED" ;;
        AIRPLANE_ENABLE_ON_LOCK) echo "$AIRPLANE_ENABLE_ON_LOCK" ;;
        AIRPLANE_DISABLE_ON_UNLOCK) echo "$AIRPLANE_DISABLE_ON_UNLOCK" ;;
        AIRPLANE_ONLY_IF_BY_APP) echo "$AIRPLANE_ONLY_IF_BY_APP" ;;
        BATTERY_SAVER_ENABLE_ON_LOCK) echo "$BATTERY_SAVER_ENABLE_ON_LOCK" ;;
        BATTERY_SAVER_DISABLE_ON_UNLOCK) echo "$BATTERY_SAVER_DISABLE_ON_UNLOCK" ;;
        BATTERY_SAVER_ONLY_IF_BY_APP) echo "$BATTERY_SAVER_ONLY_IF_BY_APP" ;;
        BATTERY_SAVER_EXEMPT_APPS) echo "$BATTERY_SAVER_EXEMPT_APPS" ;;
        BATTERY_SAVER_ALWAYS_WHITELIST_APPS) echo "$BATTERY_SAVER_ALWAYS_WHITELIST_APPS" ;;
        BATTERY_SAVER_PAUSE_ALL_APPS) echo "$BATTERY_SAVER_PAUSE_ALL_APPS" ;;
        BATTERY_SAVER_SKIP_WHEN_CHARGING) echo "$BATTERY_SAVER_SKIP_WHEN_CHARGING" ;;
        *) echo "" ;;
    esac
}

_write_conf_kv() {
    _wk="$1"
    _wv=$(_sanitize_conf_val "${2:-}")
    _wt=$(_conf_key_type "$_wk")
    case "$_wt" in
        invalid)
            echo "ERR|invalid key: $_wk" >&2
            return 2
            ;;
        bool)
            if [ "$_wv" != "0" ] && [ "$_wv" != "1" ]; then
                echo "ERR|$_wk expects 0 or 1" >&2
                return 2
            fi
            _line_out="${_wk}=${_wv}"
            ;;
        int)
            case "$_wv" in
                ''|*[!0-9]*)
                    echo "ERR|$_wk expects a non-negative integer" >&2
                    return 2
                    ;;
            esac
            _line_out="${_wk}=${_wv}"
            ;;
        action_mode)
            if [ "$_wv" != "native" ] && [ "$_wv" != "shell" ]; then
                echo "ERR|ACTION_MODE expects native or shell" >&2
                return 2
            fi
            _line_out="${_wk}=\"${_wv}\""
            ;;
        backend)
            case "$_wv" in
                auto|root|shizuku|direct) : ;;
                *)
                    echo "ERR|PRIVILEGE_BACKEND expects auto|root|shizuku|direct" >&2
                    return 2
                    ;;
            esac
            _line_out="${_wk}=\"${_wv}\""
            ;;
        lock_trigger_mode)
            case "$_wv" in
                auto|screen_off|keyguard) : ;;
                *)
                    echo "ERR|LOCK_TRIGGER_MODE expects auto|screen_off|keyguard" >&2
                    return 2
                    ;;
            esac
            _line_out="${_wk}=\"${_wv}\""
            ;;
        str)
            _line_out="${_wk}=\"${_wv}\""
            ;;
    esac

    ensure_parent_dir "$PF_CONF"
    [ -f "$PF_CONF" ] || : > "$PF_CONF"
    _tmp="${PF_CONF}.tmp.$$"
    _found=0
    : > "$_tmp"
    while IFS= read -r _raw || [ -n "$_raw" ]; do
        _clean=$(printf '%s' "$_raw" | tr -d '\r')
        case "$_clean" in
            "${_wk}="*)
                printf '%s\n' "$_line_out" >> "$_tmp"
                _found=1
                ;;
            *)
                printf '%s\n' "$_clean" >> "$_tmp"
                ;;
        esac
    done < "$PF_CONF"
    if [ "$_found" = "0" ]; then
        printf '%s\n' "$_line_out" >> "$_tmp"
    fi
    mv -f "$_tmp" "$PF_CONF"
    _assign_kv "conf" "$_wk" "$_wv"
    log_msg "INFO" "config updated: $_line_out"
    return 0
}

cmd_config_menu() {
    _grp="${1:-root}"
    case "$_grp" in
        ''|root)
            printf '%s\n' "★ 总开关 ENABLED: $(_onoff "$ENABLED") (点击立即切换),★ 图形化管理豁免应用 (选App+选保护项),★ 导出应用豁免配置 (Export Rules),★ 导入应用豁免配置 (Import Rules),★ 查看当前状态 (Status),★ 运行自检 (Doctor),[总开关] Global & Mode,[省电/暂停应用] Battery Saver,[应用豁免] Exemptions,[Wi-Fi] Wi-Fi,[蓝牙] Bluetooth,[移动数据] Mobile Data,[定位] Location,[NFC] NFC,[相机与麦克风] Camera & Mic,[飞行模式] Airplane Mode,[Tasker运行项] Root & LockDelay"
            ;;
        *Global*)
            printf '%s\n' \
                "ENABLED: $(_onoff "$ENABLED") 全局总开关,ACTION_MODE: [$ACTION_MODE] 原生优先或Shell,PRIVILEGE_BACKEND: [$PRIVILEGE_BACKEND] 特权后端,LOCK_TRIGGER_MODE: [$LOCK_TRIGGER_MODE] 锁屏判定模式,SCREEN_LOCK_IMMEDIATE_COMPAT: $(_onoff "$SCREEN_LOCK_IMMEDIATE_COMPAT") 兼容立即锁屏/无锁屏,RESTORE_ONLY_IF_BY_APP: $(_onoff "$RESTORE_ONLY_IF_BY_APP") 仅恢复本工具改动项,KEEP_OFF_WHILE_LOCKED: $(_onoff "$KEEP_OFF_WHILE_LOCKED") 锁屏保持关闭,MAX_REBLOCKS_PER_LOCK: [$MAX_REBLOCKS_PER_LOCK] 单次锁屏重关上限,LOCK_DELAY: [${LOCK_DELAY}s] 锁屏延迟,UNLOCK_DELAY: [${UNLOCK_DELAY}s] 解锁延迟,DEBUG_LOG: $(_onoff "$DEBUG_LOG") 调试日志,MAX_LOG_LINES: [$MAX_LOG_LINES] 日志最大行数,<< 返回上级"
            ;;
        *"Battery Saver"*)
            printf '%s\n' \
                "BATTERY_SAVER_ENABLE_ON_LOCK: $(_onoff "$BATTERY_SAVER_ENABLE_ON_LOCK") 锁屏开省电/暂停应用,BATTERY_SAVER_DISABLE_ON_UNLOCK: $(_onoff "$BATTERY_SAVER_DISABLE_ON_UNLOCK") 解锁关省电,BATTERY_SAVER_ONLY_IF_BY_APP: $(_onoff "$BATTERY_SAVER_ONLY_IF_BY_APP") 仅关闭本工具开启的省电,BATTERY_SAVER_PAUSE_ALL_APPS: $(_onoff "$BATTERY_SAVER_PAUSE_ALL_APPS") 省电时暂停全部非白名单应用,BATTERY_SAVER_SKIP_WHEN_CHARGING: $(_onoff "$BATTERY_SAVER_SKIP_WHEN_CHARGING") 充电时跳过省电模式,BATTERY_SAVER_ALWAYS_WHITELIST_APPS: $(_csv_preview "$BATTERY_SAVER_ALWAYS_WHITELIST_APPS") 始终豁免省电的白名单应用,BATTERY_SAVER_EXEMPT_APPS: $(_csv_preview "$BATTERY_SAVER_EXEMPT_APPS") 运行时跳过省电的应用,<< 返回上级"
            ;;
        *Exemptions*)
            printf '%s\n' \
                "EXEMPT_APPS: $(_csv_preview "$EXEMPT_APPS") 前台跳过全部锁屏动作,APP_FEATURE_EXEMPTIONS: $(_csv_preview "$APP_FEATURE_EXEMPTIONS") 按应用豁免单项(包名:项1+项2),APP_FEATURE_EXEMPT_INCLUDE_FGS: $(_onoff "$APP_FEATURE_EXEMPT_INCLUDE_FGS") 按应用豁免包含前台服务,BATTERY_SAVER_EXEMPT_APPS: $(_csv_preview "$BATTERY_SAVER_EXEMPT_APPS") 运行时跳过省电的应用,WIFI_EXEMPT_SSIDS: $(_csv_preview "$WIFI_EXEMPT_SSIDS") 豁免的Wi-Fi名称,<< 返回上级"
            ;;
        *Wi-Fi*)
            printf '%s\n' \
                "WIFI_DISABLE_ON_LOCK: $(_onoff "$WIFI_DISABLE_ON_LOCK") 锁屏关闭,WIFI_ENABLE_ON_UNLOCK: $(_onoff "$WIFI_ENABLE_ON_UNLOCK") 解锁开启,WIFI_ONLY_IF_UNUSED: $(_onoff "$WIFI_ONLY_IF_UNUSED") 仅未连接时关闭,WIFI_ONLY_IF_NOT_ENABLED: $(_onoff "$WIFI_ONLY_IF_NOT_ENABLED") 仅未开启时恢复,WIFI_EXEMPT_SSIDS: $(_csv_preview "$WIFI_EXEMPT_SSIDS") 豁免的Wi-Fi名称,<< 返回上级"
            ;;
        *Bluetooth*)
            printf '%s\n' \
                "BT_DISABLE_ON_LOCK: $(_onoff "$BT_DISABLE_ON_LOCK") 锁屏关闭,BT_ENABLE_ON_UNLOCK: $(_onoff "$BT_ENABLE_ON_UNLOCK") 解锁开启,BT_ONLY_IF_UNUSED: $(_onoff "$BT_ONLY_IF_UNUSED") 仅未连接时关闭,BT_ONLY_IF_NOT_ENABLED: $(_onoff "$BT_ONLY_IF_NOT_ENABLED") 仅未开启时恢复,<< 返回上级"
            ;;
        *"Mobile Data"*)
            printf '%s\n' \
                "DATA_DISABLE_ON_LOCK: $(_onoff "$DATA_DISABLE_ON_LOCK") 锁屏关闭,DATA_ENABLE_ON_UNLOCK: $(_onoff "$DATA_ENABLE_ON_UNLOCK") 解锁开启,DATA_ONLY_IF_UNUSED: $(_onoff "$DATA_ONLY_IF_UNUSED") 仅无媒体播放时关闭,DATA_ONLY_IF_NOT_ENABLED: $(_onoff "$DATA_ONLY_IF_NOT_ENABLED") 仅未开启时恢复,<< 返回上级"
            ;;
        *Location*)
            printf '%s\n' \
                "LOCATION_DISABLE_ON_LOCK: $(_onoff "$LOCATION_DISABLE_ON_LOCK") 锁屏关闭,LOCATION_ENABLE_ON_UNLOCK: $(_onoff "$LOCATION_ENABLE_ON_UNLOCK") 解锁开启,LOCATION_ONLY_IF_UNUSED: $(_onoff "$LOCATION_ONLY_IF_UNUSED") 仅未使用时关闭,LOCATION_ONLY_IF_NOT_ENABLED: $(_onoff "$LOCATION_ONLY_IF_NOT_ENABLED") 仅未开启时恢复,<< 返回上级"
            ;;
        *NFC*)
            printf '%s\n' \
                "NFC_DISABLE_ON_LOCK: $(_onoff "$NFC_DISABLE_ON_LOCK") 锁屏关闭,NFC_ENABLE_ON_UNLOCK: $(_onoff "$NFC_ENABLE_ON_UNLOCK") 解锁开启,NFC_AUTO_RETRY: $(_onoff "$NFC_AUTO_RETRY") 关闭后自动重试,NFC_ONLY_IF_NOT_ENABLED: $(_onoff "$NFC_ONLY_IF_NOT_ENABLED") 仅未开启时恢复,<< 返回上级"
            ;;
        *Camera*)
            printf '%s\n' \
                "CAMERA_DISABLE_ON_LOCK: $(_onoff "$CAMERA_DISABLE_ON_LOCK") 锁屏关闭相机,CAMERA_ENABLE_ON_UNLOCK: $(_onoff "$CAMERA_ENABLE_ON_UNLOCK") 解锁开启相机,CAMERA_ONLY_IF_NOT_ENABLED: $(_onoff "$CAMERA_ONLY_IF_NOT_ENABLED") 仅未开启时恢复相机,MIC_DISABLE_ON_LOCK: $(_onoff "$MIC_DISABLE_ON_LOCK") 锁屏关闭麦克风,MIC_ENABLE_ON_UNLOCK: $(_onoff "$MIC_ENABLE_ON_UNLOCK") 解锁开启麦克风,MIC_ONLY_IF_UNUSED: $(_onoff "$MIC_ONLY_IF_UNUSED") 仅无录音通话时关麦,MIC_ONLY_IF_NOT_ENABLED: $(_onoff "$MIC_ONLY_IF_NOT_ENABLED") 仅未开启时恢复麦克风,<< 返回上级"
            ;;
        *Airplane*)
            printf '%s\n' \
                "AIRPLANE_ENABLE_ON_LOCK: $(_onoff "$AIRPLANE_ENABLE_ON_LOCK") 锁屏开启飞行模式,AIRPLANE_DISABLE_ON_UNLOCK: $(_onoff "$AIRPLANE_DISABLE_ON_UNLOCK") 解锁关闭飞行模式,AIRPLANE_ONLY_IF_BY_APP: $(_onoff "$AIRPLANE_ONLY_IF_BY_APP") 仅关闭本工具开启项,<< 返回上级"
            ;;
        *)
            echo "ERR|unknown menu group: $_grp" >&2
            return 2
            ;;
    esac
}

cmd_config_action() {
    _ak="${1:-}"
    _at=$(_conf_key_type "$_ak")
    _cur=$(_get_conf_val "$_ak")
    case "$_at" in
        invalid)
            echo "ERR|invalid key: $_ak" >&2
            return 2
            ;;
        bool)
            if [ "$_cur" = "1" ]; then _new="0"; else _new="1"; fi
            _write_conf_kv "$_ak" "$_new" || return $?
            echo "TOGGLED|${_ak}=${_new}"
            ;;
        action_mode)
            if [ "$_cur" = "native" ]; then _new="shell"; else _new="native"; fi
            _write_conf_kv "$_ak" "$_new" || return $?
            echo "TOGGLED|ACTION_MODE=${_new}"
            ;;
        backend)
            case "$_cur" in
                auto) _new="root" ;;
                root) _new="shizuku" ;;
                shizuku) _new="direct" ;;
                *) _new="auto" ;;
            esac
            _write_conf_kv "$_ak" "$_new" || return $?
            echo "TOGGLED|PRIVILEGE_BACKEND=${_new}"
            ;;
        lock_trigger_mode)
            case "$_cur" in
                auto) _new="screen_off" ;;
                screen_off) _new="keyguard" ;;
                *) _new="auto" ;;
            esac
            _write_conf_kv "$_ak" "$_new" || return $?
            echo "TOGGLED|LOCK_TRIGGER_MODE=${_new}"
            ;;
        int|str)
            echo "PROMPT|${_cur}"
            ;;
    esac
}

cmd_config_set() {
    _sk="${1:-}"
    [ $# -gt 0 ] && shift
    _sv="${1:-}"
    _write_conf_kv "$_sk" "$_sv" || return $?
    echo "SAVED|${_sk}=$(_sanitize_conf_val "$_sv")"
}

cmd_config_app_list() {
    _curated="Sleep as Android [com.urbandroid.sleep],Spotify [com.spotify.music],世界迷雾 [com.ollix.fogofworld],Garmin Connect [com.garmin.android.apps.connectmobile],电话 [com.google.android.dialer],Cube ACR [com.catalinagroup.callrecorder],Cube ACR Helper [com.catalinagroup.callrecorder.helper],Pixel Recorder [com.google.android.apps.recorder]"
    _extra=$(
        {
            pm list packages -3 --user 0 2>/dev/null
            if [ -d /sdcard/Android/data ]; then
                for _d in /sdcard/Android/data/*; do
                    [ -d "$_d" ] && printf '%s\n' "${_d##*/}"
                done
            fi
        } | awk '
            BEGIN {
                skip["com.urbandroid.sleep"]=1
                skip["com.spotify.music"]=1
                skip["com.ollix.fogofworld"]=1
                skip["com.garmin.android.apps.connectmobile"]=1
                skip["com.google.android.dialer"]=1
                skip["com.catalinagroup.callrecorder"]=1
                skip["com.catalinagroup.callrecorder.helper"]=1
                skip["com.google.android.apps.recorder"]=1
                out=""
            }
            {
                sub(/^package:/, "", $0)
                gsub(/[\r\t ]/, "", $0)
                p=$0
                if (p == "" || index(p, ".") == 0 || (p in skip) || (p in seen)) next
                seen[p]=1
                out = (out == "") ? (p " [" p "]") : (out "," p " [" p "]")
            }
            END { print out }
        '
    )
    if [ -n "$_extra" ]; then
        echo "${_curated},${_extra}"
    else
        echo "$_curated"
    fi
}

cmd_config_exempt_list() {
    if [ -z "$APP_FEATURE_EXEMPTIONS" ]; then
        echo "(暂无规则),<< 返回"
    else
        echo "${APP_FEATURE_EXEMPTIONS},<< 返回"
    fi
}

cmd_config_exempt_add() {
    _app_raw=$(_sanitize_conf_val "${1:-}")
    _scope_raw=$(_sanitize_conf_val "${2:-}")
    _feats_raw=$(_sanitize_conf_val "${3:-}")
    case "$_app_raw" in
        *\[*\]*)
            _pkg=$(printf '%s' "$_app_raw" | sed -nE 's/.*\[([^]]+)\].*/\1/p')
            ;;
        *)
            _pkg="$_app_raw"
            ;;
    esac
    _pkg=$(printf '%s' "$_pkg" | tr -d ' \t\r\n')
    if [ -z "$_pkg" ]; then
        echo "ERR|empty package" >&2
        return 2
    fi
    case "$_scope_raw" in
        *fg*) _sc="fg" ;;
        *) _sc="run" ;;
    esac
    _fplus=""
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _fi in $_feats_raw; do
        _fi="${_fi#"${_fi%%[![:space:]]*}"}"
        _tok="${_fi%% *}"
        _nt=$(_normalize_feature_name "$_tok")
        [ -z "$_nt" ] && continue
        case "+${_fplus}+" in
            *"+${_nt}+"*) continue ;;
        esac
        if [ -z "$_fplus" ]; then
            _fplus="$_nt"
        else
            _fplus="${_fplus}+${_nt}"
        fi
    done
    IFS="$_old_ifs"
    set +f
    if [ -z "$_fplus" ]; then
        echo "ERR|no valid features selected" >&2
        return 2
    fi
    _new_rule="${_pkg}@${_sc}:${_fplus}"
    _new_list=""
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _ex in $APP_FEATURE_EXEMPTIONS; do
        _ex="${_ex#"${_ex%%[![:space:]]*}"}"
        _ex="${_ex%"${_ex##*[![:space:]]}"}"
        [ -z "$_ex" ] && continue
        case "$_ex" in
            "${_pkg}@${_sc}:"*) continue ;;
        esac
        if [ -z "$_new_list" ]; then
            _new_list="$_ex"
        else
            _new_list="${_new_list},${_ex}"
        fi
    done
    IFS="$_old_ifs"
    set +f
    if [ -z "$_new_list" ]; then
        _new_list="$_new_rule"
    else
        _new_list="${_new_list},${_new_rule}"
    fi
    _write_conf_kv "APP_FEATURE_EXEMPTIONS" "$_new_list" || return $?
    echo "SAVED|$_new_rule"
}

cmd_config_exempt_del() {
    _del=$(_sanitize_conf_val "${1:-}")
    _new_list=""
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _ex in $APP_FEATURE_EXEMPTIONS; do
        _ex="${_ex#"${_ex%%[![:space:]]*}"}"
        _ex="${_ex%"${_ex##*[![:space:]]}"}"
        [ -z "$_ex" ] && continue
        [ "$_ex" = "$_del" ] && continue
        if [ -z "$_new_list" ]; then
            _new_list="$_ex"
        else
            _new_list="${_new_list},${_ex}"
        fi
    done
    IFS="$_old_ifs"
    set +f
    _write_conf_kv "APP_FEATURE_EXEMPTIONS" "$_new_list" || return $?
    echo "DELETED|$_del"
}

_merge_csv_simple() {
    _m_base="$1"
    _m_add="$2"
    _m_out="$_m_base"
    _m_old_ifs="$IFS"
    set -f
    IFS=','
    for _m_item in $_m_add; do
        _m_item="${_m_item#"${_m_item%%[![:space:]]*}"}"
        _m_item="${_m_item%"${_m_item##*[![:space:]]}"}"
        [ -z "$_m_item" ] && continue
        if [ -z "$_m_out" ]; then
            _m_out="$_m_item"
        else
            IFS="$_m_old_ifs"
            if ! csv_contains "$_m_out" "$_m_item"; then
                _m_out="${_m_out},${_m_item}"
            fi
            IFS=','
        fi
    done
    IFS="$_m_old_ifs"
    set +f
    echo "$_m_out"
}

_merge_feature_exemptions() {
    _base="$1"
    _add="$2"
    _out=""
    # Build prefix list from _add (each pkg@scope overrides matching entry in _base)
    _override_keys=""
    _old_ifs="$IFS"
    set -f
    IFS=','
    for _r in $_add; do
        _r="${_r#"${_r%%[![:space:]]*}"}"
        _r="${_r%"${_r##*[![:space:]]}"}"
        [ -z "$_r" ] && continue
        _rk="${_r%%:*}"
        if [ -z "$_override_keys" ]; then
            _override_keys="$_rk"
        else
            _override_keys="${_override_keys},${_rk}"
        fi
    done
    for _r in $_base; do
        _r="${_r#"${_r%%[![:space:]]*}"}"
        _r="${_r%"${_r##*[![:space:]]}"}"
        [ -z "$_r" ] && continue
        _rk="${_r%%:*}"
        if [ -n "$_override_keys" ] && csv_contains "$_override_keys" "$_rk"; then
            continue
        fi
        if [ -z "$_out" ]; then
            _out="$_r"
        else
            _out="${_out},${_r}"
        fi
    done
    for _r in $_add; do
        _r="${_r#"${_r%%[![:space:]]*}"}"
        _r="${_r%"${_r##*[![:space:]]}"}"
        [ -z "$_r" ] && continue
        if [ -z "$_out" ]; then
            _out="$_r"
        else
            _out="${_out},${_r}"
        fi
    done
    IFS="$_old_ifs"
    set +f
    echo "$_out"
}

cmd_export_rules() {
    _dest="${1:-$PF_RULES_FILE}"
    [ -z "$_dest" ] && _dest="$PF_RULES_FILE"
    ensure_parent_dir "$_dest"
    _tmp="${_dest}.tmp.$$"
    {
        echo "# PrivacyFlip4Tasker portable app/SSID rules (POSIX sh compatible)"
        echo "# Import with: sh privacyflip.sh import-rules \"$_dest\" [merge|replace]"
        printf 'EXEMPT_APPS="%s"\n' "$(_sanitize_conf_val "$EXEMPT_APPS")"
        printf 'WIFI_EXEMPT_SSIDS="%s"\n' "$(_sanitize_conf_val "$WIFI_EXEMPT_SSIDS")"
        printf 'APP_FEATURE_EXEMPTIONS="%s"\n' "$(_sanitize_conf_val "$APP_FEATURE_EXEMPTIONS")"
        printf 'APP_FEATURE_EXEMPT_INCLUDE_FGS=%s\n' "$APP_FEATURE_EXEMPT_INCLUDE_FGS"
        printf 'BATTERY_SAVER_EXEMPT_APPS="%s"\n' "$(_sanitize_conf_val "$BATTERY_SAVER_EXEMPT_APPS")"
        printf 'BATTERY_SAVER_ALWAYS_WHITELIST_APPS="%s"\n' "$(_sanitize_conf_val "$BATTERY_SAVER_ALWAYS_WHITELIST_APPS")"
    } > "$_tmp" || { rm -f "$_tmp" 2>/dev/null; echo "ERR|cannot write $_dest" >&2; return 1; }
    mv -f "$_tmp" "$_dest"
    log_msg "INFO" "exported app rules to $_dest"
    echo "EXPORTED|$_dest"
}

cmd_import_rules() {
    _src="${1:-$PF_RULES_FILE}"
    _mode="${2:-merge}"
    case "$_mode" in
        merge|replace) : ;;
        *) echo "ERR|mode must be merge or replace" >&2; return 2 ;;
    esac
    if [ -z "$_src" ] || [ ! -r "$_src" ]; then
        echo "ERR|rules file not readable: $_src" >&2
        return 1
    fi
    _count=0
    while IFS= read -r _raw || [ -n "$_raw" ]; do
        _line=$(printf '%s' "$_raw" | tr -d '\r')
        _line="${_line#"${_line%%[![:space:]]*}"}"
        case "$_line" in
            ''|'#'*) continue ;;
            *=*)
                _k="${_line%%=*}"
                _v="${_line#*=}"
                _k="${_k%"${_k##*[![:space:]]}"}"
                _v=$(_strip_quotes "$_v")
                _v=$(_sanitize_conf_val "$_v")
                ;;
            *) continue ;;
        esac
        case "$_k" in
            EXEMPT_APPS|WIFI_EXEMPT_SSIDS|BATTERY_SAVER_EXEMPT_APPS|BATTERY_SAVER_ALWAYS_WHITELIST_APPS)
                if [ "$_mode" = "merge" ]; then
                    _cur_v=$(_get_conf_val "$_k")
                    _v=$(_merge_csv_simple "$_cur_v" "$_v")
                fi
                _write_conf_kv "$_k" "$_v" || return $?
                _count=$((_count + 1))
                ;;
            APP_FEATURE_EXEMPTIONS)
                if [ "$_mode" = "merge" ]; then
                    _cur_v=$(_get_conf_val "$_k")
                    _v=$(_merge_feature_exemptions "$_cur_v" "$_v")
                fi
                _write_conf_kv "$_k" "$_v" || return $?
                _count=$((_count + 1))
                ;;
            APP_FEATURE_EXEMPT_INCLUDE_FGS)
                _write_conf_kv "$_k" "$_v" || return $?
                _count=$((_count + 1))
                ;;
            *)
                # Ignore non-rule keys for safety (e.g. ENABLED, ACTION_MODE)
                continue
                ;;
        esac
    done < "$_src"
    log_msg "INFO" "imported app rules from $_src (mode=$_mode keys=$_count)"
    echo "IMPORTED|mode=$_mode|keys=$_count|file=$_src"
}

# ---------- Main ----------
_cmd="${1:-status}"
[ $# -gt 0 ] && shift

load_config
validate_config

case "$_cmd" in
    config-menu) cmd_config_menu "${1:-root}"; exit $? ;;
    config-action) cmd_config_action "${1:-}"; exit $? ;;
    config-set) cmd_config_set "${1:-}" "${2:-}"; exit $? ;;
    config-app-list) cmd_config_app_list; exit $? ;;
    config-exempt-list) cmd_config_exempt_list; exit $? ;;
    config-exempt-add) cmd_config_exempt_add "${1:-}" "${2:-}" "${3:-}"; exit $? ;;
    config-exempt-del) cmd_config_exempt_del "${1:-}"; exit $? ;;
    export-rules) cmd_export_rules "${1:-}"; exit $? ;;
    import-rules) cmd_import_rules "${1:-}" "${2:-merge}"; exit $? ;;
esac

init_cache_dir || true
load_state

while [ $# -gt 0 ]; do
    case "$1" in
        --gen)
            PF_ENV_GEN="${2:-}"
            shift 2 2>/dev/null || shift
            ;;
        --locked)
            PF_ENV_LOCKED="1"
            shift
            ;;
        *)
            shift
            ;;
    esac
done
_LOCK_GEN="$PF_ENV_GEN"

case "$_cmd" in
    lock-sensors) cmd_lock_sensors ;;
    lock) cmd_lock ;;
    plan-lock) cmd_plan_lock ;;
    commit-lock) cmd_commit_lock ;;
    unlock) cmd_unlock 0 ;;
    plan-unlock) cmd_plan_unlock ;;
    commit-unlock) cmd_commit_unlock ;;
    reblock) cmd_reblock ;;
    plan-reblock) cmd_plan_reblock ;;
    commit-reblock) cmd_commit_reblock ;;
    toggle) cmd_toggle ;;
    tile-state) cmd_tile_state ;;
    status) cmd_status ;;
    doctor) cmd_doctor ;;
    check-privilege) cmd_check_privilege ;;
    *)
        echo "Usage: $0 {lock-sensors|lock|plan-lock|commit-lock|unlock|plan-unlock|commit-unlock|reblock|plan-reblock|commit-reblock|toggle|tile-state|status|doctor|check-privilege|config-menu|config-action|config-set} [--gen <N>] [--locked]" >&2
        exit 2
        ;;
esac
