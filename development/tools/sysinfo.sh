#!/bin/sh
# Standalone CMU hardware and health collector.
# Read-only on the CMU. With Wi-Fi connected it also opens two HTTPS connections
# to GitHub to record what TLS the CMU can negotiate. Writes to $USB_MOUNT/sysinfo/ when $USB_MOUNT is set,
# otherwise to the mounted sd[a-z][0-9]* USB drive containing this script, or
# /tmp/sysinfo/ when not run from a mounted USB drive. Remounts a USB stick
# read-write only if it is mounted read-only, restoring that state on exit.
# Needs root and BusyBox 1.19 applets (timeout -t). No set -e: a collector
# must continue past failing probes and report each reason inline.
set -u

PROC_MOUNTS=${PROC_MOUNTS:-/proc/mounts}
SMDB_BIN=/jci/smdb/smdb-read
OPERA_BIN=${OPERA_BIN:-/jci/opera/opera}
SMDB_LD_PATH=/jci/lib:/usr/lib:/lib
DTC_RE='dtc|(^|[^0-9a-z])[bcpu][0-3][0-9a-f]{3}([^0-9a-z]|$)'
SMDB_HIGHLIGHT_RE='=== SMDB:|volt|batt|soc|odo|dist|dstnc|tot|mile|dtc|fault|istop|i_stop|eloop|oil|fuel|temp|eng|speed|rpm|gear'

REMOUNTED=0

is_usb_mount_candidate() {
    case "$2" in
        rootfs|tmpfs|ramfs|proc|sysfs|devtmpfs|devpts|cgroup|debugfs|securityfs)
            return 1 ;;
    esac
    case "$1" in
        /tmp/mnt/sd[a-z][0-9]*|/mnt/sd[a-z][0-9]*|*/sd[a-z][0-9]*)
            return 0 ;;
    esac
    return 1
}

