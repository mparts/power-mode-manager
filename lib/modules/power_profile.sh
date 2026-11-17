# shellcheck shell=bash
# shellcheck disable=SC2034  # PMM_KEYS_* is read by core
# Module power_profile: power-profiles-daemon via powerprofilesctl.

PMM_KEYS_power_profile=(power_profile)

# Prints the profiles the daemon offers, one per line.
_power_profile_list() {
    local line re='^[*[:space:]][[:space:]]([a-z][a-z-]*):$'
    pmm_run power_profile powerprofilesctl list | while IFS= read -r line; do
        [[ "$line" =~ $re ]] && printf '%s\n' "${BASH_REMATCH[1]}"
    done
}

mod_power_profile_available() {
    pmm_have powerprofilesctl || { echo "powerprofilesctl not found"; return 1; }
}

mod_power_profile_validate() {
    local val="$2" p list
    list="$(_power_profile_list)"
    while IFS= read -r p; do
        [[ "$p" == "$val" ]] && { printf '%s\n' "$val"; return 0; }
    done <<< "$list"
    printf 'must be one of: %s\n' "$(printf '%s' "$list" | tr '\n' ' ')"
    return 1
}

mod_power_profile_get() {
    pmm_run power_profile powerprofilesctl get
}

mod_power_profile_set() {
    pmm_run power_profile powerprofilesctl set "$2" >/dev/null
}
