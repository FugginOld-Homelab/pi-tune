set -uo pipefail
cd "$1" || exit 1
fail=0
chk() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; fail=1; fi; }

# The health gate. On a resolver, Pi-hole and unbound are often containers, and
# docker.service stays active whether they come back or not - so containers are
# guarded in their own right, with a grace period for a restart policy to act.
DRY_RUN=0; VERBOSE=0; NO_TUI=1; ONLY=""; ASSUME_YES=0
. ./pi-tune.sh

sleep() { :; }                               # the grace loop, without the wait
declare -A UP=() CUP=() BACK_AFTER=()
calls=0
unit_active()       { [[ ${UP[$1]:-0} -eq 1 ]]; }
container_running() {                         # comes back after N polls if BACK_AFTER says so
    calls=$((calls + 1))
    if [[ -n ${BACK_AFTER[$1]:-} && $calls -gt ${BACK_AFTER[$1]} ]]; then return 0; fi
    [[ ${CUP[$1]:-0} -eq 1 ]]
}
gate() { health_verify >/dev/null 2>&1; echo $?; }

CRITICAL_UNITS=(ssh.service docker.service); CRITICAL_CONTAINERS=(pihole unbound)
health_snapshot
chk "units snapshotted"        "${ACTIVE_BEFORE[*]}"     "ssh.service docker.service"
chk "containers snapshotted"   "${CONTAINERS_BEFORE[*]}" "pihole unbound"

UP=([ssh.service]=1 [docker.service]=1); CUP=([pihole]=1 [unbound]=1)
chk "all up passes"            "$(gate)" 0

# docker.service fine, pihole gone for good: this is the case the unit list missed.
CUP=([pihole]=0 [unbound]=1); calls=0; BACK_AFTER=()
chk "container down fails"     "$(gate)" 1
out=$(health_verify 2>&1)
chk "names the container"      "$(grep -c 'pihole(container)' <<<"$out")" 1

# A restart policy bringing it back within the grace period is a pass.
CUP=([pihole]=0 [unbound]=1); calls=0; BACK_AFTER=([pihole]=3)
chk "container back in time"   "$(gate)" 0

# ...but not if the grace period runs out first.
CUP=([pihole]=0 [unbound]=1); calls=0; BACK_AFTER=([pihole]=1000)
PI_TUNE_CONTAINER_WAIT=10
chk "grace period runs out"    "$(gate)" 1
unset PI_TUNE_CONTAINER_WAIT

# A unit down is a failure even with every container up.
UP=([ssh.service]=1 [docker.service]=0); CUP=([pihole]=1 [unbound]=1); BACK_AFTER=()
chk "unit down fails"          "$(gate)" 1

# Nothing guarded at all passes - a host with no docker and no listed units.
CRITICAL_UNITS=(); CRITICAL_CONTAINERS=(); health_snapshot
chk "empty gate passes"        "$(gate)" 0

# The display list carries both kinds.
CRITICAL_UNITS=(ssh.service); CRITICAL_CONTAINERS=(pihole)
chk "guard list shows both"    "$(guard_list)" "ssh.service pihole(container)"
CRITICAL_UNITS=(); CRITICAL_CONTAINERS=()
chk "guard list when empty"    "$(guard_list)" none

exit $fail