detect_script_usb_mount() {
    [ -r "$PROC_MOUNTS" ] || return 0
    self=$(readlink -f "$0" 2>/dev/null || printf '%s\n' "$0")
    case "$self" in
        /*) ;;
        *)
            if [ -n "${PWD:-}" ] && [ -e "$PWD/${self#./}" ]; then
                self="$PWD/${self#./}"
            fi
            ;;
    esac
    [ -f "$self" ] || return 0
    mp=$(dirname "$self")
    while [ "$mp" != / ] && [ "$mp" != . ]; do
        fs=$(awk -v mp="$mp" '$2 == mp { print $3; exit }' "$PROC_MOUNTS")
        if [ -n "$fs" ]; then
            if is_usb_mount_candidate "$mp" "$fs"; then
                printf '%s\n' "$mp"
                return 0
            fi
            break
        fi
        mp=$(dirname "$mp")
    done
}

mount_opts=''
if [ -n "${USB_MOUNT:-}" ]; then
    while [ "${USB_MOUNT%/}" != "$USB_MOUNT" ] && [ "$USB_MOUNT" != / ]; do
        USB_MOUNT=${USB_MOUNT%/}
    done
    if [ ! -r "$PROC_MOUNTS" ]; then
        printf '%s is unreadable.\n' "$PROC_MOUNTS" >&2
        exit 1
    fi
    mount_opts=$(awk -v mp="$USB_MOUNT" '$2 == mp { print $4; exit }' "$PROC_MOUNTS")
    if [ -z "$mount_opts" ]; then
        printf '%s is not mounted.\n' "$USB_MOUNT" >&2
        exit 1
    fi
    OUT_BASE=$USB_MOUNT
else
    USB_MOUNT=$(detect_script_usb_mount)
    if [ -n "$USB_MOUNT" ]; then
        mount_opts=$(awk -v mp="$USB_MOUNT" '$2 == mp { print $4; exit }' "$PROC_MOUNTS")
        OUT_BASE=$USB_MOUNT
    else
        OUT_BASE=/tmp
    fi
fi

OUT="$OUT_BASE/sysinfo"
REPORT="$OUT/sysinfo.txt"
SMDB_DUMP="$OUT/smdb-dump.txt"
DMESG_LOG="$OUT/dmesg-full.log"
VERSIONS="$OUT/versions.md"
LIB_DIRS=${LIB_DIRS:-/lib /usr/lib /jci/lib}
BIN_DIRS=${BIN_DIRS:-/bin /sbin /usr/bin /usr/sbin}

restore_ro() {
    [ "$REMOUNTED" = 1 ] || return 0
    sync
    if mount -o ro,remount "$USB_MOUNT"; then
        REMOUNTED=0
    else
        printf 'WARNING: failed to remount %s read-only; it is still read-write, do not remove the USB stick.\n' "$USB_MOUNT" >&2
        return 1
    fi
}

trap 'restore_ro; exit 130' INT TERM HUP

if [ -n "$USB_MOUNT" ]; then
    case ",$mount_opts," in
        *,ro,*)
            mount -o rw,remount "$USB_MOUNT" || {
                printf 'Failed to remount %s read-write.\n' "$USB_MOUNT" >&2
                exit 1
            }
            REMOUNTED=1
            ;;
    esac
fi

mkdir -p "$OUT" || {
    printf 'Failed to create output directory %s.\n' "$OUT" >&2
    restore_ro
    exit 1
}

if command -v timeout >/dev/null 2>&1 && timeout -t 1 true >/dev/null 2>&1; then
    HAVE_TIMEOUT=1
else
    HAVE_TIMEOUT=0
fi

# run_t SECONDS CMD...: BusyBox "timeout -t" when it works, otherwise no limit.
run_t() {
    secs=$1; shift
    if [ "$HAVE_TIMEOUT" = 1 ]; then
        timeout -t "$secs" "$@"
    else
        "$@"
    fi
}

section() {
    printf '\n=== %s ===\n' "$*"
}

mask_mac() {
    sed 's/\([0-9A-Fa-f][0-9A-Fa-f]:\)\{5\}[0-9A-Fa-f][0-9A-Fa-f]/XX:XX:XX:XX:XX:XX/g'
}

# read_node PATH: print "PATH: value" or the reason it is unavailable.
read_node() {
    if [ ! -e "$1" ]; then
        printf '%s: unavailable (missing)\n' "$1"
    elif node_val=$(cat "$1" 2>&1); then
        printf '%s: %s\n' "$1" "$node_val"
    else
        printf '%s: unavailable (read failed: %s)\n' "$1" "$node_val"
    fi
}

# dmesg_grep ERE: filter the captured dmesg, distinguishing failure from no match.
dmesg_grep() {
    if [ "$DMESG_OK" != 1 ]; then
        printf 'dmesg unavailable (%s)\n' "$DMESG_ERR"
    else
        grep -iE "$1" "$DMESG_LOG" | mask_mac | grep . || printf '(no matches)\n'
    fi
}

# smdb_num NAMESPACE KEY: sets SMDB_VAL (decimal, no leading zeros) or SMDB_ERR.
smdb_num() {
    SMDB_VAL=''; SMDB_ERR=''
    if [ ! -e "$SMDB_BIN" ]; then
        SMDB_ERR="$SMDB_BIN missing"; return 1
    elif [ ! -x "$SMDB_BIN" ]; then
        SMDB_ERR="$SMDB_BIN not executable"; return 1
    fi
    smdb_out=$(LD_LIBRARY_PATH="$SMDB_LD_PATH" run_t 2 "$SMDB_BIN" -n "$1" -e "$2" 2>&1)
    smdb_rc=$?
    smdb_out=$(printf '%s' "$smdb_out" | tr -d '\r')
    if [ "$smdb_rc" -ne 0 ]; then
        SMDB_ERR="smdb-read exit $smdb_rc: $(printf '%s' "$smdb_out" | head -n 1)"
        return 1
    fi
    case "$smdb_out" in
        '') SMDB_ERR='empty output'; return 1 ;;
        *'
'*) SMDB_ERR='multi-line output'; return 1 ;;
        *[!0-9]*) SMDB_ERR="non-numeric output '$smdb_out'"; return 1 ;;
    esac
    SMDB_VAL=$(printf '%s' "$smdb_out" | sed 's/^0*\([0-9]\)/\1/')
}

# smdb_show LABEL NS KEY MAX_VALID FORMAT_AWK_EXPR UNIT
# MAX_VALID is the highest valid raw value; larger values are CAN "no signal" codes.
smdb_show() {
    if ! smdb_num "$2" "$3"; then
        printf '%s: unavailable (%s)\n' "$1" "$SMDB_ERR"
    elif [ "$SMDB_VAL" -gt "$4" ]; then
        printf '%s: unavailable (raw=%s above valid max %s)\n' "$1" "$SMDB_VAL" "$4"
    else
        printf '%s: %s %s (raw=%s)\n' "$1" \
            "$(awk -v v="$SMDB_VAL" "BEGIN { printf \"$5\", $6 }")" "$7" "$SMDB_VAL"
    fi
}

smdb_dump_ns() {
    printf '=== SMDB: %s ===\n' "$1"
    LD_LIBRARY_PATH="$SMDB_LD_PATH" run_t 3 "$SMDB_BIN" -v -n "$1" 2>&1
    dump_rc=$?
    [ "$dump_rc" -eq 0 ] || printf '=== SMDB: %s FAILED (exit %s; 124/143 = timeout) ===\n' "$1" "$dump_rc"
    printf '\n'
}

dbus_query() {
    sock=$1; dest=$2; path=$3; method=$4
    run_t 2 dbus-send --address="unix:path=$sock" --type=method_call \
        --print-reply --reply-timeout=1000 --dest="$dest" "$path" "$method" 2>&1
    dbus_rc=$?
    [ "$dbus_rc" -eq 0 ] || printf '(dbus-send failed, exit %s; 124/143 = timeout)\n' "$dbus_rc"
}

table() {
    printf '\n## %s\n\n| %s | %s |\n| --- | --- |\n' "$1" "$2" "$3"
}

row() {
    row_value=$(printf '%s' "$2" | tr '|\n\r\t' '/   ' | mask_mac)
    printf '| %s | %s |\n' "$1" "${row_value:-(no output)}"
}

# capture CMD...: sets CAPTURED to the output, or to the reason there is none.
capture() {
    CAPTURED=$(run_t 5 "$@" </dev/null 2>&1)
    capture_rc=$?
    [ -n "$CAPTURED" ] || CAPTURED="no output (exit $capture_rc)"
}

# program NAME [MATCH VERSION_ARG...]: without VERSION_ARG the program is located but never started.
program() {
    name=$1
    found=$(command -v "$name" 2>/dev/null)
    if [ -z "$found" ]; then
        row "\`$name\`" 'not installed'
        return
    fi
    real=$(readlink -f "$found" 2>/dev/null)
    case "$real" in
        */busybox) row "\`$name\`" 'BusyBox applet'; return ;;
    esac
    if [ "$#" -lt 3 ]; then
        row "\`$name\`" "installed (\`${real:-$found}\`), version not queried"
        return
    fi
    match=$2; shift 2
    capture "$found" "$@"
    row "\`$name\`" "$(printf '%s\n' "$CAPTURED" | awk -v want="$match" '
        NF && first == "" { first = $0 }
        NF && !hit && index($0, want) { first = $0; hit = 1 }
        END { print substr(first, 1, 200) }')"
}

