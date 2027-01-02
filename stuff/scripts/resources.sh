#!/usr/bin/env bash
# =============================================================================
# Resource XML generators
# =============================================================================
# Writes the overlay resources from config.env, split into standard AOSP
# resource files in each values/ folder:
#
#   src/framework/res/values/arrays.xml     string-array / integer-array / array
#   src/framework/res/values/bools.xml
#   src/framework/res/values/dimens.xml     <dimen> and float <item type="dimen">
#   src/framework/res/values/integers.xml
#   src/framework/res/values/strings.xml
#   src/framework/res/values-land/dimens.xml (status bar, landscape)
#   src/systemui/res/values/bools.xml, colors.xml, dimens.xml, drawables.xml
#   src/systemui/res/values-<density>-v4/drawables.xml
#
# Entries inside each file are sorted by resource name. These files are build
# output and are rewritten on every build. Values the user wants to keep are
# written in that overlay's values/custom.xml, which the build never rewrites.
#
# Sourced by stuff/scripts/build.sh (common.sh loaded, config.env already sourced).
#
# Only resources that exist in AOSP (Android 13 through 16) are emitted.
# A resource name that the target does not have is a silent no-op at runtime,
# so build.sh audits the generated names against framework-res.apk afterwards.
# =============================================================================

# bc is not installed by default on Windows or in minimal Termux — use awk.
div255() {
    awk -v n="$1" 'BEGIN { printf "%.8f", n / 255 }'
}

# ---------------------------------------------------------------------------
# Validation helpers
# ---------------------------------------------------------------------------
is_uint() {
    [[ "$1" =~ ^[0-9]+$ ]]
}

