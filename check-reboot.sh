#!/usr/bin/env bash
#
# check-reboot.sh - Report whether this system needs a reboot.
#
# Exit codes:
#   0  No reboot required
#   1  Reboot required
#   2  The reboot state could not be determined reliably
#
# The reboot verdict is based on:
#   1. dnf5's needs-restarting reboot hint (authoritative for package updates)
#   2. The running kernel vs. the newest installed kernel-core
#
# Service/process/session information is advisory only and never changes
# the reboot verdict or the exit code.
#
# Requires Fedora with dnf5 and the needs-restarting plugin (dnf5-plugins).
# On other systems the script reports "unknown" rather than guessing.

set -uo pipefail

verbose=0

usage() {
    cat <<'EOF'
Usage: check-reboot.sh [-v|--verbose]

  -v, --verbose   Also list processes that need restarting and processes
                  still mapping replaced (deleted) libraries.
  -h, --help      Show this help.

Exit codes: 0 = no reboot, 1 = reboot required, 2 = unknown.
EOF
}

case "${1:-}" in
    -v|--verbose) verbose=1 ;;
    -h|--help)    usage; exit 0 ;;
    "")           ;;
    *)            echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
esac

# Prefer dnf5 explicitly. A separate dnf4 command may be present on Fedora.
if command -v dnf5 >/dev/null 2>&1; then
    DNF=dnf5
elif command -v dnf >/dev/null 2>&1; then
    DNF=dnf
else
    DNF=""
fi

have_python=0
if command -v python3 >/dev/null 2>&1; then
    have_python=1
fi

verdict="unknown"       # yes | no | unknown
reasons=()              # why the verdict is yes/unknown
notes=()                # caveats and extra information

# ---------------------------------------------------------------- dnf hint
dnf_state="unknown"
dnf_json=""
dnf_rc=0
dnf_unknown_msg=""

if [[ -n "$DNF" ]]; then
    # dnf exits 1 when a reboot is recommended; the JSON is still valid.
    dnf_json="$("$DNF" --quiet needs-restarting --json 2>/dev/null)" || dnf_rc=$?

    if grep -qE '"reboot_required"[[:space:]]*:[[:space:]]*true' <<<"$dnf_json"; then
        if (( dnf_rc == 0 || dnf_rc == 1 )); then
            dnf_state="yes"
        fi
    elif grep -qE '"reboot_required"[[:space:]]*:[[:space:]]*false' <<<"$dnf_json"; then
        if (( dnf_rc == 0 )); then
            dnf_state="no"
        fi
    fi
fi