library() {
    lib_found=''
    for lib_dir in $LIB_DIRS; do
        for lib_file in "$lib_dir/$1".so "$lib_dir/$1".so.* "$lib_dir/$1"-[0-9]*.so; do
            [ -e "$lib_file" ] || continue
            case "$lib_file" in *.py) continue ;; esac
            lib_real=$(readlink -f "$lib_file")
            case " $lib_found " in
                *" $lib_real "*) ;;
                *) lib_found="${lib_found:+$lib_found }$lib_real" ;;
            esac
        done
    done
    row "\`$1\`" "${lib_found:-not found}"
}

find_library() {
    for lib_dir in $LIB_DIRS; do
        [ ! -e "$lib_dir/$1" ] || { printf '%s\n' "$lib_dir/$1"; return; }
    done
}

# newest_symbol PREFIX LIBRARY: the newest symbol version a shim or program may require.
newest_symbol() {
    symbol_file=$(find_library "$2")
    [ -n "$symbol_file" ] || { row "Newest \`$1\` in \`$2\`" 'library not found'; return; }
    row "Newest \`$1\` in \`$2\`" "$(strings "$symbol_file" | awk -v prefix="$1" '
        index($0, prefix) == 1 {
            version = substr($0, length(prefix) + 1)
            if (version !~ /^[0-9]+(\.[0-9]+)*$/) next
            split(version, part, ".")
            rank = part[1] * 1000000 + part[2] * 1000 + part[3]
            if (rank > best) { best = rank; newest = version }
        }
        END { print newest == "" ? "none found" : prefix newest }')"
}

openssl_details() {
    command -v openssl >/dev/null 2>&1 || { row 'OpenSSL' 'not installed'; return; }
    crypto_file=$(find_library libcrypto.so.1.0.0)
    if [ -n "$crypto_file" ]; then
        row "Version inside \`$crypto_file\`" "$(strings "$crypto_file" |
            grep -o 'OpenSSL [0-9][0-9.a-z]*  *[0-9]* [A-Z][a-z]* [0-9]*' | head -n 1)"
    fi
    capture openssl s_client -help
    for option in -tls1_1 -tls1_2 -servername; do
        case "$CAPTURED" in
            *"$option"*) row "\`s_client $option\`" yes ;;
            *) row "\`s_client $option\`" no ;;
        esac
    done
    capture openssl ciphers
    row 'AES-GCM ciphers' "$(printf '%s\n' "$CAPTURED" | tr ':' '\n' | grep -c GCM)"
    if printf x | run_t 5 openssl dgst -sha256 >/dev/null 2>&1; then
        row 'SHA-256 digests' yes
    else
        row 'SHA-256 digests' no
    fi
}

