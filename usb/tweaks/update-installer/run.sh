#!/bin/sh
# Check GitHub for a newer release and stage it on the USB drive.
set -u
SELF=$(readlink -f "$0") || exit 1
HERE=$(dirname "$SELF")
ROOT=$(CDPATH= cd "$HERE/../.." && pwd) || exit 1
USER_SOURCES="$ROOT/user/update-installer/sources"
TAB=$(printf '\t')
UPDATE="$ROOT/update"
UPDATE_MIN_KB=65536

case "${1:-}" in
    ''|-h|--help) printf 'Usage: sh run.sh <run|status|settings> [source=<id>] [mode=download|check|replace]\n'; exit 0 ;;
    status|settings) [ "$#" = 1 ] || { printf 'Unexpected arguments for %s.\n' "$1" >&2; exit 1; } ;;
    run) ;;
    *) printf 'Unsupported action. Use run, status or settings.\n' >&2; exit 1 ;;
esac
ACTION=$1; shift

. "$ROOT/lib/manifest.sh" || exit 1
. "$ROOT/lib/report.sh" || exit 1
. "$ROOT/lib/version.sh" || exit 1
. "$ROOT/lib/export.sh" || exit 1
. "$HERE/fetch.sh" || exit 1
mzd_manifest_load "$HERE/manifest.conf" || exit 1

update_repository() {
    awk '
        {sub(/\r$/, "")}
        /^repository=[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/ {if (++seen == 1) value = substr($0, 12); next}
        {bad = 1}
        END {if (bad || seen != 1) exit 1; print value}
    ' "$1"
}
# One line per source: ID, repository, public key file.
update_sources() {
    repository=$(update_repository "$HERE/assets/source.conf") || return 1
    printf 'official\t%s\t%s\n' "$repository" "$HERE/assets/release-key.pem"
    for source_file in "$USER_SOURCES"/*.conf; do
        [ -f "$source_file" ] && [ ! -L "$source_file" ] || continue
        source_id=${source_file##*/}; source_id=${source_id%.conf}
        case "$source_id" in official|[!a-z0-9]*|*[!a-z0-9_-]*) continue ;; esac
        [ "${#source_id}" -le 32 ] && repository=$(update_repository "$source_file") || continue
        printf '%s\t%s\t%s\n' "$source_id" "$repository" "$USER_SOURCES/$source_id.pem"
    done | head -n 32
}
# The default is the first source that has a key, because only that one can install.
update_source_settings() {
    update_sources | while IFS="$TAB" read -r source_id repository key; do
        usable=0; ! mzd_asset_readable "$key" || usable=1
        printf '%s\t%s\t%s\n' "$source_id" "$repository" "$usable"
    done | awk '
        NR == 1 {options = $1; labels = $2}
        NR > 1 {options = options " " $1; labels = labels "|" $2}
        NR == 1 || ($3 && !usable) {first = $1}
        $3 {usable = 1}
        END {
            if (!NR) exit 1
            print "setting.source.options=" options
            print "setting.source.labels=" labels
            print "setting.source.default=" first
        }
    '
}
update_any_key() {
    update_sources | {
        while IFS="$TAB" read -r source_id repository key; do ! mzd_asset_readable "$key" || exit 0; done
        exit 1
    }
}
update_ready_check() {
    mzd_export_mount || return 1
    for tool in openssl unzip route stat df awk; do
        command -v "$tool" >/dev/null 2>&1 || { printf 'Required tool is missing: %s\n' "$tool" >&2; return 1; }
    done
    openssl_version=$(openssl version 2>/dev/null)
    update_openssl_supported "$openssl_version" || {
        printf 'GitHub needs TLS 1.2, which this car does not have (%s). Update the USB drive on a computer.\n' "${openssl_version:-unknown OpenSSL}" >&2
        return 1
    }
}

if [ "$ACTION" = settings ]; then update_source_settings; exit $?; fi
if [ "$ACTION" = status ]; then
    update_repository "$HERE/assets/source.conf" >/dev/null || { printf 'Invalid update source configuration.\n' >&2; exit 1; }
    if reason=$(update_ready_check 2>&1) && { update_any_key || { reason='No update source has a signing key, so updates cannot be verified.'; false; }; }; then
        printf 'uninstalled\n'
    else printf 'unavailable\n'; printf '%s\n' "$reason" >&2; fi
    exit 0
fi

UPDATE_TMP=$(mktemp -d /tmp/mzd-update-installer.XXXXXX) || exit 1
UPDATE_CHILD=''
update_cleanup() {
    [ -z "$UPDATE_CHILD" ] || kill "$UPDATE_CHILD" 2>/dev/null || :
    rm -rf "$UPDATE_TMP" "$UPDATE/download" || :
}
trap update_cleanup 0
trap 'exit 1' INT TERM

. "$ROOT/lib/settings.sh" || exit 1
update_source_settings > "$UPDATE_TMP/live" || { printf 'Invalid update source configuration.\n' >&2; exit 1; }
MZD_SETTINGS_LIVE="$UPDATE_TMP/live"; export MZD_SETTINGS_LIVE
if [ -z "${MZD_SETTINGS_FILE:-}" ]; then
    mzd_settings_normalize "$HERE/manifest.conf" "$@" > "$UPDATE_TMP/settings" || exit 1
    MZD_SETTINGS_FILE="$UPDATE_TMP/settings"; export MZD_SETTINGS_FILE
else
    [ "$#" = 0 ] || { printf 'Values already supplied by the controller.\n' >&2; exit 1; }