is_number() {
    [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

# xml_escape <text>  -> prints text safe for an XML string value.
xml_escape() {
    printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'
}

# normalize_size <value>  -> sets SIZE_VALUE and SIZE_UNIT (px or dp).
# Accepts "200", "200px", "24dp"; rejects everything else.
normalize_size() {
    local raw="$1" num unit
    raw=$(printf '%s' "$raw" | tr -d '[:space:]')
    if [[ "$raw" =~ ^([0-9]+([.][0-9]+)?)(px|dp)?$ ]]; then
        num="${BASH_REMATCH[1]}"
        unit="${BASH_REMATCH[3]:-px}"
        SIZE_VALUE="$num"
        SIZE_UNIT="$unit"
        return 0
    fi
    return 1
}

size_xml() {
    printf '%s%s' "$SIZE_VALUE" "$SIZE_UNIT"
}

# addon_choice <id>  -> the value saved in src/module/addons.conf, empty if the
# addon was never chosen. The file is the Addons tab's output; addons.sh reads
# the same ids for the Settings ones at boot, while the overlay addons are
# resources and only exist once the build emits them below.
addon_choice() {
    local conf="${MODULE_DIR}/addons.conf"
    [ -f "$conf" ] || return 0
    awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { printf "%s", v }' \
        "$conf" 2>/dev/null
}

# list_ints <space-separated>  -> true when every entry is an integer.
list_ints() {
    local v
    for v in $1; do
        is_uint "$v" || return 1
    done
    return 0
}

list_numbers() {
    local v
    for v in $1; do
        is_number "$v" || return 1
    done
    return 0
}

list_count() {
    local n=0 v
    for v in $1; do
        n=$((n + 1))
    done
    printf '%s' "$n"
}

# list_nondecreasing <space-separated numbers>
list_nondecreasing() {
    local prev="" v
    for v in $1; do
        if [ -n "$prev" ]; then
            awk -v a="$prev" -v b="$v" 'BEGIN { exit !(b >= a) }' || return 1
        fi
        prev="$v"
    done
    return 0
}

# emit_items <indent> <space-separated values>  -> writes <item> lines.
emit_items() {
    local indent="$1" values="$2" v
    for v in $values; do
        printf '%s<item>%s</item>\n' "$indent" "$v"
    done
}

# ---------------------------------------------------------------------------
# Per-type XML staging
# ---------------------------------------------------------------------------
# Each resource is collected into a TSV line per type: name<TAB>block, with the
# newlines of a multi-line block replaced by the ASCII unit separator. At the
# end gen_write sorts the lines by name (the name is first, tab-separated) and
# writes one standard XML file per resource type. Files with no entries are
# removed, so a value that was turned off in config.env does not leave a stale
# override behind.
GEN_TMP=""

gen_begin() {
    GEN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/treble-res.XXXXXX")" || {
        err "Could not create a temporary directory for the resource XML"
        exit 1
    }
}

gen_cleanup() {
    [ -n "$GEN_TMP" ] && rm -rf "$GEN_TMP" 2>/dev/null
    GEN_TMP=""
}

# gen_add <type> <resource-name>  — reads the XML block from stdin.
gen_add() {
    local type="$1" name="$2" block
    block="$(cat)"
    [ -n "$block" ] || return 0
    {
        printf '%s\t' "$name"
        printf '%s\n' "$block" | awk 'BEGIN { ORS="" } NR > 1 { printf "%c", 31 } { printf "%s", $0 }'
        printf '\n'
    } >> "$GEN_TMP/$type.tsv"
}

gen_bool() {
    gen_add bools "$1" <<GENEOF
    <bool name="$1">$2</bool>
GENEOF
}

gen_dimen() {
    gen_add dimens "$1" <<GENEOF
    <dimen name="$1">$2</dimen>
GENEOF
}

gen_integer() {
    gen_add integers "$1" <<GENEOF
    <integer name="$1">$2</integer>
GENEOF
}

gen_string() { # <name> <escaped-text> [attributes]
    local name="$1" text="$2" attrs="${3:-}"
    if [ -n "$attrs" ]; then
        gen_add strings "$name" <<GENEOF
    <string name="${name}" ${attrs}>${text}</string>
GENEOF
    else
        gen_add strings "$name" <<GENEOF
    <string name="${name}">${text}</string>
GENEOF
    fi
}

# gen_write <type> <dir> <file>  — sorted entries, or remove <dir>/<file>.
gen_write() {
    local type="$1" dir="$2" file="$3"
    local src="$GEN_TMP/$type.tsv" out="$dir/$file"
    if [ ! -s "$src" ]; then
        rm -f "$out"
        return 0
    fi
    mkdir -p "$dir" || return 1
    {
        printf '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
        LC_ALL=C sort "$src" | awk '
            BEGIN { US = sprintf("%c", 31) }
            {
                line = $0
                sub(/^[^\t]*\t/, "", line)
                n = split(line, parts, US)
                for (i = 1; i <= n; i++) print parts[i]
            }'
        printf '</resources>\n'
    } > "$out"
}

# ensure_custom_xml <res-dir> <template>
# The user's persistent file. It is created once from the bundled template and
# is never overwritten by the build, so custom lines survive every rebuild.
ensure_custom_xml() {
    local dst="$1/values/custom.xml" tpl="$2"
    mkdir -p "$1/values"
    [ -f "$dst" ] && return 0
    if [ -n "$tpl" ] && [ -f "$tpl" ]; then
        cp "$tpl" "$dst"
        return 0
    fi
    cat > "$dst" << 'CUSTOMEOF'
<?xml version="1.0" encoding="utf-8"?>
<!-- This file is for adding custom values to the overlay package. Persists the build outputs. -->
<resources>
</resources>
CUSTOMEOF
}

# emit_brightness_key <config var> <resource name> [<float resource>]
# Appends the integer and (when AOSP has one) the matching 0.0-1.0 float dimen.
emit_brightness_key() {
    local var="$1" res="$2" floatres="${3:-}" val="${!1}"
    [ -n "$val" ] || return 0
    [[ "$val" == *"<"* ]] && return 0
    if ! is_uint "$val" || [ "$val" -gt 255 ]; then
        warn "${var} must be an integer 0-255 — skipped"
        return 0
    fi
    gen_integer "$res" "$val"
    if [ -n "$floatres" ]; then
        gen_add dimens "$floatres" <<GENEOF
    <item name="${floatres}" format="float" type="dimen">$(div255 "$val")</item>
GENEOF
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Framework resource auto-generator
# ---------------------------------------------------------------------------
generate_resource_xml() {
    mkdir -p "${RES_DIR}/values" "${RES_DIR}/values-land"
    gen_begin

    # ── Universal defaults ────────────────────────────────────────────────
    # These were the hand-written values in values/bools.xml and
    # values/config.xml before the per-type files became build output. They are
    # emitted for every build so the overlay behaves exactly as it did before.
    gen_bool config_showNavigationBar true
    gen_bool config_unplugTurnsOnScreen true
    gen_bool config_hotswapCapable true
    gen_bool config_enableLockScreenRotation true
    gen_bool config_enableMultiUserUI true
    gen_bool config_cellBroadcastAppLinks true
    gen_bool config_enableWifiDisplay true

    gen_string config_dozeComponent \
        "com.android.systemui/com.android.systemui.doze.DozeService" 'translatable="false"'

    gen_integer config_criticalBatteryWarningLevel 5
    gen_integer config_lowBatteryWarningLevel 15
    gen_integer config_lowBatteryCloseWarningBump 3
    gen_integer config_multiuserMaximumUsers 4
    gen_integer config_autoBrightnessBrighteningLightDebounce 2000
    gen_integer config_autoBrightnessDarkeningLightDebounce 6000
    gen_integer config_lightSensorWarmupTime 200

    # ── Feature flags (bools) ────────────────────────────────────────────
    if [ "$HAS_UDFPS" = "true" ]; then
        # AOSP has no config_supportsUdfps resource (that one is a custom-ROM
        # addition). The fingerprint sensor is registered through
        # config_biometric_sensors; the geometry is optional.
        if [ -n "${CONFIG_BIOMETRIC_SENSORS}" ] && [[ "${CONFIG_BIOMETRIC_SENSORS}" != *"<"* ]]; then
            local sensors_valid=true s
            IFS=';' read -ra sensors <<< "${CONFIG_BIOMETRIC_SENSORS}"
            for s in "${sensors[@]}"; do
                s=$(printf '%s' "$s" | xargs)
                [ -z "$s" ] && continue
                [[ "$s" =~ ^[0-9]+:[0-9]+:[0-9]+$ ]] || sensors_valid=false
            done
            if $sensors_valid; then
                gen_add arrays config_biometric_sensors << GENEOF
    <string-array name="config_biometric_sensors">
$(IFS=';'; for s in "${sensors[@]}"; do s=$(printf '%s' "$s" | xargs); [ -n "$s" ] && printf '        <item>%s</item>\n' "$s"; done)
    </string-array>
GENEOF
            else
                warn "CONFIG_BIOMETRIC_SENSORS must be id:modality:strength entries (e.g. 0:2:15) — skipped"
            fi
        else
            # Default for a UDFPS: sensor 0, fingerprint modality, strong.
            gen_add arrays config_biometric_sensors << 'GENEOF'
    <string-array name="config_biometric_sensors">
        <item>0:2:15</item>
    </string-array>
GENEOF
        fi

        # config_udfps_sensor_props is an integer-array of exactly three
        # values. Never write empty <item/> elements: Resources.getIntArray()
        # throws on them and SystemUI's biometrics code breaks.
        if is_uint "${UDFPS_X:-}" && is_uint "${UDFPS_Y:-}" && is_uint "${UDFPS_RADIUS:-}" \
           && [ "${UDFPS_RADIUS:-0}" -gt 0 ]; then
            gen_add arrays config_udfps_sensor_props << GENEOF
    <integer-array name="config_udfps_sensor_props">
        <item>${UDFPS_X}</item>
        <item>${UDFPS_Y}</item>
        <item>${UDFPS_RADIUS}</item>
    </integer-array>
GENEOF
        else
            warn "HAS_UDFPS=true but UDFPS_X/UDFPS_Y/UDFPS_RADIUS are incomplete —"
            warn "  leaving config_udfps_sensor_props at the GSI default (the HAL/SystemUI will locate the sensor)"
        fi
    fi

    if [ "$HAS_AOD" = "true" ]; then
        gen_bool config_dozeAlwaysOnDisplayAvailable true
    fi

    if [ "$HAS_DOZE" = "true" ]; then
        gen_bool config_dozeAfterScreenOffByDefault true
        gen_bool config_dozePulsePickup true
    fi

    if [ "$HAS_AUTO_BRIGHTNESS" = "true" ]; then
        gen_bool config_automatic_brightness_available true
    fi

    if [ "$HAS_BURN_IN_PROTECTION" = "true" ]; then
        # config_enableBurnInProtection is the AOSP switch used by SystemUI.
        # config_statusBarBurnInProtection is a Lineage/custom-ROM resource
        # that does not exist on a GSI, so it is not emitted.
        gen_bool config_enableBurnInProtection true
    fi

    if [ "$HAS_DOUBLE_TAP_WAKE" = "true" ]; then
        gen_bool config_supportDoubleTapWake true
    fi

    # HAS_HBM used to generate config_screenBrightnessExtendedMaximum and
    # config_dynamic_automatic_brightness_available. Neither exists in AOSP.
    # High-brightness mode is implemented by the panel/vendor driver.
    if [ "$HAS_HBM" = "true" ]; then
        warn "HAS_HBM is ignored: AOSP has no overlay resource for HBM (it is vendor/panel specific)"
    fi

    if [ "$HAS_5G" = "true" ]; then
        gen_bool config_telephony5gNonStandalone true
    fi

    if [ "$HAS_VOLTE" = "true" ]; then
        gen_bool config_device_volte_available true
        gen_bool config_device_vt_available true
        gen_bool config_device_wfc_ims_available true
    fi

    # ── Corner radius (dimen) — optional, skip if not set ────────────────
    if [ -n "${ROUNDED_CORNER_RADIUS:-}" ] && [[ "${ROUNDED_CORNER_RADIUS}" != *"<"* ]]; then
        if normalize_size "$ROUNDED_CORNER_RADIUS"; then
            local corner
            corner=$(size_xml)
            gen_dimen rounded_corner_radius "$corner"
            gen_dimen rounded_corner_radius_top "$corner"
            gen_dimen rounded_corner_radius_bottom "$corner"
            gen_dimen secondary_rounded_corner_radius "$corner"
            gen_dimen secondary_rounded_corner_radius_top "$corner"
            gen_dimen secondary_rounded_corner_radius_bottom "$corner"
            # rounded_corner_content_padding is written only by the block below,
            # and only when STATUS_BAR_CONTENT_PADDING is set. Writing an implicit
            # 0px here would drag the bar content into the corners on ROMs whose
            # SystemUI does apply the framework value.
        else
            err "ROUNDED_CORNER_RADIUS must be a number in px or dp (e.g. 100 or 48dp), got: ${ROUNDED_CORNER_RADIUS}"
            exit 1
        fi
    fi

    # ── Status bar content padding (dimen: left / right inset) ──────────
    # AOSP 12L+ SystemUI has two candidate paths for the horizontal inset of
    # the status bar content, and which one is live depends on the ROM:
    #
    #   1. rounded_corner_content_padding (framework, this block)
    #        left  = max(value, display-cutout left inset)
    #        right = max(value, privacy-dot reserve)
    #      applied by StatusBarContentInsetsProvider -> PhoneStatusBarView.
    #   2. status_bar_padding_start/end (SystemUI, see the SystemUI block)
    #      plain XML padding of @+id/status_bar_contents, applied at inflate.
    #
    # Measured on an Android 16 GSI: path 1 was never applied (contents kept
    # their XML padding), while path 2 moved the content 1:1. Set both to the
    # same value so the inset lands whichever path the ROM uses; they do not
    # add up, because path 1 overrides the padding instead of adding to it.
    if [ -n "${STATUS_BAR_CONTENT_PADDING:-}" ] && [[ "${STATUS_BAR_CONTENT_PADDING}" != *"<"* ]]; then
        if normalize_size "$STATUS_BAR_CONTENT_PADDING"; then
            gen_dimen rounded_corner_content_padding "$(size_xml)"
        else
            err "STATUS_BAR_CONTENT_PADDING must be a number in px or dp (e.g. 56 or 20dp), got: ${STATUS_BAR_CONTENT_PADDING}"
            exit 1
        fi
    fi

    # ── Status bar height (dimen) ────────────────────────────────────────
    # Android 12L changed SystemBarUtils to read status_bar_height_default.
    # Stock overlays therefore set:
    #   values/      status_bar_height_default = <portrait px>
    #                status_bar_height / _portrait (compatibility)
    #   values-land/ status_bar_height_default = <landscape>
    # quick_qs_offset_height keeps the QS header aligned with the bar.
    if [ -n "${STATUS_BAR_HEIGHT:-}" ] && [[ "${STATUS_BAR_HEIGHT}" != *"<"* ]]; then
        if ! normalize_size "$STATUS_BAR_HEIGHT"; then
            err "STATUS_BAR_HEIGHT must be a number in px or dp (e.g. 200 or 88px), got: ${STATUS_BAR_HEIGHT}"
            exit 1
        fi
        local sb_portrait
        sb_portrait=$(size_xml)

        local sb_land_raw="${STATUS_BAR_HEIGHT_LANDSCAPE:-24}"
        if ! normalize_size "$sb_land_raw"; then
            err "STATUS_BAR_HEIGHT_LANDSCAPE must be a number in px or dp, got: ${sb_land_raw}"
            exit 1
        fi
        local sb_landscape
        sb_landscape=$(size_xml)

        gen_dimen status_bar_height_default "$sb_portrait"
        gen_dimen status_bar_height "$sb_portrait"
        gen_dimen status_bar_height_portrait "$sb_portrait"
        gen_dimen status_bar_height_landscape "$sb_landscape"
        gen_dimen quick_qs_offset_height "$sb_portrait"

        gen_add land_dimens status_bar_height_default << GENEOF
    <dimen name="status_bar_height_default">${sb_landscape}</dimen>
GENEOF
        gen_add land_dimens status_bar_height << GENEOF
    <dimen name="status_bar_height">${sb_landscape}</dimen>
GENEOF
        gen_add land_dimens quick_qs_offset_height << GENEOF
    <dimen name="quick_qs_offset_height">${sb_landscape}</dimen>
GENEOF

        # The framework takes max(status_bar_height_default, cutout safe
        # inset). A cutout taller than the configured bar wins; warn once.
        if [ -n "${DISPLAY_CUTOUT:-}" ]; then
            info "Status bar height is max(${sb_portrait}, display-cutout safe inset)"
        fi
    fi

    # ── Light sensor type (string) — optional, skip if not set ──────────
    if [ -n "${LIGHT_SENSOR_TYPE:-}" ] && [[ "${LIGHT_SENSOR_TYPE}" != *"<"* ]]; then
        local safe_sensor_type
        safe_sensor_type=$(xml_escape "$LIGHT_SENSOR_TYPE")
        gen_string config_displayLightSensorType "$safe_sensor_type" 'translatable="false"'
    fi

    # ── Brightness (integers + float items) ───────────────────────────────
    # Each key is independent: only what you set is generated. Nothing is
    # filled in with a guessed default, because overriding
    # config_screenBrightnessSettingMaximum with 255 on a GSI that raised it
    # would cap the maximum brightness.
    # config_screenBrightnessDarkFloat does not exist in AOSP.
    emit_brightness_key "BRIGHTNESS_DIM"     "config_screenBrightnessDim"                 "config_screenBrightnessDimFloat"
    emit_brightness_key "BRIGHTNESS_DARK"    "config_screenBrightnessDark"                ""
    emit_brightness_key "BRIGHTNESS_DOZE"    "config_screenBrightnessDoze"                "config_screenBrightnessDozeFloat"
    emit_brightness_key "BRIGHTNESS_MIN"     "config_screenBrightnessSettingMinimum"      "config_screenBrightnessSettingMinimumFloat"
    emit_brightness_key "BRIGHTNESS_DEFAULT" "config_screenBrightnessSettingDefault"      "config_screenBrightnessSettingDefaultFloat"
    emit_brightness_key "BRIGHTNESS_MAX"     "config_screenBrightnessSettingMaximum"      "config_screenBrightnessSettingMaximumFloat"

    # ── Display Cutout (string) ──────────────────────────────────────────
    if [ -n "${DISPLAY_CUTOUT:-}" ] && [[ "${DISPLAY_CUTOUT}" != *"<"* ]]; then
        local safe_cutout
        safe_cutout=$(xml_escape "$DISPLAY_CUTOUT")
        gen_string config_mainBuiltInDisplayCutout "$safe_cutout" 'translatable="false"'
    fi

    # ── Waterfall cutout band (dimens) ───────────────────────────────────
    # A waterfall panel curves down the sides, so the framework reserves a band
    # there and every window keeps its content out of it - the gutter apps show
    # on the left and right of a button or a list. The band is these four
    # dimens, collected by the array config_mainBuiltInDisplayWaterfallCutout
    # and returned as DisplayCutout.getWaterfallInsets(). Left unset, the ROM's
    # own values stay; the array references the dimens, so overriding a dimen
    # changes the insets without touching the array.
    for pair in \
        "WATERFALL_EDGE_LEFT:waterfall_display_left_edge_size" \
        "WATERFALL_EDGE_TOP:waterfall_display_top_edge_size" \
        "WATERFALL_EDGE_RIGHT:waterfall_display_right_edge_size" \
        "WATERFALL_EDGE_BOTTOM:waterfall_display_bottom_edge_size"; do
        wf_key=${pair%%:*}
        wf_res=${pair#*:}
        wf_val="${!wf_key}"
        [ -n "$wf_val" ] || continue
        [[ "$wf_val" == *"<"* ]] && continue
        if ! normalize_size "$wf_val"; then
            err "${wf_key} must be a number in px or dp (e.g. 40 or 24dp), got: ${wf_val}"
            exit 1
        fi
        gen_dimen "$wf_res" "$(size_xml)"
    done

    # ── Optional Stock Bools (config.env OPTIONAL STOCK VALUES) ────────────
    # These are extracted from the user's stock product overlay APK.
    # They are commented out in config.env by default.
    for bool_var in \
        "CONFIG_FILL_MAIN_BUILTIN_DISPLAY_CUTOUT" \
        "CONFIG_POWER_DECOUPLE_INTERACTIVE_MODE_FROM_DISPLAY" \
        "CONFIG_POWER_DECOUPLE_AUTO_SUSPEND_MODE_FROM_DISPLAY" \
        "CONFIG_DISPLAY_BLANKS_AFTER_DOZE" \
        "CONFIG_DOZE_SUPPORTS_AOD_WALLPAPER" \
        "CONFIG_SUPPORT_AUDIO_SOURCE_UNPROCESSED" \
        "CONFIG_CAMERA_SOUND_FORCED" \
        "CONFIG_USE_DEV_INPUT_EVENT_FOR_AUDIO_JACK" \
        "CONFIG_WIFI_DISPLAY_SUPPORTS_PROTECTED_BUFFERS" \
        "CONFIG_CARRIER_VOLTE_AVAILABLE" \
        "CONFIG_CARRIER_VT_AVAILABLE" \
        "CONFIG_CARRIER_WFC_IMS_AVAILABLE" \
        "CONFIG_CARRIER_VOLTE_TTY_SUPPORTED" \
        "CONFIG_CAMERA_DOUBLE_TAP_POWER_GESTURE_ENABLED" \
        "SKIP_RESTORING_NETWORK_SELECTION" \
        "CONFIG_SWITCH_PHONE_ON_VOICE_REG_STATE_CHANGE"; do
        # Get the value from the variable whose name is in $bool_var
        val="${!bool_var}"
        [ -n "$val" ] || continue
        [ "$val" = "<value>" ] && continue
        if [ "$val" != "true" ] && [ "$val" != "false" ]; then
            warn "${bool_var} must be true or false — skipped"
            continue
        fi
        # Convert the env-style name to the Android resource name
        case "$bool_var" in
            CONFIG_FILL_MAIN_BUILTIN_DISPLAY_CUTOUT)          res_name="config_fillMainBuiltInDisplayCutout" ;;
            CONFIG_POWER_DECOUPLE_INTERACTIVE_MODE_FROM_DISPLAY) res_name="config_powerDecoupleInteractiveModeFromDisplay" ;;
            CONFIG_POWER_DECOUPLE_AUTO_SUSPEND_MODE_FROM_DISPLAY) res_name="config_powerDecoupleAutoSuspendModeFromDisplay" ;;
            CONFIG_DISPLAY_BLANKS_AFTER_DOZE)                 res_name="config_displayBlanksAfterDoze" ;;
            CONFIG_DOZE_SUPPORTS_AOD_WALLPAPER)               res_name="config_dozeSupportsAodWallpaper" ;;
            CONFIG_SUPPORT_AUDIO_SOURCE_UNPROCESSED)           res_name="config_supportAudioSourceUnprocessed" ;;
            CONFIG_CAMERA_SOUND_FORCED)                       res_name="config_camera_sound_forced" ;;
            CONFIG_USE_DEV_INPUT_EVENT_FOR_AUDIO_JACK)        res_name="config_useDevInputEventForAudioJack" ;;
            CONFIG_WIFI_DISPLAY_SUPPORTS_PROTECTED_BUFFERS)    res_name="config_wifiDisplaySupportsProtectedBuffers" ;;
            CONFIG_CARRIER_VOLTE_AVAILABLE)                   res_name="config_carrier_volte_available" ;;
            CONFIG_CARRIER_VT_AVAILABLE)                      res_name="config_carrier_vt_available" ;;
            CONFIG_CARRIER_WFC_IMS_AVAILABLE)                 res_name="config_carrier_wfc_ims_available" ;;
            CONFIG_CARRIER_VOLTE_TTY_SUPPORTED)               res_name="config_carrier_volte_tty_supported" ;;
            CONFIG_CAMERA_DOUBLE_TAP_POWER_GESTURE_ENABLED)   res_name="config_cameraDoubleTapPowerGestureEnabled" ;;
            SKIP_RESTORING_NETWORK_SELECTION)                 res_name="skip_restoring_network_selection" ;;
            CONFIG_SWITCH_PHONE_ON_VOICE_REG_STATE_CHANGE)    res_name="config_switch_phone_on_voice_reg_state_change" ;;
            *)                                                res_name="" ;;
        esac
        if [ -n "$res_name" ]; then
            gen_bool "$res_name" "$val"
        fi
    done

    # ── Optional Stock Strings ─────────────────────────────────────────────
    if [ -n "${CONFIG_RADIO_ACCESS_FAMILY:-}" ] && [[ "${CONFIG_RADIO_ACCESS_FAMILY}" != *"<"* ]]; then
        local safe_radio
        safe_radio=$(xml_escape "${CONFIG_RADIO_ACCESS_FAMILY}")
        gen_string config_radio_access_family "$safe_radio" 'translatable="false"'
    fi

    if [ -n "${CONFIG_DOZE_UDFPS_LONG_PRESS_SENSOR_TYPE:-}" ] && [[ "${CONFIG_DOZE_UDFPS_LONG_PRESS_SENSOR_TYPE}" != *"<"* ]]; then
        local safe_udfps_type
        safe_udfps_type=$(xml_escape "${CONFIG_DOZE_UDFPS_LONG_PRESS_SENSOR_TYPE}")
        gen_string config_dozeUdfpsLongPressSensorType "$safe_udfps_type" 'translatable="false"'
    fi

    # ── Auto-brightness Arrays ─────────────────────────────────────────────
    local auto_levels="${AUTO_BRIGHTNESS_LEVELS:-}"
    local auto_backlight="${AUTO_BRIGHTNESS_BACKLIGHT_VALUES:-}"
    local auto_nits="${AUTO_BRIGHTNESS_DISPLAY_VALUES_NITS:-}"
    local screen_nits="${SCREEN_BRIGHTNESS_NITS:-}"

    if [ -n "$auto_levels" ] && [[ "$auto_levels" != *"<"* ]]; then
        if ! list_ints "$auto_levels" || ! list_nondecreasing "$auto_levels"; then
            warn "AUTO_BRIGHTNESS_LEVELS must be non-decreasing integers — auto-brightness arrays skipped"
            auto_levels=""
        fi
    fi

    if [ -n "$auto_levels" ]; then
        local levels_count
        levels_count=$(list_count "$auto_levels")

        if [ -n "$auto_backlight" ] && [[ "$auto_backlight" != *"<"* ]]; then
            if ! list_ints "$auto_backlight" || ! list_nondecreasing "$auto_backlight"; then
                warn "AUTO_BRIGHTNESS_BACKLIGHT_VALUES must be non-decreasing integers — array skipped"
                auto_backlight=""
            elif [ "$(list_count "$auto_backlight")" -ne $((levels_count + 1)) ]; then
                warn "AUTO_BRIGHTNESS_BACKLIGHT_VALUES must have $(($levels_count + 1)) values (levels + 1),"
                warn "  got $(list_count "$auto_backlight") — array skipped"
                auto_backlight=""
            fi
        fi

        gen_add arrays config_autoBrightnessLevels << GENEOF
    <integer-array name="config_autoBrightnessLevels">
