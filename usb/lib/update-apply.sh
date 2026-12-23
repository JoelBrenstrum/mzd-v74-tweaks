#!/bin/sh
# Swap a staged installer update into place: sh update-apply.sh USB_ROOT
# Runs from a RAM copy and uses nothing from lib/, which it replaces. It can be
# interrupted at any point and run again. The old autorun.sh is replaced last,
# because it is what resumes an interrupted update.
# Exit: 0 applied, 1 not applied, 3 another update is running.
set -u
USB=$1
UPDATE="$USB/update"; NEW="$UPDATE/new"; OLD="$UPDATE/old"
LOCK=/tmp/mzd-update-apply.lock

[ -f "$UPDATE/ready" ] && [ -d "$NEW" ] || exit 1
if ! mkdir "$LOCK" 2>/dev/null; then
    owner=$(cat "$LOCK/pid" 2>/dev/null)
    case "$owner" in ''|*[!0-9]*) exit 3 ;; esac
    ! kill -0 "$owner" 2>/dev/null || exit 3
fi
printf '%s\n' "$$" > "$LOCK/pid"
trap 'rm -rf "$LOCK"' 0
trap 'exit 1' INT TERM

touch "$UPDATE/apply.log" 2>/dev/null || mount -o rw,remount "$USB" || exit 1
exec > "$UPDATE/apply.log" 2>&1
mkdir -p "$OLD" || exit 1

swap_folder() {
    if [ -e "$USB/$1" ]; then
        [ ! -e "$OLD/$1" ] && mv "$USB/$1" "$OLD/$1" || return 1
    fi
    mv "$NEW/$1" "$USB/$1"
}
swap_file() {
    if [ -e "$USB/$1" ]; then
        cp "$USB/$1" "$UPDATE/copy.tmp" && mv -f "$UPDATE/copy.tmp" "$OLD/$1" || return 1
    fi
    mv -f "$NEW/$1" "$USB/$1"
}
apply() {
    for path in "$NEW"/*; do
        [ -d "$path" ] || continue
        case "${path##*/}" in user|scripts|reports|exports|installer-logs|update) continue ;; esac
        swap_folder "${path##*/}" || return 1
    done
    sync
    for path in "$NEW"/*; do
        [ -f "$path" ] || continue
        case "${path##*/}" in
            autorun.sh) continue ;;
            installer.conf) [ ! -e "$USB/installer.conf" ] || continue ;;
        esac
        swap_file "${path##*/}" || return 1
    done
    sync
    [ ! -f "$NEW/autorun.sh" ] || swap_file autorun.sh
}
roll_back() {
    for path in "$OLD"/*; do
        [ -e "$path" ] || continue
        name=${path##*/}
        if [ -d "$path" ]; then
            if [ -e "$USB/$name" ]; then
                [ ! -e "$NEW/$name" ] && mv "$USB/$name" "$NEW/$name" || return 1
            fi
            mv "$path" "$USB/$name" || return 1
        else
            # Keep new/ complete, so that a retry after a failed restore can still finish.
            if [ ! -e "$NEW/$name" ]; then
                cp "$USB/$name" "$UPDATE/copy.tmp" && mv "$UPDATE/copy.tmp" "$NEW/$name" || return 1
            fi
            mv -f "$path" "$USB/$name" || return 1
        fi
    done
}

version=$(sed -n '1p' "$UPDATE/ready")
base=$(sed -n '2p' "$UPDATE/ready")
present=$(tr -d '\r' < "$USB/VERSION")
if [ "$present" != "$base" ] && [ "$present" != "$version" ]; then
    printf 'The USB drive now has version %s, not %s; discarding the update.\n' "$present" "$base"
    mv -f "$UPDATE/ready" "$UPDATE/failed"
    exit 1
fi
if apply && sync && rm -f "$UPDATE/ready"; then
    rm -rf "$NEW"
    sync
    printf 'Applied version %s.\n' "$version"
    exit 0
fi
printf 'Could not apply version %s; restoring the previous files.\n' "$version"
if roll_back; then
    mv -f "$UPDATE/ready" "$UPDATE/failed"
    printf 'Previous version restored.\n'
else
    printf 'Restore incomplete; the update is retried at the next start.\n'
fi
sync
exit 1
