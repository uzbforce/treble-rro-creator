#!/usr/bin/env bash
# =============================================================================
# profiles.sh — device settings and module/vendor files
# =============================================================================
# config.env holds one device: one codename, one corner radius, one match
# property. Anyone who builds for more than one phone used to keep copies by
# hand (`config.env.a90`, `config.env.zephyr`) and remember which was which.
#
# A profile is that copy, in a place the tool knows about:
#
#   stuff/profiles/p1/name        "Zephyr (Redmi Note 17)"
#   stuff/profiles/p1/config.env  that device's answers
#   stuff/profiles/active         "p1" — the profile config.env holds right now
#
#   stuff/profiles/p1/files/src/  module, vendor and their disabled files
# Switching saves the current device before replacing its build inputs.
#
# The terminal menu (stuff/scripts/menu.sh → 'p') and the app (gui/profiles.go)
# both come through here, so they do the same thing to the same files.
#
#   bash stuff/scripts/profiles.sh show        the list, for a person
#   bash stuff/scripts/profiles.sh list        the list, tab separated
#   bash stuff/scripts/profiles.sh new "NAME"  start clean and switch
#   bash stuff/scripts/profiles.sh switch p2
#   bash stuff/scripts/profiles.sh rename p2 "Note 17"
#   bash stuff/scripts/profiles.sh delete p3
#   bash stuff/scripts/profiles.sh save        fold config.env into the active one
# =============================================================================

if [ -z "${ROOT:-}" ]; then
    ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
    export ROOT
fi
. "$ROOT/stuff/scripts/config-edit.sh"

PROFILES_DIR="${PROFILES_DIR:-$ROOT/stuff/profiles}"
PROFILES_MAX_NAME=40

# Profiles are numbered p1, p2, … with no exceptions, which is also the guard
# against a path: only that shape ever reaches the rm -rf in profiles_delete.
profiles_valid_id() { [[ "$1" =~ ^p[0-9]{1,6}$ ]]; }

profiles_ids() {
    local d
    [ -d "$PROFILES_DIR" ] || return 0
    for d in "$PROFILES_DIR"/p*/; do
        [ -d "$d" ] || continue
        d="${d%/}"
        profiles_valid_id "${d##*/}" && printf '%s\n' "${d##*/}"
    done | sort -t p -k 2 -n
}

# Every path below is built from an id, so the shape is checked here as well as
# at the verb that was handed one: a caller that forgets (or a marker file
# edited by hand) then gets an empty answer, never ../../etc.
profiles_has() { profiles_valid_id "${1:-}" && [ -d "$PROFILES_DIR/$1" ]; }
profiles_cfg() {
    profiles_valid_id "${1:-}" || return 1
    printf '%s/%s/config.env' "$PROFILES_DIR" "$1"
}
profiles_name_file() {
    profiles_valid_id "${1:-}" || return 1
    printf '%s/%s/name' "$PROFILES_DIR" "$1"
}

# Write a file whole or not at all: written beside it, then renamed over it. A
# switch interrupted halfway through must not leave a truncated config.env, and
# an interrupted marker write must not leave the list pointing at nothing.
profiles_put() {
    local dest="$1" tmp="$1.tmp.$$"
    [ ! -d "$dest" ] || return 1
    if cat >"$tmp" 2>/dev/null && mv -f "$tmp" "$dest" 2>/dev/null; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    return 1
}

# The profile config.env belongs to, or nothing on a checkout that has none.
profiles_active() {
    local id=""
    if [ -f "$PROFILES_DIR/active" ]; then
        IFS= read -r id <"$PROFILES_DIR/active" || id=""
    fi
    profiles_valid_id "$id" || return 0
    profiles_has "$id" || return 0
    printf '%s' "$id"
}

profiles_set_active() {
    profiles_valid_id "${1:-}" || return 1
    mkdir -p "$PROFILES_DIR" || return 1
    printf '%s\n' "$1" | profiles_put "$PROFILES_DIR/active"
}

