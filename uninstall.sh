#!/usr/bin/env bash
# Power Mode Manager uninstaller. User-level only: removes what install.sh put
# under your home folder. Every path is listed before anything is removed.
# Run it from the repo: bash uninstall.sh
# Paths come from pmm_init_paths in lib/core.sh.
set -uo pipefail

SRC="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

# Config, state and lock paths come from core, so the daemon check below matches pmm.
[[ -f "$SRC/lib/core.sh" ]] || { printf 'Error: %s\n' "$SRC/lib/core.sh is missing. Nothing was removed." >&2; exit 1; }
# shellcheck source=SCRIPTDIR/lib/core.sh
source "$SRC/lib/core.sh"
pmm_init_paths

CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CODE_DIR="$DATA_HOME/power-mode-manager"
LINK="$HOME/.local/bin/pmm"
AUTOSTART="$CONFIG_HOME/autostart/pmm.desktop"

ask() {
    local answer
    read -rp "$1 [y/N] " answer || return 1
    [[ "$answer" =~ ^[Yy]$ ]]
}

die() { printf 'Error: %s\n' "$1" >&2; exit 1; }

# readlink -m: a symlinked ~/.local/share must not hide that the repo is the install folder.
[[ "$SRC" != "$(readlink -m "$CODE_DIR")" ]] || die "the repo is the install folder $CODE_DIR. It will not be removed."
[[ ! -e "$CODE_DIR/.git" ]] || die "$CODE_DIR is a git checkout, not an install. It will not be removed."

# A running daemon holds its lock. It would re-apply settings after the restore below.
if [[ -e "$PMM_DAEMON_LOCK_FILE" ]] && ! flock -n "$PMM_DAEMON_LOCK_FILE" true; then
    die "pmm daemon is running. Stop it with: pkill -f 'bin/pmm daemon'  Then run uninstall.sh again."
fi

echo "Power Mode Manager uninstaller"
echo

# Saved originals: without a restore, those settings stay at pmm's values.
if [[ -f "$PMM_SAVED_FILE" ]] && grep -q '^[^#[:space:]]' "$PMM_SAVED_FILE"; then
    echo "pmm still holds the original values of these settings:"
    grep '^[^#[:space:]]' "$PMM_SAVED_FILE" | sed 's/^/  /'
    [[ -x "$CODE_DIR/bin/pmm" ]] || die "$CODE_DIR/bin/pmm is missing, so they cannot be restored. Nothing was removed."
    ask "Put them back with 'pmm restore' first?" || { echo "Nothing removed."; exit 0; }
    "$CODE_DIR/bin/pmm" restore || die "pmm restore failed. Nothing was removed."
    echo
fi

remove=()
for p in "$CODE_DIR" "$AUTOSTART" "$PMM_LOCK_FILE" "$PMM_DAEMON_LOCK_FILE"; do
    [[ -e "$p" ]] && remove+=("$p")
done
# Only our link: a pmm command from somewhere else is left alone.
if [[ -L "$LINK" && "$(readlink -m "$LINK")" == "$(readlink -m "$CODE_DIR/bin/pmm")" ]]; then
    remove+=("$LINK")
elif [[ -e "$LINK" || -L "$LINK" ]]; then
    echo "Kept $LINK: it does not point to $CODE_DIR/bin/pmm, so it is not from install.sh."
fi

if (( ${#remove[@]} )); then
    echo "This will remove:"
    printf '  %s\n' "${remove[@]}"
    echo
    if ask "Continue?"; then
        for p in "${remove[@]}"; do
            rm -rf -- "$p" && echo "Removed $p"
        done
    else
        echo "Kept them."
    fi
else
    echo "pmm is not installed: no code, link, autostart entry or lock files found."
fi

# Your own files: each asked separately, kept by default.
for d in "$PMM_CONFIG_DIR" "$PMM_STATE_DIR"; do
    [[ -d "$d" ]] || continue
    echo
    if [[ "$d" == "$PMM_CONFIG_DIR" ]]; then
        echo "Your config: $d"
    else
        echo "Log and saved values: $d"
    fi
    find "$d" -mindepth 1 -maxdepth 1 -printf '  %f\n'
    if ask "Remove it?"; then
        rm -rf -- "$d" && echo "Removed $d"
    else
        echo "Kept $d"
    fi
done

echo
echo "Done."