case "$dnf_state" in
    yes)
        verdict="yes"
        reasons+=("dnf5 reports that updated core packages require a reboot")

        if (( have_python )); then
            mapfile -t dnf_packages < <(
                printf '%s' "$dnf_json" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    for pkg in (data[0].get("packages") or []):
        print(pkg)
except Exception:
    pass
' 2>/dev/null
            )
            if (( ${#dnf_packages[@]} )); then
                pkg_list="$(printf '%s, ' "${dnf_packages[@]}")"
                reasons+=("Packages updated since boot: ${pkg_list%, }")
            fi
        fi
        ;;
    no)
        verdict="no"
        ;;
    *)
        verdict="unknown"
        if [[ -z "$DNF" ]]; then
            dnf_unknown_msg="dnf/dnf5 is not installed, so the reboot hint could not be checked"
        else
            dnf_unknown_msg="dnf needs-restarting did not return usable JSON (dnf error or missing dnf5-plugins)"
            notes+=("This script needs dnf5 (Fedora 41+) and the dnf5-plugins package.")
        fi
        ;;
esac

# ------------------------------------------------------------- kernel check
running_kernel="$(uname -r 2>/dev/null || true)"
installed_kernels=()
latest_kernel=""

if command -v rpm >/dev/null 2>&1; then
    mapfile -t installed_kernels < <(
        rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core 2>/dev/null \
            | sed '/^[[:space:]]*$/d'
    )

    if (( ${#installed_kernels[@]} )); then
        latest_kernel="$(printf '%s\n' "${installed_kernels[@]}" | sort -V | tail -n1)"
    fi
fi

if [[ -n "$running_kernel" && -n "$latest_kernel" ]]; then
    running_is_installed=0
    for k in "${installed_kernels[@]}"; do
        if [[ "$k" == "$running_kernel" ]]; then
            running_is_installed=1
            break
        fi
    done

    if (( running_is_installed == 0 )); then
        notes+=("Running kernel $running_kernel is not an installed kernel-core package (custom or third-party kernel); kernel comparison skipped.")
    elif [[ "$running_kernel" != "$latest_kernel" ]]; then
        verdict="yes"
        reasons+=("Running kernel $running_kernel is older than the newest installed kernel $latest_kernel")
        notes+=("If this remains after a reboot, check that the bootloader default entry points at the newest kernel.")
    fi
fi

if [[ -n "$dnf_unknown_msg" ]]; then
    if [[ "$verdict" == "unknown" ]]; then
        reasons+=("$dnf_unknown_msg")
    else
        notes+=("$dnf_unknown_msg")
    fi
fi

# A pending SELinux relabel is applied on the next boot.
if [[ -e /.autorelabel ]]; then
    verdict="yes"
    reasons+=("SELinux relabeling is pending (/.autorelabel exists)")
fi

# --------------------------------------------- services and process details
services=()
dnf_processes=()

if [[ "$verdict" == "no" && -n "$DNF" ]]; then
    services_json="$("$DNF" --quiet needs-restarting --services --json 2>/dev/null)" || true

    if (( have_python )); then
        mapfile -t services < <(
            printf '%s' "$services_json" | python3 -c '
import json, sys
try:
    for item in json.load(sys.stdin):
        unit = item.get("unit") if isinstance(item, dict) else None
        if unit:
            print(unit)
except Exception:
    pass
' 2>/dev/null
        )
    else
        mapfile -t services < <(
            "$DNF" --quiet needs-restarting --services 2>/dev/null || true
        )
    fi

    if (( verbose )); then
        processes_json="$("$DNF" --quiet needs-restarting --processes --json 2>/dev/null)" || true

        if (( have_python )); then
            mapfile -t dnf_processes < <(
                printf '%s' "$processes_json" | python3 -c '
import json, sys
try:
    for item in json.load(sys.stdin):
        if not isinstance(item, dict):
            continue
        pid = item.get("pid", "?")
        pkg = item.get("package", "?")
        cmd = " ".join(item.get("cmdline") or [])
        print(f"{pid}\t{pkg}\t{cmd}")
except Exception:
    pass
' 2>/dev/null
            )
        fi
    fi
fi

# Scan only the current user's processes unless running as root. This is
# advisory information; it is not used for the reboot verdict.
stale_pids=()
stale_names=()
stale_links=()
stale_libs=()
stale_session=0
stale_user_service=0

collect_stale_processes() {
    local pid exe link libs pids
    # Match mapped shared objects, versioned or not, but not files such as
    # /etc/ld.so.cache (whose name merely contains ".so").
    local deleted_so_re='[^[:space:]]+\.so(\.[0-9][^[:space:]]*)? \(deleted\)'

    if (( EUID == 0 )); then
        pids="$(ps -eo pid= 2>/dev/null || true)"
    else
        pids="$(ps -u "$EUID" -o pid= 2>/dev/null || true)"
    fi

    for pid in $pids; do
        [[ -r "/proc/$pid/maps" ]] || continue

        link="$(readlink "/proc/$pid/exe" 2>/dev/null || true)"
        libs="$(grep -oE "$deleted_so_re" \
            "/proc/$pid/maps" 2>/dev/null | sort -u || true)"

        # A process is interesting only if a library or the executable itself
        # has been replaced/removed while the process is still running.
        if [[ -z "$libs" && "$link" != *" (deleted)"* ]]; then
            continue
        fi

        exe="${link% (deleted)}"
        exe="${exe##*/}"
        if [[ -z "$exe" ]]; then
            exe="$(cat "/proc/$pid/comm" 2>/dev/null || echo '?')"
        fi

        stale_pids+=("$pid")
        stale_names+=("$exe")
        stale_links+=("$link")
        stale_libs+=("$libs")

        case "$exe" in
            plasmashell|kwin_wayland*|kwin_x11|ksmserver|kded*|startplasma-*|plasma_session|\
            gnome-shell|mutter|gnome-session*|Xorg|Xwayland|xfce4-session|cinnamon|\
            mate-session|lxsession|sway|Hyprland|wayfire|labwc)
                stale_session=1
                ;;
            pipewire*|wireplumber|dbus-broker*|dbus-daemon|gvfsd*|\
            xdg-desktop-portal*|xdg-document-portal|xdg-permission-store|at-spi*)
                stale_user_service=1
                ;;
        esac
    done
}

if [[ "$verdict" == "no" ]]; then
    collect_stale_processes
fi

# -------------------------------------------------------------------- report
echo "=== System Restart Check ==="
echo

case "$verdict" in
    yes) echo "STATUS: REBOOT REQUIRED" ;;
    no)  echo "STATUS: NO REBOOT REQUIRED" ;;
    *)   echo "STATUS: UNKNOWN - could not determine reliably" ;;