# A name is one line and fits a menu column. Anything else (a newline from a
# paste, a name too long for the table) is cleaned here rather than at each
# caller.
profiles_clean_name() {
    local name
    # Control characters would end a line or a table cell early; a pipe is the
    # separator the tables are built from, so it becomes a slash.
    name="$(printf '%s' "${1:-}" | LC_ALL=C tr -d '\000-\037\177' | tr '|' '/')"
    name="${name#"${name%%[![:space:]]*}"}"
    name="${name%"${name##*[![:space:]]}"}"
    while [ "${#name}" -gt 0 ] && [ "${name: -1}" = ' ' ]; do name="${name% }" ; done
    if [ "${#name}" -gt "$PROFILES_MAX_NAME" ]; then
        name="${name:0:$PROFILES_MAX_NAME}"
    fi
    printf '%s' "$name"
}

# A table cell is joined to the next one by a pipe, and the listing parsed by
# gui/profiles.go by a tab. A device name comes from config.env, which is edited
# by hand, so one of those characters in it used to split the row — the app then
# showed half a device and silently dropped the rest.
profiles_cell() {
    printf '%s' "${1:-}" | LC_ALL=C tr '\t\177' '  ' | tr '|' '/' | sed 's/  */ /g'
}

profiles_name() {
    local id="$1" name=""
    if [ -f "$(profiles_name_file "$id")" ]; then
        IFS= read -r name <"$(profiles_name_file "$id")" || name=""
    fi
    name="$(profiles_clean_name "$name")"
    [ -n "$name" ] || name="Profile #${id#p}"
    printf '%s' "$name"
}

# Two rows that read the same are worse than no names at all: the list is what
# the user picks from. Comparison ignores case and runs of spaces, so "Pixel  8"
# cannot sit next to "pixel 8".
profiles_name_key() {
    printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]' | sed 's/  */ /g; s/^ //; s/ $//'
}

# The id of the profile already called NAME (except itself, when renaming).
profiles_named() {
    local want id
    want="$(profiles_name_key "$1")"
    [ -n "$want" ] || return 1
    for id in $(profiles_ids); do
        [ "$id" = "${2:-}" ] && continue
        if [ "$(profiles_name_key "$(profiles_name "$id")")" = "$want" ]; then
            printf '%s' "$id"
            return 0
        fi
    done
    return 1
}

# Keep the exact folder name with its profile. Only claim a new directory:
# legacy builds and outputs of deleted profiles never belong to a new device.
profiles_output_base() {
    local leaf
    leaf="$(printf '%s' "$1" | LC_ALL=C sed 's#[\\/:*?"<>|]#_#g; s/^[. ]*//; s/[. ]*$//')"
    case "$(printf '%s' "${leaf%%.*}" | LC_ALL=C tr '[:lower:]' '[:upper:]')" in
        ''|CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9]|APKS|WRAP) leaf="_${leaf:-Profile}" ;;
    esac
    printf '%s' "$leaf"
}

profiles_output_leaf() {
    local file="$PROFILES_DIR/$1/output" leaf
    [ ! -L "$file" ] || return 1
    [ -e "$file" ] || return 0
    [ -f "$file" ] || return 1
    IFS= read -r leaf < "$file" || return 1
    printf '%s\n' "$leaf" | cmp -s - "$file" || return 1
    [ -n "$leaf" ] && [ "$leaf" = "$(profiles_output_base "$leaf")" ] &&
        [ ! -L "$ROOT/out/$leaf" ] || return 1
    local dir="$ROOT/out/$leaf"
    if [ -d "$dir" ]; then
        # Older builds deleted .profile-id on rebuild. The profile's own output
        # marker still names this folder, so accept it and heal the marker
        # instead of refusing an output folder the user built yesterday. A
        # marker owned by another profile, or a symlink, is always refused.
        if [ -e "$dir/.profile-id" ] || [ -L "$dir/.profile-id" ]; then
            [ ! -L "$dir/.profile-id" ] && [ -f "$dir/.profile-id" ] &&
                printf '%s\n' "$1" | cmp -s - "$dir/.profile-id" || return 1
        fi
        [ ! -L "$dir/apks" ] && [ ! -L "$dir/wrap" ] || return 1
    fi
    printf '%s' "$leaf"
}

profiles_free_leaf() {
    local base leaf n=1
    base="$(profiles_output_base "$1")"
    leaf="$base"
    while [ -e "$ROOT/out/$leaf" ] || [ -L "$ROOT/out/$leaf" ]; do
        n=$((n+1))
        leaf="$base ($n)"
    done
    printf '%s' "$leaf"
}

