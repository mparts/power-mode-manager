#!/usr/bin/env bash
# Power Mode Manager installer. User-level only: writes under your home folder.
# Run it from the repo: bash install.sh
# Paths are listed in README.md (Files). v1 configs are migrated by lib/migrate.sh.
set -uo pipefail

SRC="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"

CODE_DIR="$DATA_HOME/power-mode-manager"
CONF_DIR="$CONFIG_HOME/power-mode-manager"
LINK="$HOME/.local/bin/pmm"
AUTOSTART="$CONFIG_HOME/autostart/pmm.desktop"

# v1 wrote to these fixed paths, whatever XDG_CONFIG_HOME says.
V1_CONF_DIR="$HOME/.config"
V1_ARTEFACTS=(
    "$HOME/.config/autostart/power_mode_manager.desktop"
    "$HOME/.config/autostart/Power Mode Management.desktop.disabled"
    "$HOME/bin/power_mode_manager"
)

ask() {
    local answer
    read -rp "$1 [y/N] " answer || return 1
    [[ "$answer" =~ ^[Yy]$ ]]
}

die() { printf 'Error: %s\n' "$1" >&2; exit 1; }

for f in bin/pmm lib/core.sh lib/migrate.sh autostart/pmm.desktop profiles/ac.conf profiles/battery.conf profiles/pmm.conf; do
    [[ -f "$SRC/$f" ]] || die "$SRC/$f is missing. Run install.sh from the power-mode-manager repo."
done
# readlink -m: a symlinked ~/.local/share must not hide that the repo is the install folder.
[[ "$SRC" != "$(readlink -m "$CODE_DIR")" ]] || die "the repo is the install folder $CODE_DIR. Clone it somewhere else."
if [[ -e "$LINK" && ! -L "$LINK" ]]; then
    die "$LINK exists and is not a link. Move it away and run install.sh again."
fi

if [[ -d "$CONF_DIR" ]]; then
    conf_plan="keep as it is"
elif [[ -f "$V1_CONF_DIR/plugged_mode.conf" || -f "$V1_CONF_DIR/battery_mode.conf" ]]; then
    conf_plan="create from your v1 configs in $V1_CONF_DIR"
else
    conf_plan="create from the shipped profiles"
fi

echo "Power Mode Manager installer"
echo
echo "This will:"
if [[ -d "$CODE_DIR" ]]; then
    echo "  replace the code in  $CODE_DIR"
else
    echo "  copy the code to     $CODE_DIR"
fi
echo "  link the command     $LINK"
echo "  config folder        $CONF_DIR ($conf_plan)"
echo "  autostart entry      $AUTOSTART"
echo "Old v1 files found are listed afterwards, and each is removed only if you agree."
echo
ask "Continue?" || { echo "Nothing changed."; exit 0; }
echo

# Code: build a fresh copy next to the old one, then swap it in.
mkdir -p "$DATA_HOME" || die "cannot create $DATA_HOME"
tmp=$(mktemp -d "$DATA_HOME/.pmm-install.XXXXXX") || die "cannot write to $DATA_HOME"
if ! cp -r "$SRC/bin" "$SRC/lib" "$tmp/"; then
    rm -rf "$tmp"
    die "copying the code failed. Nothing was replaced."
fi
# The old code is moved aside first and put back if the new one can't go in.
prev=""
if [[ -e "$CODE_DIR" ]]; then
    prev="$tmp-old"
    mv -T "$CODE_DIR" "$prev" || { rm -rf "$tmp"; die "cannot move the old code aside. Nothing was replaced."; }
fi
if ! mv -T "$tmp" "$CODE_DIR"; then
    [[ -n "$prev" ]] && mv -T "$prev" "$CODE_DIR"
    rm -rf "$tmp"
    die "cannot move the code to $CODE_DIR. The old code was kept."
fi
[[ -n "$prev" ]] && rm -rf "$prev"
echo "Code installed in $CODE_DIR"

mkdir -p "$(dirname "$LINK")" || die "cannot create $(dirname "$LINK")"
ln -sfn "$CODE_DIR/bin/pmm" "$LINK" || die "cannot create $LINK"
echo "Linked $LINK"

# Config: never written over. pmm_migrate prints what it does.
# shellcheck source=lib/migrate.sh
source "$SRC/lib/migrate.sh"
pmm_migrate "$V1_CONF_DIR" "$SRC/profiles" "$CONF_DIR"
case $? in
    0|1) ;;
    2)
        # Built next to it and moved in whole, so a failed copy leaves no half folder.
        mkdir -p "$(dirname "$CONF_DIR")" || die "cannot create $(dirname "$CONF_DIR")"
        ctmp=$(mktemp -d "$(dirname "$CONF_DIR")/.pmm-config.XXXXXX") || die "cannot write next to $CONF_DIR"
        if ! cp "$SRC"/profiles/{ac,battery,pmm}.conf "$ctmp/" || ! mv -T "$ctmp" "$CONF_DIR"; then
            rm -rf "$ctmp"
            die "cannot copy the profiles to $CONF_DIR"
        fi
        echo "Copied the shipped profiles to $CONF_DIR"
        ;;
    *) die "could not write the config to $CONF_DIR" ;;
esac

mkdir -p "$(dirname "$AUTOSTART")" || die "cannot create $(dirname "$AUTOSTART")"
desktop=$(<"$SRC/autostart/pmm.desktop")
printf '%s\n' "${desktop//@PMM@/$LINK}" > "$AUTOSTART" || die "cannot write $AUTOSTART"
echo "Wrote $AUTOSTART"

# Old v1 files: each shown and removed only on a yes.
for old in "${V1_ARTEFACTS[@]}"; do
    [[ -e "$old" ]] || continue
    echo
    echo "Old v1 file: $old"
    if [[ -d "$old" ]]; then
        find "$old" -mindepth 1 -maxdepth 1 -printf '  %f\n'
    fi
    if ask "Remove it?"; then
        rm -rf -- "$old" && echo "Removed $old"
    else
        echo "Kept $old"
    fi
done

echo
for f in "$V1_CONF_DIR/plugged_mode.conf" "$V1_CONF_DIR/battery_mode.conf" "$HOME/.local/share/power_modes"; do
    [[ -e "$f" ]] && echo "Kept (v1, no longer used): $f"
done

echo
echo "Done. Next:"
echo "  1. Check your settings in $CONF_DIR with: pmm config check"
echo "  2. See what pmm would change now with:    pmm apply --dry-run"
echo "  3. Log out and back in. The daemon starts at login and applies the profile."