curl_details() {
    command -v curl >/dev/null 2>&1 || return 0
    capture curl --version
    for field in Protocols Features; do
        row "\`curl\` $field" "$(printf '%s\n' "$CAPTURED" | awk -v want="$field:" '
            index($0, want) == 1 { print substr($0, length(want) + 2) }')"
    done
}

lua_module() {
    command -v lua >/dev/null 2>&1 || return 0
    capture lua -e "local ok, m = pcall(require, '$1'); print(ok and tostring(type(m) == 'table' and (m._VERSION or m.version) or 'installed, no version') or 'not installed')"
    row "Lua module \`$1\`" "$CAPTURED"
}

mount_row() {
    row "$1" "$(awk -v mp="$2" '$2 == mp { value = $3 ", " $4 } END { print value == "" ? "not a separate mount" : value }' "$PROC_MOUNTS" 2>&1)"
}

github_host() {
    CAPTURED=$(printf 'HEAD / HTTP/1.0\r\nHost: %s\r\n\r\n' "$1" |
        run_t 20 openssl s_client -connect "$1:443" -servername "$1" -ign_eof 2>&1)
    row "$1" "$(printf '%s\n' "$CAPTURED" | awk '
        { gsub(/\r/, "") }
        /^HTTP\// && !http { http = 1; out = out $0 "; " }
        /^ *Protocol *:/ && !proto { proto = 1; sub(/^ *Protocol *: */, ""); out = out $0 "; " }
        /^ *Cipher *:/ && !cipher { cipher = 1; sub(/^ *Cipher *: */, ""); out = out $0 "; " }
        /error:|errno|unknown option|not found/ && !err { err = 1; out = out substr($0, 1, 160) "; " }
        NF { last = $0 }
        END { sub(/; $/, "", out); print out == "" ? "failed: " substr(last, 1, 160) : out }')"
}

write_versions() {
    printf '# CMU software versions\n\n'
    printf 'Written by `sysinfo.sh`. It has no serial numbers, addresses or network names, but read it before sharing.\n'

    table 'System' 'Item' 'Value'
    row 'Firmware' "$(awk -F'"' '/^JCI_SW_VER=/ { ver = $2 } /^JCI_SW_VER_PATCH=/ { patch = $2 }
        END { print ver " " patch }' /jci/version.ini 2>&1)"
    row 'OS build' "$(awk -F'"' '/^JCI_BUILD_SERVER_OS_TARG=/ { print $2 }' /jci/version.ini 2>&1)"
    row 'Kernel' "$(uname -srm 2>&1)"
    row 'CPU' "$(awk -F': *' '/^(Processor|model name)/ && !cpu { cpu = $2 } /^Features/ && !features { features = $2 }
        END { print cpu "; " features }' /proc/cpuinfo 2>&1)"
    row 'Memory' "$(awk '/^MemTotal:/ { print $2 " " $3 }' /proc/meminfo 2>&1)"
    row 'File systems' "$(awk '{ printf "%s ", $NF }' /proc/filesystems 2>&1)"
    if [ -e /proc/config.gz ]; then row 'Kernel configuration' '/proc/config.gz'; else row 'Kernel configuration' 'not available'; fi
    row 'BusyBox' "$(busybox 2>&1 | head -n 1)"
    row 'PATH' "$PATH"

    table 'Programs' 'Program' 'Version'
    program openssl OpenSSL version
    program curl curl --version
    program wget Wget --version
    program ssh OpenSSH -V
    program sshd OpenSSH -V
    program unzip UnZip -v
    program zip 'This is Zip' -v
    program lua Lua -v
    program luac Lua -v
    program sqlite3 3. -version
    program strace strace -V
    program gdbserver gdbserver --version
    program dbus-daemon Daemon --version
    program ip iproute2 -V
    program tc iproute2 -V
    program iptables iptables --version
    program iw iw --version
    program iwconfig Wireless --version
    program wpa_supplicant wpa_supplicant -v
    program wpa_cli wpa_cli -v
    program hostapd hostapd -v
    program dnsmasq Dnsmasq --version
    program dhcpcd dhcpcd --version
    program udhcpd
    program pppd pppd --version
    program udevadm '' --version
    program syslog-ng syslog-ng --version
    program gst-launch-0.10 GStreamer --version
    program gst-inspect-0.10 GStreamer --version
    program aplay aplay --version
    program fbset
    program i2cget i2cget -V
    program e2fsck e2fsck -V
    program tune2fs tune2fs
    program nandwrite nandwrite --version
    program bluetoothd
    program weston
    program Xorg
    program python Python --version
    program perl perl --version
    if [ -r "$OPERA_BIN" ]; then
        row "\`$OPERA_BIN\`" "$(strings "$OPERA_BIN" | grep -o 'Opera 1[0-9][.][0-9]*' | head -n 1)"
    else
        row "\`$OPERA_BIN\`" 'not installed'
    fi

    table 'Program features' 'Feature' 'Value'
    openssl_details
    curl_details
    lua_module socket
    lua_module posix
    lua_module ssl
    lua_module cjson
    lua_module lsqlite3

    table 'Libraries' 'Library' 'Installed files'
    for lib_name in libc libpthread libstdc++ libgcc_s libssl libcrypto libgnutls libcurl libz libbz2 liblzma \
        libsqlite3 libdbus-1 libglib-2.0 libxml2 libexpat liblua libgstreamer-0.10 libasound libbluetooth \
        libnl libusb-1.0 libudev libwayland-client libEGL libGLESv2 libfreetype libpng libpng12 libjpeg; do
        library "$lib_name"
    done
    newest_symbol GLIBC_ libc.so.6
    newest_symbol GLIBCXX_ libstdc++.so.6
    newest_symbol CXXABI_ libstdc++.so.6

    table 'Storage' 'Location' 'Type and options'
    mount_row '`/`' /
    mount_row '`/tmp`' /tmp
    mount_row '`/data_persist`' /data_persist
    [ -z "$USB_MOUNT" ] || mount_row 'USB stick' "$USB_MOUNT"
    for space_dir in / /tmp /data_persist; do
        row "Free space for \`$space_dir\`" "$(df -k "$space_dir" 2>/dev/null | awk 'NR > 1 { free = $(NF - 2) } END { print free == "" ? "unknown" : free " KiB" }')"
    done

    printf '\n## All programs outside BusyBox\n'
    for bin_dir in $BIN_DIRS; do
        printf '\n%s:\n\n```text\n' "$bin_dir"
        find "$bin_dir" -type f 2>/dev/null | awk -F/ '{ print $NF }' | sort | tr '\n' ' '
        printf '\n```\n'
    done
}