profiles_output() {
    local id leaf
    profiles_ensure || return 1
    id="$(profiles_active)"
    profiles_has "$id" && [ ! -L "$ROOT/out" ] || return 1
    leaf="$(profiles_output_leaf "$id")" || { echo 'profiles: unsafe output folder' >&2; return 1; }
    if [ -z "$leaf" ] || [ ! -d "$ROOT/out/$leaf" ]; then
        leaf="$(profiles_free_leaf "$(profiles_name "$id")")" || return 1
        OUT_REL="out/$leaf"
        OUT_DIR="$ROOT/$OUT_REL"
        [ "${1:-}" != lookup ] || return 0
        mkdir -p "$ROOT/out" || return 1
        mkdir "$OUT_DIR" || return 1
        if ! printf '%s\n' "$id" > "$OUT_DIR/.profile-id" ||
           ! printf '%s\n' "$leaf" | profiles_put "$PROFILES_DIR/$id/output"; then
            rm -f "$OUT_DIR/.profile-id"
            rmdir "$OUT_DIR"
            return 1
        fi
    elif [ "${1:-}" != lookup ] && [ ! -f "$ROOT/out/$leaf/.profile-id" ]; then
        # Heal the ownership marker of an existing build without failing the
        # open/build on a read-only folder; the output marker still proves
        # which profile owns it.
        printf '%s\n' "$id" > "$ROOT/out/$leaf/.profile-id" 2>/dev/null || true
    fi
    OUT_REL="out/$leaf"
    OUT_DIR="$ROOT/$OUT_REL"
}

profiles_move_output() {
    local id="$1" name="$2" old leaf
    [ ! -L "$ROOT/out" ] || return 1
    old="$(profiles_output_leaf "$id")" || return 1
    [ -n "$old" ] && [ -d "$ROOT/out/$old" ] || return 0
    leaf="$(profiles_output_base "$name")"
    [ "$old" != "$leaf" ] || return 0
    if [ -L "$ROOT/out/$leaf" ] || [ ! "$ROOT/out/$old" -ef "$ROOT/out/$leaf" ]; then
        leaf="$(profiles_free_leaf "$name")" || return 1
    fi
    if [ "$ROOT/out/$old" -ef "$ROOT/out/$leaf" ]; then
        # Case-only rename on a case-insensitive filesystem (Windows): a
        # direct move sees the same folder, so go through a temporary name.
        local tmp="$ROOT/out/.rename.$id.$$"
        mv -T "$ROOT/out/$old" "$tmp" || return 1
        if ! mv -T "$tmp" "$ROOT/out/$leaf"; then
            mv -T "$tmp" "$ROOT/out/$old" 2>/dev/null || true
            return 1
        fi
    else
        mv -T "$ROOT/out/$old" "$ROOT/out/$leaf" || return 1
    fi
    if [ ! -f "$ROOT/out/$leaf/.profile-id" ]; then
        if ! printf '%s\n' "$id" > "$ROOT/out/$leaf/.profile-id" 2>/dev/null; then
            mv -T "$ROOT/out/$leaf" "$ROOT/out/$old"
            return 1
        fi
    fi
    if ! printf '%s\n' "$leaf" | profiles_put "$PROFILES_DIR/$id/output"; then
        mv -T "$ROOT/out/$leaf" "$ROOT/out/$old"
        return 1
    fi
}

# Manufacturer, model and codename as that profile's config.env has them. For
# the profile in use the live file wins: it may have been edited a minute ago,
# and the list should not show yesterday's answer.
profiles_identity() {
    local id="$1" f manuf model code
    if [ "$id" = "$(profiles_active)" ] && [ -f "$ROOT/config.env" ]; then
        f="$ROOT/config.env"
    else
        f="$(profiles_cfg "$id")"
    fi
    [ -f "$f" ] || { printf 'no config.env'; return 0; }
    manuf="$(CFG_FILE="$f" cfg_get DEVICE_MANUFACTURER)"
    model="$(CFG_FILE="$f" cfg_get DEVICE_MODEL)"
    code="$(CFG_FILE="$f" cfg_get DEVICE_CODENAME)"
    if [ -z "$manuf" ] && [ -z "$model" ] && [ -z "$code" ]; then
        printf 'no device set'
        return 0
    fi
    printf '%s %s (%s)' "$manuf" "$model" "$code" | sed 's/^ *//; s/  */ /g'
}

# Replace whole trees, never merge: a missing service is a saved choice too.
PROFILES_TREES=(src/module src/vendor src/.disabled/module src/.disabled/vendor
    src/framework/res/xml/power_profile.xml src/.disabled/framework/res/xml/power_profile.xml
    src/framework/res/values/custom.xml src/.disabled/framework/res/values/custom.xml
    src/systemui/res/values/custom.xml src/.disabled/systemui/res/values/custom.xml)