$(emit_items '        ' "$auto_levels")
    </integer-array>
GENEOF

        if [ -n "$auto_backlight" ]; then
            gen_add arrays config_autoBrightnessLcdBacklightValues << GENEOF
    <integer-array name="config_autoBrightnessLcdBacklightValues">
$(emit_items '        ' "$auto_backlight")
    </integer-array>
GENEOF
        fi

        # OLED devices use a nits curve instead of the 0-255 backlight.
        if [ -n "$auto_nits" ] && [[ "$auto_nits" != *"<"* ]]; then
            if ! list_numbers "$auto_nits" || ! list_nondecreasing "$auto_nits"; then
                warn "AUTO_BRIGHTNESS_DISPLAY_VALUES_NITS must be non-decreasing numbers — skipped"
            elif [ "$(list_count "$auto_nits")" -ne $((levels_count + 1)) ]; then
                warn "AUTO_BRIGHTNESS_DISPLAY_VALUES_NITS must have $(($levels_count + 1)) values, got $(list_count "$auto_nits") — skipped"
            else
                gen_add arrays config_autoBrightnessDisplayValuesNits << GENEOF
    <array name="config_autoBrightnessDisplayValuesNits">
$(emit_items '        ' "$auto_nits")
    </array>
GENEOF
            fi
        fi
    fi

    # config_screenBrightnessNits is indexed by config_screenBrightnessBacklight,
    # so both arrays must be present and the same length.
    local screen_backlight="${SCREEN_BRIGHTNESS_BACKLIGHT:-}"
    if [ -n "$screen_nits" ] && [[ "$screen_nits" != *"<"* ]]; then
        if [ -z "$screen_backlight" ] || [[ "$screen_backlight" == *"<"* ]]; then
            warn "SCREEN_BRIGHTNESS_NITS needs SCREEN_BRIGHTNESS_BACKLIGHT (same number of values) — skipped"
        elif ! list_ints "$screen_backlight" || ! list_nondecreasing "$screen_backlight"; then
            warn "SCREEN_BRIGHTNESS_BACKLIGHT must be non-decreasing integers — nits arrays skipped"
        elif ! list_numbers "$screen_nits" || ! list_nondecreasing "$screen_nits"; then
            warn "SCREEN_BRIGHTNESS_NITS must be non-decreasing numbers — skipped"
        elif [ "$(list_count "$screen_nits")" -ne "$(list_count "$screen_backlight")" ]; then
            warn "SCREEN_BRIGHTNESS_NITS and SCREEN_BRIGHTNESS_BACKLIGHT must have the same number of values — skipped"
        else
            gen_add arrays config_screenBrightnessBacklight << GENEOF
    <integer-array name="config_screenBrightnessBacklight">