write_network() {
    table 'GitHub access' 'Check' 'Result'
    row 'Interfaces with an IPv4 address' "$(ifconfig 2>/dev/null | awk '
        /^[^ \t]/ { name = $1; sub(/:$/, "", name) }
        /inet / && name != "lo" { names = names name " " }
        END { print names == "" ? "none" : names }')"
    route_dev=$(route -n 2>/dev/null | awk '$1 == "0.0.0.0" { print $NF; exit }')
    if [ -z "$route_dev" ]; then
        # A default route can sit in a policy table, which "route" does not show.
        route_dev=$(ip route show table all 2>/dev/null |
            awk '$1 == "default" { for (i = 2; i < NF; i++) if ($i == "dev" && $(i + 1) != "lo") { print $(i + 1); exit } }')
    fi
    if [ -z "$route_dev" ]; then
        row 'Internet connection' 'no default route; join Wi-Fi and run again'
        return
    fi
    row 'Default route' "$route_dev"
    command -v openssl >/dev/null 2>&1 || return 0
    github_host github.com
    github_host release-assets.githubusercontent.com
}

write_versions > "$VERSIONS" 2>&1
versions_wr=$?

# Capture dmesg once; every dmesg section filters this copy.
if dmesg > "$DMESG_LOG" 2>&1; then
    DMESG_OK=1; DMESG_ERR=''
else
    DMESG_OK=0; DMESG_ERR="dmesg exit $?: $(head -n 1 "$DMESG_LOG" 2>/dev/null)"
fi

# Dump full SMDB vehicle tables first so sysinfo.txt can grep highlights from them.
if [ ! -e "$SMDB_BIN" ]; then
    printf 'smdb-read not found at %s\n' "$SMDB_BIN" > "$SMDB_DUMP"
elif [ ! -x "$SMDB_BIN" ]; then
    printf 'smdb-read at %s is not executable\n' "$SMDB_BIN" > "$SMDB_DUMP"
else
    {
        for ns in vdm_vdt_current_data vdm vdm_vdt_history_data vdm_history_data; do
            smdb_dump_ns "$ns"
        done
    } > "$SMDB_DUMP" 2>&1
fi
dump_wr=$?

