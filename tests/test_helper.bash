# Shared bats setup: keep every test away from the real system.
# Load with `load test_helper` and call `pmm_test_setup` from setup().

PMM_REPO="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
export PMM_REPO

pmm_test_setup() {
    local root="${BATS_TEST_TMPDIR}/home"
    mkdir -p "$root"/{config,data,state,runtime}
    chmod 700 "$root/runtime"

    export HOME="$root"
    export XDG_CONFIG_HOME="$root/config"
    export XDG_DATA_HOME="$root/data"
    export XDG_STATE_HOME="$root/state"
    export XDG_RUNTIME_DIR="$root/runtime"

    # Fake sysfs root, populated with fake_supply.
    export PMM_SYSFS="${BATS_TEST_TMPDIR}/sys"
    mkdir -p "$PMM_SYSFS/class/power_supply"

    # Stub commands shadow real ones and keep their state here.
    export PATH="${PMM_REPO}/tests/stubs:${PATH}"
    export PMM_STUB_STATE="${BATS_TEST_TMPDIR}/stub"
    mkdir -p "$PMM_STUB_STATE"
    export PMM_STUB_XRANDR_FIXTURE="${PMM_REPO}/tests/fixtures/xrandr/asus-a14.txt"
}

pmm() { "$PMM_REPO/bin/pmm" "$@"; }

# Copy the shipped profiles into the test config dir (what the installer does).
install_profiles() {
    local dir="$XDG_CONFIG_HOME/power-mode-manager"
    mkdir -p "$dir"
    cp "$PMM_REPO"/profiles/*.conf "$dir/"
}

# stub_set NAME VALUE / stub_get NAME: a stub's current value.
stub_set() { printf '%s\n' "$2" > "$PMM_STUB_STATE/$1"; }
stub_get() { cat "$PMM_STUB_STATE/$1"; }

# Paths of pmm's state and log files inside the test home.
saved_file()   { printf '%s\n' "$XDG_STATE_HOME/power-mode-manager/saved.conf"; }
applied_file() { printf '%s\n' "$XDG_STATE_HOME/power-mode-manager/last-applied.conf"; }
log_file()     { printf '%s\n' "$XDG_STATE_HOME/power-mode-manager/pmm.log"; }

# fake_supply NAME KEY=VALUE...  e.g. fake_supply ACAD type=Mains online=1
fake_supply() {
    local dir="$PMM_SYSFS/class/power_supply/$1" kv
    shift
    mkdir -p "$dir"
    for kv in "$@"; do
        printf '%s\n' "${kv#*=}" > "$dir/${kv%%=*}"
    done
}

# Source core into the test shell with paths initialised.
load_core() {
    # shellcheck source=SCRIPTDIR/../lib/core.sh
    source "$PMM_REPO/lib/core.sh"
    pmm_init_paths
}

# write_profile NAME LINE... -> replaces the test config's NAME.conf.
write_profile() {
    local name="$1"
    shift
    mkdir -p "$XDG_CONFIG_HOME/power-mode-manager"
    printf '%s\n' "$@" > "$XDG_CONFIG_HOME/power-mode-manager/$name.conf"
}

# fake_module NAME "KEY..." [OVERRIDES] -> pmm loads only the modules in a temp
# folder, with a working module NAME added. Each key's value is in
# $PMM_STUB_STATE/NAME_KEY, 0 if unset. OVERRIDES is Bash code that replaces
# or adds functions.
fake_module() {
    export PMM_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
    mkdir -p "$PMM_MODULES_DIR"
    cat > "$PMM_MODULES_DIR/$1.sh" <<MOD
PMM_KEYS_$1=($2)
mod_$1_available() { :; }
mod_$1_validate() { printf '%s\n' "\$2"; }
mod_$1_get() { cat "\$PMM_STUB_STATE/$1_\$1" 2>/dev/null || echo 0; }
mod_$1_set() { printf '%s\n' "\$2" > "\$PMM_STUB_STATE/$1_\$1"; }
${3:-}
MOD
}