esac

if (( ${#reasons[@]} )); then
    for r in "${reasons[@]}"; do
        echo "  - $r"
    done
fi

if [[ "$verdict" == "no" ]]; then
    if [[ "$dnf_state" == "no" ]]; then
        echo "  - dnf5 reboot hint: no reboot suggested"
    fi

    if [[ -n "$latest_kernel" && "$running_kernel" == "$latest_kernel" ]]; then
        echo "  - Running kernel is the newest installed: $running_kernel"
    fi
fi

if (( ${#notes[@]} )); then
    echo
    echo "Notes:"
    for n in "${notes[@]}"; do
        echo "  - $n"
    done
fi

if [[ "$verdict" == "no" ]] && (( ${#services[@]} )); then
    echo
    echo "Services that can be restarted individually:"
    for s in "${services[@]}"; do
        echo "  - $s"
    done
    echo "  (use: sudo systemctl restart <unit>; add --user for user units)"
fi

if [[ "$verdict" == "no" ]]; then
    if (( stale_session )); then
        echo
        echo "ADVISORY: Desktop/session processes are still using replaced libraries."
        echo "  Log out and back in to refresh the session."
    elif (( stale_user_service )); then
        echo
        echo "ADVISORY: User session services are still using replaced libraries."
        echo "  Restarting them, or logging out and back in, will refresh them."
    fi

    if (( ${#stale_pids[@]} )); then
        if (( verbose )); then
            echo
            echo "Processes still mapping replaced libraries/executables:"
            for i in "${!stale_pids[@]}"; do
                echo "  - ${stale_names[$i]} (pid ${stale_pids[$i]})"
                if [[ -n "${stale_libs[$i]}" ]]; then
                    printf '%s\n' "${stale_libs[$i]}" | sed 's/^/      /'
                elif [[ "${stale_links[$i]}" == *" (deleted)"* ]]; then
                    echo "      ${stale_links[$i]}"
                fi
            done

            if (( EUID != 0 )); then
                echo "  (Only the current user's processes were inspected; run with sudo for all.)"
            fi
        else
            echo
            echo "  Run '$0 -v' for process and library details."
        fi
    fi
fi

if (( verbose )) && (( ${#dnf_processes[@]} )); then
    echo
    echo "Processes that dnf says need restarting:"
    for p in "${dnf_processes[@]}"; do
        IFS=$'\t' read -r pid pkg cmd <<<"$p"
        echo "  - $pkg (pid $pid): $cmd"
    done
fi

echo
case "$verdict" in
    yes) exit 1 ;;
    no)  exit 0 ;;
    *)   exit 2 ;;
esac