fi
mzd_settings_check "$HERE/manifest.conf" "$MZD_SETTINGS_FILE" || exit 1
MODE=$(mzd_setting mode) || exit 1
SOURCE=$(mzd_setting source) || exit 1
update_sources | awk -F"$TAB" -v want="$SOURCE" '$1 == want {print $2; print $3}' > "$UPDATE_TMP/source" || exit 1
REPOSITORY=$(sed -n '1p' "$UPDATE_TMP/source"); KEY=$(sed -n '2p' "$UPDATE_TMP/source")
[ -n "$REPOSITORY" ] || { printf 'The selected update source no longer exists.\n' >&2; exit 1; }
update_ready_check || exit 1

mzd_begin "$SELF" "$ID" update_cleanup
mzd_report_start
printf '%s\nRepository: %s\n' "$openssl_version" "$REPOSITORY"

# Runs a step with its stderr captured, so that the reason reaches the result dialog.
update_step() {
    "$@" 2> "$UPDATE_TMP/reason"
    step_code=$?
    [ "$step_code" = 0 ] || [ "$step_code" = 4 ] || mzd_fail "$(cat "$UPDATE_TMP/reason")"
    return "$step_code"
}

CURRENT=$(mzd_installer_version "$ROOT")
[ "$CURRENT" != unknown ] || mzd_fail 'The VERSION file on this USB drive is missing or invalid.'
route -n | awk '$1 == "0.0.0.0" {found=1} END {exit !found}' ||
    mzd_fail 'The car has no internet connection. Join a Wi-Fi network or phone hotspot in the car settings. Wireless Android Auto and CarPlay can keep the Wi-Fi radio busy.'

mzd_export_progress 0 0 'Checking for updates'
update_step update_latest_tag "$REPOSITORY" 'Checking for updates'
printf 'Current: %s, latest: %s\n' "$CURRENT" "$UPDATE_TAG"
if [ "$MODE" != replace ] && ! update_is_newer "$UPDATE_TAG" "$CURRENT"; then
    MZD_SUCCESS="Nothing newer in $REPOSITORY: it has $UPDATE_TAG and this USB drive has $CURRENT."; exit 0
fi
if [ "$(sed -n '1p' "$UPDATE/ready" 2>/dev/null)" = "$UPDATE_TAG" ] &&
    [ "$(sed -n '3p' "$UPDATE/ready")" = "$REPOSITORY" ]; then
    MZD_SUCCESS="Version $UPDATE_TAG is already downloaded. Select Exit to apply it."; exit 0
fi
if [ "$MODE" = check ]; then
    MZD_SUCCESS="Version $UPDATE_TAG is available in $REPOSITORY (this USB drive has $CURRENT). Choose Download if newer to get it."; exit 0
fi

mzd_asset_readable "$KEY" || mzd_fail "There is no signing key for $REPOSITORY, so its releases cannot be verified. Nothing was changed."
free_kb=$(df -Pk "$ROOT" | awk 'NR == 2 {print $4}')
case "$free_kb" in ''|*[!0-9]*) mzd_fail 'Cannot determine USB free space.' ;; esac
[ "$free_kb" -ge "$UPDATE_MIN_KB" ] || mzd_fail "Not enough free space on the USB drive (need $((UPDATE_MIN_KB / 1024)) MB)."

rm -f "$UPDATE/ready" && rm -rf "$UPDATE/download" "$UPDATE/new" "$UPDATE/failed" &&
    mkdir -p "$UPDATE/download" "$UPDATE/new" || mzd_fail 'Cannot write to the USB drive.'
archive="$UPDATE/download/release.zip"
url="https://github.com/$REPOSITORY/releases/download/$UPDATE_TAG/mzd-v74-tweaks-$UPDATE_TAG.zip"
update_step update_fetch "$url.sig" "$archive.sig" 'Downloading the signature' ||
    mzd_fail "Version $UPDATE_TAG has no signature, so it cannot be installed from the car. Download it on a computer."
update_step update_fetch "$url" "$archive" "Downloading version $UPDATE_TAG" ||
    mzd_fail "Version $UPDATE_TAG has no installer package."

mzd_export_progress 0 0 'Verifying the download'
openssl dgst -sha256 -verify "$KEY" -signature "$archive.sig" "$archive" ||
    mzd_fail "The download is not signed with the key for $REPOSITORY. Nothing was changed."
mzd_export_progress 0 0 'Unpacking the update'
unzip -q -o "$archive" -d "$UPDATE/new" || mzd_fail 'Could not unpack the update. Nothing was changed.'
[ "$(mzd_installer_version "$UPDATE/new")" = "$UPDATE_TAG" ] ||
    mzd_fail 'The package does not contain the announced version. Nothing was changed.'
for name in autorun.sh installer.sh; do
    [ -f "$UPDATE/new/$name" ] || mzd_fail "The package is missing $name. Nothing was changed."
done
for name in lib tweaks ui; do
    [ -d "$UPDATE/new/$name" ] || mzd_fail "The package is missing $name. Nothing was changed."
done
rm -rf "$UPDATE/old" && mkdir "$UPDATE/old" && cp "$ROOT/lib/update-apply.sh" "$UPDATE/apply.sh" && sync ||
    mzd_fail 'Could not prepare the update on the USB drive.'
printf '%s\n%s\n%s\n' "$UPDATE_TAG" "$CURRENT" "$REPOSITORY" > "$UPDATE/ready.next" && mv "$UPDATE/ready.next" "$UPDATE/ready" && sync ||
    mzd_fail 'Could not prepare the update on the USB drive.'
mzd_export_progress 1 1 'Update ready'
MZD_SUCCESS="Version $UPDATE_TAG is ready. Select Exit to apply it; the installer then opens again. Do not unplug the USB drive until it does."