{
    printf 'PRIVACY: this report can contain device identifiers and vehicle data (MAC addresses are masked here, but\n'
    printf 'smdb-dump.txt and dmesg-full.log are raw). Do not publish them.\n'
    [ "$HAVE_TIMEOUT" = 1 ] || printf 'NOTE: BusyBox "timeout -t" unavailable; probes run without time limits.\n'

    # --- Baseline: CPU, part number, wl12xx ---
    section 'CPUINFO'
    cat /proc/cpuinfo 2>&1

    section 'PART_NUMBER'
    if [ -r /jci/version.ini ]; then
        grep PART_NUMBER /jci/version.ini || printf '(PART_NUMBER not present in /jci/version.ini)\n'
    else
        printf '/jci/version.ini not readable\n'
    fi

    section 'DMESG WL12XX'
    dmesg_grep wl12xx

    # --- 1. CMU Identity, Firmware & Board Strapping ---
    section 'VERSION.INI'
    if [ -r /jci/version.ini ]; then
        cat /jci/version.ini 2>&1
    else
        printf '/jci/version.ini not readable\n'
    fi

    section 'KERNEL & CMDLINE'
    uname -a 2>&1
    cat /proc/cmdline 2>&1

    section 'BOARD STRAPPING (raw GPIO values)'
    read_node /sys/class/gpio/DI_TP1056/value
    read_node /sys/class/gpio/DI_TP1029/value

    section 'RTC CLOCK'
    read_node /sys/class/rtc/rtc0/date
    read_node /sys/class/rtc/rtc0/time
    read_node /sys/class/rtc/rtc0/since_epoch

    # --- 2. Hardware & Peripherals ---
    section 'USB DEVICES'
    if command -v lsusb >/dev/null 2>&1; then
        lsusb 2>&1
    else
        printf 'lsusb not installed\n'
    fi
    usb_found=0
    for dev in /sys/bus/usb/devices/*; do
        [ -r "$dev/idVendor" ] || continue
        usb_found=1
        vid=$(cat "$dev/idVendor" 2>/dev/null)
        pid=$(cat "$dev/idProduct" 2>/dev/null)
        mfg=$(cat "$dev/manufacturer" 2>/dev/null)
        prod=$(cat "$dev/product" 2>/dev/null)
        printf '%s  %s:%s  %s %s\n' "$(basename "$dev")" "${vid:-n/a}" "${pid:-n/a}" "${mfg:-n/a}" "${prod:-n/a}"
    done
    [ "$usb_found" = 1 ] || printf 'No USB devices found under /sys/bus/usb/devices\n'

    section 'PARTITIONS & MTD'
    cat /proc/partitions 2>&1
    if [ -r /proc/mtd ]; then
        printf '\n--- /proc/mtd ---\n'
        cat /proc/mtd 2>&1
    fi

    section 'EMMC / MMC HARDWARE & HEALTH'
    mmc_found=0
    for blk in /sys/block/mmcblk*; do
        [ -d "$blk/device" ] || continue
        mmc_found=1
        printf -- '--- %s ---\n' "$(basename "$blk")"
        for attr in name manfid oemid hwrev fwrev date life_time pre_eol_info; do
            read_node "$blk/device/$attr"
        done
    done
    [ "$mmc_found" = 1 ] || printf 'No mmcblk devices found under /sys/block\n'

    section 'DISPLAY / FRAMEBUFFER'
    if command -v fbset >/dev/null 2>&1; then
        fbset -i 2>&1
    else
        printf 'fbset not installed\n'
    fi
    for attr in modes virtual_size bits_per_pixel; do
        read_node "/sys/class/graphics/fb0/$attr"
    done

    section 'NETWORK, WIRELESS & KERNEL MODULES'
    ifconfig -a 2>&1 | mask_mac
    if [ -r /proc/net/wireless ]; then
        printf '\n--- /proc/net/wireless ---\n'
        cat /proc/net/wireless 2>&1
    fi
    printf '\n--- lsmod ---\n'
    lsmod 2>&1

    section 'DMESG HARDWARE (WIFI / BT / MMC / USB)'
    dmesg_grep 'wl12xx|wlan|wifi|(^|[^a-z])bt|blue|mmc|usb|hub'

    # --- 3. Device Health & Runtime Status ---
    section 'THERMAL SENSORS'
    tz_found=0
    for tz in /sys/class/thermal/thermal_zone*; do
        [ -d "$tz" ] || continue
        tz_found=1
        tz_type=$(cat "$tz/type" 2>/dev/null)
        if tz_temp=$(cat "$tz/temp" 2>&1); then :; else tz_temp="n/a (read failed: $tz_temp)"; fi
        printf '%s (%s): %s\n' "$(basename "$tz")" "${tz_type:-unknown}" "${tz_temp:-n/a (empty)}"
    done
    [ "$tz_found" = 1 ] || printf 'No thermal zones found under /sys/class/thermal\n'

    section 'CPU FREQUENCY & GOVERNOR'
    cpu_found=0
    for cpu in /sys/devices/system/cpu/cpu[0-9]*; do
        [ -d "$cpu/cpufreq" ] || continue
        cpu_found=1
        printf -- '--- %s ---\n' "$(basename "$cpu")"
        for attr in scaling_cur_freq scaling_min_freq scaling_max_freq scaling_governor; do
            read_node "$cpu/cpufreq/$attr"
        done
    done
    [ "$cpu_found" = 1 ] || printf 'No cpufreq nodes found under /sys/devices/system/cpu\n'

    section 'DATE, UPTIME & LOAD'
    date 2>&1
    uptime 2>&1
    cat /proc/uptime 2>&1
    cat /proc/loadavg 2>&1

    section 'MEMORY'
    free -m 2>&1
    printf '\n--- /proc/meminfo ---\n'
    cat /proc/meminfo 2>&1

    section 'FILESYSTEMS & MOUNTS'
    df -h 2>&1
    printf '\n--- df -i ---\n'
    df -i 2>&1
    printf '\n--- /proc/mounts ---\n'
    cat /proc/mounts 2>&1

    section 'WATCHDOG STATE'
    read_node '/sys/class/gpio/Watchdog Disable/value'

    section 'TOP PROCESSES'
    top -b -n 1 2>&1

    section 'DMESG HEALTH TRIAGE'
    dmesg_grep 'error|fail|warn|mmc|ext[234]|i/o|oom|killed|panic|oops|watchdog|thermal|throttl'

    # --- 4. Vehicle, Battery & Engine Stats (SMDB) ---
    section 'VEHICLE BATTERY, ENGINE & DRIVING STATS (SMDB)'
    if [ -x "$SMDB_BIN" ]; then
        smdb_show 'Battery SOC' vdm_vdt_current_data Battery_StateOfCharge 200 '%.1f' 'v / 2' '%'
        smdb_show 'Vehicle speed' vdm_vdt_current_data VehicleSpeed 65534 '%.2f' 'v / 100' 'km/h'
        smdb_show 'Engine speed' vdm_vdt_current_data EngineSpeed 65534 '%d' 'v * 2' 'RPM'
        smdb_show 'Engine load' vdm_vdt_current_data EngineLoad 100 '%d' 'v' '%'
        smdb_show 'Coolant temp' vdm_vdt_current_data EngClnt_Te_Actl 254 '%d' 'v - 40' 'C'
        smdb_show 'Intake air temp' vdm_vdt_current_data DR_IntakeAirTemp 254 '%d' 'v - 40' 'C'
        smdb_show 'Outside temp' vdm_vdt_current_data Out-CarTemperature 254 '%d' 'v - 40' 'C'
        smdb_show 'Fuel gauge (raw/184)' vdm_vdt_current_data FuelGaugePosition 255 '%.1f' '(v * 100 / 184 > 100) ? 100 : v * 100 / 184' '%'

        smdb_num vdm_vdt_current_data TransmChangeLeverPosition && lever_raw=$SMDB_VAL || lever_raw=''
        lever_err=$SMDB_ERR
        smdb_num vdm_vdt_current_data TransmissionGearPosition && gear_raw=$SMDB_VAL || gear_raw=''
        gear_err=$SMDB_ERR
        case "$lever_raw" in
            1) lever_str='P' ;;
            2) lever_str='R' ;;
            3) lever_str='N' ;;
            4) lever_str='D' ;;
            '') lever_str="unavailable ($lever_err)" ;;
            *) lever_str="unknown code" ;;
        esac
        printf 'Transmission: lever=%s (raw=%s), gear=%s\n' "$lever_str" "${lever_raw:-n/a}" "${gear_raw:-unavailable ($gear_err)}"

        smdb_show 'Drive distance (PID_Drv1Dstnc_curr)' vdm PID_Drv1Dstnc_curr 4294967294 '%.2f' 'v * 0.02' 'km'
        for item in \
            'Drive avg fuel economy:vdm:Drv1AvlFuelE:1000' \
            'Total avg fuel economy:vdm_vdt_history_data:TotAvlFuelE:1000' \
            'Cumulative avg fuel economy:vdm_history_data:HVD_CumAvgFuelEff_curr:10000'; do
            fe_label=${item%%:*}; item=${item#*:}
            fe_ns=${item%%:*}; item=${item#*:}
            fe_key=${item%%:*}; fe_num=${item#*:}
            if ! smdb_num "$fe_ns" "$fe_key"; then
                printf '%s: unavailable (%s)\n' "$fe_label" "$SMDB_ERR"
            elif [ "$SMDB_VAL" -eq 0 ]; then
                printf '%s: unavailable (raw=0, no fuel economy data)\n' "$fe_label"
            else
                printf '%s: %s L/100km (raw=%s)\n' "$fe_label" "$(awk -v v="$SMDB_VAL" -v n="$fe_num" 'BEGIN { printf "%.2f", n / v }')" "$SMDB_VAL"
            fi
        done

        printf '\n--- SMDB highlights (case-insensitive match on: %s) ---\n' "$SMDB_HIGHLIGHT_RE"
        grep -iE "$SMDB_HIGHLIGHT_RE" "$SMDB_DUMP" || printf '(no matches in %s)\n' "$SMDB_DUMP"
        printf '(Full SMDB dump saved to %s)\n' "$SMDB_DUMP"
    elif [ -e "$SMDB_BIN" ]; then
        printf 'smdb-read present but not executable at %s\n' "$SMDB_BIN"
    else
        printf 'smdb-read not found at %s\n' "$SMDB_BIN"
    fi

    section 'SMDB FILES / NAMESPACES'
    ls -la /jci/smdb /dev/shm 2>&1

    # --- 5. System State & DTC Diagnostics ---
    section 'DBUS SYSTEM STATE & DIAG INTROSPECTION'
    dbus_sock=''
    if [ -S /tmp/dbus_service_socket ]; then
        dbus_sock=/tmp/dbus_service_socket
    elif [ -S /tmp/dbus_hmi_socket ]; then
        dbus_sock=/tmp/dbus_hmi_socket
    fi
    if ! command -v dbus-send >/dev/null 2>&1; then
        printf 'dbus-send not installed\n'
    elif [ -z "$dbus_sock" ]; then
        printf 'No D-Bus socket at /tmp/dbus_service_socket or /tmp/dbus_hmi_socket\n'
    else
        printf 'Using socket %s\n' "$dbus_sock"
        printf -- '--- com.jci.blm.system GetCurrentSystemState ---\n'
        dbus_query "$dbus_sock" com.jci.blm.system /com/jci/blm/system com.jci.blmsystem.Interface.GetCurrentSystemState
        printf -- '--- com.jci.blm.system GetCurrentAccStatus ---\n'
        dbus_query "$dbus_sock" com.jci.blm.system /com/jci/blm/system com.jci.blmsystem.Interface.GetCurrentAccStatus
        printf -- '--- com.jci.vbs.diag Introspect ---\n'
        dbus_query "$dbus_sock" com.jci.vbs.diag /com/jci/vbs/diag org.freedesktop.DBus.Introspectable.Introspect
    fi

    section 'DTC / FAULT LOG SCAN (heuristic, DMESG & RUNNING LOGS)'
    printf -- '--- dmesg DTC/fault matches (last 100) ---\n'
    if [ "$DMESG_OK" = 1 ]; then
        grep -iE "$DTC_RE" "$DMESG_LOG" | tail -n 100 | mask_mac | grep . || printf '(no matches)\n'
    else
        printf 'dmesg unavailable (%s)\n' "$DMESG_ERR"
    fi
    if [ -d /var/log/running_log ]; then
        # Count only: running logs hold personal data and must not be copied into the report.
        dtc_count=$(grep -rciE "$DTC_RE" /var/log/running_log 2>&1 | awk -F: '{ n += $NF } END { print n + 0 }')
        printf -- '--- /var/log/running_log: %s matching lines (content not copied) ---\n' "$dtc_count"
    else
        printf -- '--- /var/log/running_log not present ---\n'
    fi
    printf 'Note: Full vehicle module DTCs (PCM/BCM/IC) and raw battery voltage/odometer may only be available over OBD-II (e.g. FORScan) if not exposed in CMU SMDB.\n'
} > "$REPORT" 2>&1
report_wr=$?

# Last, so a slow connection cannot cost the other results.
write_network >> "$VERSIONS" 2>&1 || versions_wr=1

rc=0
if [ "$dump_wr" -ne 0 ] || [ "$report_wr" -ne 0 ] || [ "$versions_wr" -ne 0 ] || [ ! -s "$REPORT" ]; then
    printf 'ERROR: failed to write complete output to %s (disk full or write error); results may be truncated.\n' "$OUT" >&2
    rc=1
fi

sync
restore_ro || rc=1
if [ "$rc" -eq 0 ]; then
    printf 'Saved to %s\n' "$OUT"
else
    printf 'Finished with errors; output in %s may be incomplete.\n' "$OUT" >&2
fi
exit "$rc"