profiles_copy_files() {
    local from="$1" to="$2" path
    mkdir -p "$to/src/.disabled" || return 1
    for path in "${PROFILES_TREES[@]}"; do
        if [ -e "$from/$path" ] || [ -L "$from/$path" ]; then
            mkdir -p "$to/${path%/*}" || return 1
            cp -a "$from/$path" "$to/$path" || return 1
        fi
    done
}

# A pre-upgrade profile never owned the other phone's custom files. Keep
# the bundled helper and vendor instructions, not scripts or vendor payloads.
profiles_defaults() {
    local to="$1" templates="$ROOT/stuff/templates/recoveries"
    local defaults="$templates/_profile" path
    for path in src/module/addons.conf src/module/fod/{main.go,stub_other.go,xiaomi-fod} \
        src/vendor/README.md src/framework/res/xml/power_profile.xml \
        src/framework/res/values/custom.xml src/systemui/res/values/custom.xml; do
        [ -f "$defaults/$path" ] || { echo "profiles: missing default $path" >&2; return 1; }
    done
    profiles_copy_files "$defaults" "$to" || return 1
    cp "$templates/sepolicy.rule" "$to/src/module/"
}

# Profiles saved before custom.xml became per-profile files get the clean
# template on their next switch: the previous profile's custom values must not
# leak into an old profile with no custom file of its own.
profiles_default_custom() {
    local to="$1" defaults="$ROOT/stuff/templates/recoveries/_profile" path
    for path in src/framework/res/values/custom.xml src/systemui/res/values/custom.xml; do
        if [ -e "$to/$path" ] || [ -L "$to/$path" ]; then
            continue
        fi
        [ -f "$defaults/$path" ] || { echo "profiles: missing default $path" >&2; return 1; }
        mkdir -p "$to/${path%/*}" || return 1
        cp "$defaults/$path" "$to/$path" || return 1
    done
}