$(emit_items '        ' "$screen_backlight")
    </integer-array>
GENEOF
            gen_add arrays config_screenBrightnessNits << GENEOF
    <array name="config_screenBrightnessNits">
$(emit_items '        ' "$screen_nits")
    </array>
GENEOF
        fi
    fi

    # ── Refresh rate (integers) — optional, skip if not set ──────────────
    if [ -n "${DEFAULT_REFRESH_RATE:-}" ] && [[ "${DEFAULT_REFRESH_RATE}" != *"<"* ]]; then
        local rr_default="$DEFAULT_REFRESH_RATE"
        local rr_peak="${PEAK_REFRESH_RATE:-$DEFAULT_REFRESH_RATE}"
        if is_uint "$rr_default" && is_uint "$rr_peak" && [ "$rr_default" -gt 0 ] && [ "$rr_peak" -gt 0 ]; then
            gen_integer config_defaultRefreshRate "$rr_default"
            gen_integer config_defaultPeakRefreshRate "$rr_peak"
        else
            warn "DEFAULT_REFRESH_RATE / PEAK_REFRESH_RATE must be positive integers — skipped"
        fi
    fi

    # ── Module addons that are overlay resources ─────────────────────────
    # Chosen in the app's Addons tab, which writes src/module/addons.conf. The
    # live addons in the same file are applied by addons.sh at boot; these ones
    # only exist as resources, so the build is where they are baked. The
    # phone's page can write the same names into the installed APK with Apply
    # (ADDON_RESOURCES in src/webui/index.html mirrors this list), and the
    # default emits nothing, which is what keeps an untouched install exactly
    # like the ROM.
    if [ "$(addon_choice any_rotation)" = "on" ]; then
        gen_bool config_allowAllRotations true
        info "Addon any_rotation: 180° rotation allowed (config_allowAllRotations)"
    fi

    if [ "$(addon_choice nav_bar_padding)" = "off" ]; then
        # navigation_bar_height is the inset every app lays out inside; the
        # frame height is the bar's own window, which is what draws (and
        # catches the swipe for) the pill. Shrinking only the inset removes the
        # padding while leaving the pill over the content.
        gen_dimen navigation_bar_height 0dp
        gen_dimen navigation_bar_height_landscape 0dp
        gen_dimen navigation_bar_frame_height 48dp
        gen_dimen navigation_bar_frame_height_landscape 48dp
        info "Addon nav_bar_padding=off: gesture inset 0dp, pill frame kept at 48dp"
    fi

    if [ "$(addon_choice hide_notch)" = "on" ]; then
        # Masking is not filling: with config_maskMainBuiltInDisplayCutout the
        # logical display itself is inset by the cutout's safe insets
        # (LogicalDisplay.getMaskingInsets), and the DisplayCutout is reported
        # as null to apps. The strip above the display is therefore black and
        # outside every window - apps, the status bar and games all start
        # below the notch, and nothing can draw under the camera.
        #
        # It needs a cutout the framework knows about: this build defines one
        # from DISPLAY_CUTOUT. Without it the ROM's own path, if any, is what
        # gets masked - an empty one masks nothing.
        gen_bool config_maskMainBuiltInDisplayCutout true
        if [ -n "${DISPLAY_CUTOUT:-}" ] && [[ "${DISPLAY_CUTOUT}" != *"<"* ]]; then
            info "Addon hide_notch: display masked to ${DISPLAY_CUTOUT} - everything starts below it"
        else
            warn "Addon hide_notch=on but DISPLAY_CUTOUT is empty - there is no cutout to mask"
        fi
    fi

    # Write the per-type files, sorted by name. A type with no entries removes
    # its stale file from a previous build.
    ensure_custom_xml "$RES_DIR" "${ROOT:-}/stuff/templates/recoveries/_profile/src/framework/res/values/custom.xml"
    for type in arrays bools dimens integers strings; do
        gen_write "$type" "$RES_DIR/values" "$type.xml"
    done
    gen_write land_dimens "$RES_DIR/values-land" "dimens.xml"
    rm -f "$RES_DIR/values/generated.xml" "$RES_DIR/values-land/generated.xml"

    local val_count
    val_count=$(cat "$GEN_TMP"/*.tsv 2>/dev/null | wc -l | tr -d ' ')
    gen_cleanup
    ok "Generated: ${RES_DIR}/values/*.xml (${val_count:-0} resource entries from config.env)"
}

# ---------------------------------------------------------------------------
# SystemUI overlay resource generator
# ---------------------------------------------------------------------------
generate_systemui_resource_xml() {
    mkdir -p "${SYSUI_RES_DIR}/values"
    gen_begin

    local doze_state="false"
    local doze_suspend_state="true"
    [ "$HAS_AOD" = "true" ] && doze_state="true"
    [ "$DOZE_SUSPEND_UNSUPPORTED" = "true" ] && doze_suspend_state="false"

    # Only resources that exist in AOSP SystemUI 13-16.
    # doze_pickup_performs_proximity_check was removed from AOSP and is not
    # emitted (a missing target resource is silently ignored).
    gen_bool doze_display_state_supported "$doze_state"
    gen_bool doze_suspend_display_state_supported "$doze_suspend_state"
    gen_bool doze_proximity_check_before_pulse false

    # ── Privacy dot ───────────────────────────────────────────────────────
    # While the dot is enabled, SystemUI reserves ongoing_appops_dot_min_padding
    # on the end side of the status bar content (see
    # StatusBarContentInsetsProvider.getCalculatedAreaForRotation).
    if [ -n "${HAS_PRIVACY_DOT:-}" ] && [[ "${HAS_PRIVACY_DOT}" != *"<"* ]]; then
        gen_bool config_enablePrivacyDot "$HAS_PRIVACY_DOT"
    fi

    # ── Status bar paddings ───────────────────────────────────────────────
    # Dimens read by SystemUI (Android 13-16):
    #   status_bar_padding_start/end/top   inner padding of the bar contents
    #                                      (PhoneStatusBarView.updatePaddings)
    #   status_bar_icons_padding_start/end padding of the system-icons cluster
    #                                      (clock/battery/signal side)
    #   ongoing_appops_dot_min_padding     end-side reserve for the privacy dot
    # They apply in addition to rounded_corner_content_padding (framework).
    sysui_size_entry() {  # <resource-name> <value> <config-key>
        local name="$1" value="$2" key="$3"
        [ -n "$value" ] || return 0
        [[ "$value" == *"<"* ]] && return 0
        if ! normalize_size "$value"; then
            err "${key} must be a number in px or dp (e.g. 64 or 24dp), got: ${value}"
            exit 1
        fi
        gen_dimen "$name" "$(size_xml)"
    }

    sysui_size_entry status_bar_padding_start       "${STATUS_BAR_PADDING_START:-}"       STATUS_BAR_PADDING_START
    sysui_size_entry status_bar_padding_end         "${STATUS_BAR_PADDING_END:-}"         STATUS_BAR_PADDING_END
    sysui_size_entry status_bar_padding_top         "${STATUS_BAR_PADDING_TOP:-}"         STATUS_BAR_PADDING_TOP
    sysui_size_entry status_bar_icons_padding_start "${STATUS_BAR_ICONS_PADDING_START:-}" STATUS_BAR_ICONS_PADDING_START
    sysui_size_entry status_bar_icons_padding_end   "${STATUS_BAR_ICONS_PADDING_END:-}"   STATUS_BAR_ICONS_PADDING_END
    sysui_size_entry ongoing_appops_dot_min_padding "${STATUS_BAR_DOT_MIN_PADDING:-}"     STATUS_BAR_DOT_MIN_PADDING

    # ── UDFPS icon colour ─────────────────────────────────────────────────
    # config_udfpsColor is what SystemUI paints the fingerprint icon - and the
    # light behind it - with. AOSP ships opaque white (#ffffffff). A grey spot
    # is usually the panel's local HBM staying off, not this value; see
    # docs/udfps.md.
    local udfps_color="${UDFPS_COLOR:-}"
    if [ -n "$udfps_color" ] && [[ "$udfps_color" != *"<"* ]]; then
        case "$udfps_color" in
            \#*) ;;
            *)   udfps_color="#${udfps_color}" ;;
        esac
        if [[ "$udfps_color" =~ ^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$ ]]; then
            gen_add colors config_udfpsColor << GENEOF
    <color name="config_udfpsColor">${udfps_color}</color>
GENEOF
        else
            warn "UDFPS_COLOR must be a hex colour (#rrggbb or #aarrggbb) — skipped"
        fi
    fi

    # ── Module addons that are SystemUI resources ─────────────────────────
    # status_bar_background=off: the collapsed bar draws a fading black
    # gradient (R.drawable.status_background, 9-patch into the alpha ramp)
    # through PhoneStatusBarTransitions. A drawable can be replaced with a
    # colour, so pointing it at transparent removes the shade without touching
    # the layout: the icons and the bar's swipe area are unchanged.
    local sb_bg
    sb_bg=$(addon_choice status_bar_background)
    if [ "$sb_bg" = "off" ]; then
        gen_add drawables status_background << 'GENEOF'
    <item name="status_background" type="drawable">@android:color/transparent</item>
GENEOF
        info "Addon status_bar_background=off: no shade behind the status bar"
    fi

    ensure_custom_xml "$SYSUI_RES_DIR" "${ROOT:-}/stuff/templates/recoveries/_profile/src/systemui/res/values/custom.xml"
    for type in bools colors dimens drawables; do
        gen_write "$type" "$SYSUI_RES_DIR/values" "$type.xml"
    done
    rm -f "$SYSUI_RES_DIR/values/generated.xml" "$SYSUI_RES_DIR/values-land/generated.xml"

    # status_background in the ROM is a 9-patch, and a 9-patch is density
    # qualified: drawable-{mdpi,hdpi,xhdpi,xxhdpi}-v4. AssetManager only takes
    # an overlay entry whose configuration is equal to or better than the
    # entry it found in the target (AssetManager2::FindEntry compares the two
    # configs), so the single default entry above loses to the ROM's density
    # entry on every device and the shade would stay. The same item is written
    # into the densities the ROM uses, -v4 included, so one of them matches.
    # The directories go away again when the addon is not off: a stale copy is
    # a shade the previous build removed still being removed by this one.
    local sb_density sb_dir
    for sb_density in mdpi hdpi xhdpi xxhdpi xxxhdpi; do
        sb_dir="${SYSUI_RES_DIR}/values-${sb_density}-v4"
        if [ "$sb_bg" = "off" ]; then
            mkdir -p "$sb_dir"
            cat > "$sb_dir/drawables.xml" << 'GENEOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <item name="status_background" type="drawable">@android:color/transparent</item>
</resources>
GENEOF
            rm -f "$sb_dir/generated.xml"
        else
            rm -f "$sb_dir/drawables.xml" "$sb_dir/generated.xml"
            rmdir "$sb_dir" 2>/dev/null || true
        fi
    done

    local sysui_count
    sysui_count=$(cat "$GEN_TMP"/*.tsv 2>/dev/null | wc -l | tr -d ' ')
    gen_cleanup
    ok "Generated: ${SYSUI_RES_DIR}/values/*.xml (${sysui_count:-0} resource entries)"
}