# Stage all copies before moving any originals. On a failed move or marker
# write, put the old paths back in reverse order. Keep orphaned work when
# the active marker was lost instead of assigning it to the wrong phone.
profiles_replace() (
    local dest="$1" from="$2" id="$3" path tmp keep=false
    local -a paths=(config.env files) moved=() installed=()
    tmp="$(mktemp -d "$PROFILES_DIR/.switch.XXXXXXXX")" || return 1
    finish_replace() {
        local rc=$? i
        if [ "$rc" != 0 ]; then
            for path in "${installed[@]}"; do
                mv "$dest/$path" "$tmp/new/$path" || keep=true
            done
            for ((i=${#moved[@]}-1; i>=0; i--)); do
                path="${moved[i]}"
                mv "$tmp/old/$path" "$dest/$path" || keep=true
            done
        fi
        if $keep; then
            printf 'profiles: previous files kept in %s/old\n' "$tmp" >&2
        else
            rm -rf "$tmp"
        fi
    }
    trap finish_replace EXIT
    mkdir -p "$tmp/new" "$tmp/old/src/.disabled" || return 1
    cp "$from/config.env" "$tmp/new/config.env" || return 1
    if [ -n "$id" ]; then
        paths=(config.env "${PROFILES_TREES[@]}")
        mkdir -p "$dest/src/.disabled" || return 1
        if [ -d "$from/files/src" ]; then
            profiles_copy_files "$from/files" "$tmp/new" || return 1
            profiles_default_custom "$tmp/new" || return 1
        elif [ -e "$from/files" ]; then
            printf 'profiles: damaged files in %s\n' "$id" >&2
            return 1
        else
            profiles_defaults "$tmp/new" || return 1
        fi
    else
        profiles_copy_files "$from" "$tmp/new/files" || return 1
    fi
    for path in "${paths[@]}"; do
        if [[ "$path" == */* ]]; then
            mkdir -p "$tmp/old/${path%/*}" "$tmp/new/${path%/*}" "$dest/${path%/*}" || return 1
        fi
        if [ -e "$dest/$path" ] || [ -L "$dest/$path" ]; then
            mv "$dest/$path" "$tmp/old/$path" || return 1
            moved+=("$path")
        fi
        if [ -e "$tmp/new/$path" ] || [ -L "$tmp/new/$path" ]; then
            mv "$tmp/new/$path" "$dest/$path" || return 1
            installed+=("$path")
        fi
    done
    if [ -n "$id" ]; then
        if [ -z "$(profiles_active)" ]; then keep=true; fi
        profiles_set_active "$id" || return 1
    fi
    return 0
)

profiles_save() {
    local id
    id="$(profiles_active)"
    [ -n "$id" ] || return 1
    [ -f "$ROOT/config.env" ] || return 1
    mkdir -p "$PROFILES_DIR/$id" || return 1
    profiles_replace "$PROFILES_DIR/$id" "$ROOT" ''
}

# Only the first profile adopts the checkout. Activate clean profiles through
# the same rollback path as a switch.
profiles_initialize() {
    local id="$1" dir="$PROFILES_DIR/$1" src="$ROOT/stuff/templates/recoveries/config.env"
    if [ "${2:-}" = initial ]; then
        if [ -f "$ROOT/config.env" ]; then src="$ROOT/config.env"
        elif [ -f "$ROOT/stuff/backups/config.env" ]; then src="$ROOT/stuff/backups/config.env"; fi
        cp "$src" "$dir/config.env" && profiles_copy_files "$ROOT" "$dir/files" &&
            profiles_default_custom "$dir/files" && profiles_set_active "$id"
    else
        cp "$src" "$dir/config.env" && profiles_defaults "$dir/files" && profiles_replace "$ROOT" "$dir" "$id"
    fi
}

profiles_new_with() {
    local name id n m taken mode="${2:-}"
    if [ -z "$mode" ] && [ -z "$(profiles_ids)" ]; then mode=initial; fi
    mkdir -p "$PROFILES_DIR" || return 1
    # The folder is claimed with mkdir, which fails when it exists: two shells
    # creating a profile at the same moment then land on p3 and p4, where a
    # `[ -d ]` check first would hand both of them p3 and one would overwrite
    # the other's answers.
    n=1
    until mkdir "$PROFILES_DIR/p$n" 2>/dev/null; do
        [ -d "$PROFILES_DIR/p$n" ] || return 1
        n=$((n + 1))
        [ "$n" -le 999999 ] || return 1
    done
    id="p$n"
    name="$(profiles_clean_name "${1:-}")"
    if [ -n "$name" ]; then
        # Both checks skip the folder just claimed: it is empty, so its name is
        # its own default, and that must not read as a collision with itself.
        if taken="$(profiles_named "$name" "$id")"; then
            rmdir "$PROFILES_DIR/$id" 2>/dev/null || true
            printf 'profiles: "%s" is already taken by p%s — name this one something else\n' \
                "$name" "${taken#p}" >&2
            return 1
        fi
    else
        # The default name follows the folder number, but a rename or a delete
        # can leave that number in use, so the first free one is used. The
        # counter is its own: bumping the folder number here would name p3
        # "Profile #4" and leave the pair looking unrelated.
        m=$n
        while [ -n "$(profiles_named "Profile #$m" "$id")" ]; do m=$((m + 1)); done
        name="Profile #$m"
    fi
    # A half-made profile (a folder with no answers, or with no name) would show
    # up in the list as a device with nothing set and switch to an empty file, so
    # the failure of any step takes the whole folder with it.
    if ! printf '%s\n' "$name" | profiles_put "$(profiles_name_file "$id")" \
        || ! { [ "$id" != p1 ] || [ "$mode" = initial ] || : > "$PROFILES_DIR/$id/name-set"; } \
        || ! profiles_initialize "$id" "$mode"; then
        rm -rf "$PROFILES_DIR/$id"
        printf 'profiles: could not create %s\n' "$id" >&2
        return 1
    fi
    printf '%s' "$id"
}

# Wait for real device details. Never rename a user-selected name, even if
# the user deliberately changed it back to Profile #1.
profiles_name_default() {
    local manufacturer model name
    [ "$1" = p1 ] && [ ! -e "$PROFILES_DIR/p1/name-set" ] &&
        [ "$(profiles_name p1)" = 'Profile #1' ] && [ -f "$ROOT/config.env" ] || return 0
    manufacturer="$(profiles_clean_name "$(CFG_FILE="$ROOT/config.env" cfg_get DEVICE_MANUFACTURER)")"
    model="$(profiles_clean_name "$(CFG_FILE="$ROOT/config.env" cfg_get DEVICE_MODEL)")"
    [ -n "$manufacturer" ] && [ "$manufacturer" != '<manufacturer>' ] &&
        [ -n "$model" ] && [ "$model" != '<model>' ] || return 0
    name="$(profiles_clean_name "$manufacturer $model")"
    if ! profiles_named "$name" p1 >/dev/null; then
        profiles_rename p1 "$name" || return 0
    fi
}

# A checkout that has never seen a profile gets Profile #1 from whatever
# config.env holds, so the first look at the list is not an empty box.
#
# When folders exist but the marker does not, the profile config.env came from
# is the one holding the same bytes — that is provable, and it is the only case
# adopted automatically. Guessing the first folder instead is not harmless: the
# next switch saves config.env into the profile it is active for, so a wrong
# guess overwrites the other device's saved answers.
profiles_ensure() {
    local id match=''
    id="$(profiles_active)"
    if [ -n "$id" ]; then profiles_name_default "$id"; return $?; fi
    if [ -d "$PROFILES_DIR" ]; then
        if [ -f "$ROOT/config.env" ]; then
            for id in $(profiles_ids); do
                if cmp -s "$ROOT/config.env" "$(profiles_cfg "$id")"; then
                    # Copies can have identical settings but different services.
                    if [ -n "$match" ]; then match=''; break; fi
                    match="$id"
                fi
            done
        fi
        if [ -n "$match" ]; then profiles_set_active "$match" && profiles_name_default "$match"; return $?; fi
        if [ -n "$(profiles_ids | head -n 1)" ]; then
            printf 'profiles: no profile is active — the marker was lost.\n' >&2
            printf 'profiles: `profiles switch <id>` to say which one config.env belongs to.\n' >&2
            return 1
        fi
    fi
    id="$(profiles_new_with '' initial)" || return 1
    profiles_name_default "$id"
}

# Keep what config.env holds, then load that profile into it.
profiles_switch() {
    local id="$1" src
    profiles_valid_id "$id" || { printf 'profiles: %s is not a profile id\n' "$id" >&2; return 2; }
    profiles_has "$id" || { printf 'profiles: no such profile: %s\n' "$id" >&2; return 1; }
    src="$(profiles_cfg "$id")"
    # A profile folder whose config.env went missing (deleted by hand, a sync
    # that skipped it) would otherwise be copied as nothing and empty out
    # config.env — the one file everything reads.
    if [ ! -f "$src" ]; then
        printf 'profiles: %s has no config.env — that folder is damaged; delete it or save over it\n' "$id" >&2
        return 1
    fi
    if [ -n "$(profiles_active)" ] && [ -f "$ROOT/config.env" ]; then
        profiles_save || { printf 'profiles: could not save current device\n' >&2; return 1; }
    elif [ -n "$(profiles_active)" ]; then
        printf 'profiles: restore the missing config.env before switching\n' >&2
        return 1
    fi
    profiles_replace "$ROOT" "$PROFILES_DIR/$id" "$id" || return 1
    return 0
}

# Save the current device before loading the clean defaults.
profiles_new() {
    local id
    profiles_ensure >/dev/null || return 1
    if [ ! -f "$ROOT/config.env" ]; then
        local current="$PROFILES_DIR/$(profiles_active)"
        local saved="$current/backups/config.env"
        [ -f "$saved" ] || saved="$current/config.env"
        profiles_put "$ROOT/config.env" <"$saved" || return 1
    fi
    profiles_save || return 1
    id="$(profiles_new_with "${1:-}")" || return 1
    printf '%s' "$id"
}

profiles_rename() {
    local id="$1" name taken
    profiles_valid_id "$id" || { printf 'profiles: %s is not a profile id\n' "$id" >&2; return 2; }
    profiles_has "$id" || { printf 'profiles: no such profile: %s\n' "$id" >&2; return 1; }
    name="$(profiles_clean_name "${2:-}")"
    if [ -z "$name" ]; then
        printf 'profiles: a profile needs a name\n' >&2
        return 2
    fi
    if taken="$(profiles_named "$name" "$id")"; then
        printf 'profiles: "%s" is already taken by p%s\n' "$name" "${taken#p}" >&2
        return 1
    fi
    local previous
    previous="$(profiles_name "$id")"
    printf '%s\n' "$name" | profiles_put "$(profiles_name_file "$id")" || return 1
    if ! profiles_move_output "$id" "$name"; then
        printf '%s\n' "$previous" | profiles_put "$(profiles_name_file "$id")"
        echo 'profiles: cannot rename the output folder (close any window using it, then try again)' >&2
        return 1
    fi
    if [ "$id" = p1 ]; then : > "$PROFILES_DIR/$id/name-set"; fi
}

# The profile in use is not deletable: config.env would be left belonging to
# nothing, and one profile is always kept for the same reason.
profiles_delete() {
    local id="$1" total
    profiles_valid_id "$id" || { printf 'profiles: %s is not a profile id\n' "$id" >&2; return 2; }
    profiles_has "$id" || { printf 'profiles: no such profile: %s\n' "$id" >&2; return 1; }
    if [ "$id" = "$(profiles_active)" ]; then
        printf 'profiles: %s is the profile in use — switch to another one first\n' "$id" >&2
        return 1
    fi
    total="$(profiles_ids | grep -c . || true)"
    if [ "${total:-0}" -le 1 ]; then
        printf 'profiles: that is the only profile — there has to be one\n' >&2
        return 1
    fi
    rm -rf "$PROFILES_DIR/$id" 2>/dev/null || true
    if [ -d "$PROFILES_DIR/$id" ]; then
        printf 'profiles: could not delete %s — its folder is still there\n' "$id" >&2
        return 1
    fi
    return 0
}

# One line per profile, tab separated: id, active(0|1), name, device. This is
# what gui/profiles.go parses; it is not meant for a person to read.
profiles_list() {
    local id active mark
    profiles_ensure >/dev/null || true
    active="$(profiles_active)"
    for id in $(profiles_ids); do
        mark=0
        [ "$id" = "$active" ] && mark=1
        printf '%s\t%s\t%s\t%s\n' "$id" "$mark" \
            "$(profiles_name "$id")" "$(profiles_cell "$(profiles_identity "$id")")"
    done
}

# The same thing for a person: a table with the profile in use marked.
profiles_print() {
    local -a rows=() ids=()
    local id active n=0 mark name device
    profiles_ensure >/dev/null || true
    active="$(profiles_active)"
    for id in $(profiles_ids); do ids+=("$id"); done
    if [ "${#ids[@]}" -eq 0 ]; then
        printf '  no profiles yet\n'
        return 0
    fi
    for id in "${ids[@]}"; do
        n=$((n + 1))
        mark=' '
        [ "$id" = "$active" ] && mark='*'
        rows+=("$mark|$(profiles_name "$id")|$(profiles_cell "$(profiles_identity "$id")")")
    done
    if command -v ui_table >/dev/null 2>&1; then
        ui_table 'Use|Profile|Device' "${rows[@]}"
        return 0
    fi
    printf '\n'
    for id in "${rows[@]}"; do
        IFS='|' read -r mark name device <<<"$id"
        printf '  %s %-32s %s\n' "$mark" "$name" "$device"
    done
}

# ---------------------------------------------------------------------------
# Command line
# ---------------------------------------------------------------------------
# The same verbs from a terminal, from a script, or through build.sh:
#
#   ./build.sh profiles                the list
#   ./build.sh profiles new "Zephyr"   start clean and switch
#   ./build.sh profiles switch p2      load p2 into config.env
profiles_cli() {
    local id
    case "${1:-show}" in
        show|'') profiles_print ;;
        list) profiles_list ;;
        active) profiles_active ;;
        output) profiles_output && printf '%s\n' "$OUT_REL" ;;
        save) profiles_save ;;
        switch|use)
            id="${2:-}"
            profiles_switch "$id" || return 1
            printf 'profiles: now using "%s" — config.env holds it\n' "$(profiles_name "$id")"
            ;;
        new|create)
            id="$(profiles_new "${2:-}")" || return 1
            [ -n "$id" ] || return 1
            printf 'profiles: now using "%s" — config.env holds it\n' "$(profiles_name "$id")"
            ;;
        rename)
            id="${2:-}"
            profiles_rename "$id" "${3:-}" || return 1
            printf 'profiles: now called "%s"\n' "$(profiles_name "$id")"
            ;;
        delete|remove) profiles_delete "${2:-}" ;;
        *)
            printf 'profiles: unknown command: %s\n' "$1" >&2
            printf 'try: show, list, new, switch, rename, delete, save, active\n' >&2
            return 2
            ;;
    esac
}

# Sourced by build.sh and the menu, which call the functions themselves; run
# directly, it is the command line above.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    profiles_cli "$@"
    exit $?
fi