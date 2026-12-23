set -uo pipefail
cd "$1" || exit 1
fail=0
chk() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; fail=1; fi; }

# The scripted interface Pi-Fleet's Tune tab is built on: --report --json,
# --apply --ids, the run lock, and the rollback a non-interactive run does on
# its own. Pi-Fleet parses this JSON and passes these ids, so their shape is a
# contract with another repo, not an internal detail.
DRY_RUN=0; VERBOSE=0; NO_TUI=1; ONLY=""; ASSUME_YES=0
. ./pi-tune.sh

root=$(mktemp -d); trap 'rm -rf "$root"' EXIT
cdir="$root/checks"; mkdir -p "$cdir"
mk() {                                   # mk <n> <id> <risk> <detect-rc> <why>
    cat > "$cdir/$1-$2.sh" <<EOF
CHECK_ID="$2"; CHECK_TITLE="title of $2"; CHECK_RISK="$3"
check_detect() { return $4; }
check_why()    { printf '%s\n' '$5'; }
check_impact() { echo "impact $2"; }
check_apply()  { echo "applied $2" >> "$root/ran"; return 0; }
EOF
}
mk 10 alpha low    1 'plain'
mk 20 beta  medium 0 'has "quotes" and a \ backslash'
mk 30 gamma high   2 'n/a here'
CHECK_DIR="$cdir"
BACKUP_ROOT="$root/backups"
have python3 || { echo "ok   (python3 missing, JSON checks skipped)"; exit 0; }
jq_() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }

# --- 1. json_str -------------------------------------------------------------
chk "json_str escapes"        "$(json_str 'a"b\c' | jq_ 'repr(json.dumps(d))' 2>/dev/null)" "'\"a\\\\\"b\\\\\\\\c\"'"
chk "json_str drops escapes"  "$(json_str $'red\033[31m!\ttab' | jq_ 'd')" "red[31m!	tab"
chk "json_str newline"        "$(json_str $'one\ntwo' | jq_ 'd.count(chr(10))')" 1

# --- 2. the report -----------------------------------------------------------
probe_host >/dev/null 2>&1
registry_load
out=$(json_report)
chk "report is valid JSON"    "$(jq_ '"yes"' <<<"$out" 2>/dev/null)" yes
chk "every check is listed"   "$(jq_ 'len(d["checks"])' <<<"$out")" 3
chk "states are words"        "$(jq_ '",".join(c["state"] for c in d["checks"])' <<<"$out")" "tune,ok,na"
chk "why survives quotes"     "$(jq_ 'd["checks"][1]["why"]' <<<"$out")" 'has "quotes" and a \ backslash'
chk "no rollbacks yet"        "$(jq_ 'len(d["rollbacks"])' <<<"$out")" 0

# --- 3. --ids selection ------------------------------------------------------
IDS="alpha"
chk "pending id selected"     "$(ids_selected 2>/dev/null)" alpha
IDS="alpha,beta"
chk "OK id skipped"           "$(ids_selected 2>/dev/null)" alpha
IDS="alpha,nosuch"
ids_selected >/dev/null 2>&1; chk "unknown id is rc 2" "$?" 2
IDS="beta"
chk "nothing left is empty"   "$(ids_selected 2>/dev/null)" ""

# --- 4. apply via --ids, then the rollback point shows up --------------------
IDS="alpha"; health_snapshot() { ACTIVE_BEFORE=(); }
do_apply >/dev/null 2>&1; rc=$?
chk "--ids apply rc"          "$rc" 0
chk "module ran once"         "$(cat "$root/ran")" "applied alpha"
registry_load
out=$(json_report)
chk "rollback point listed"   "$(jq_ 'd["rollbacks"][0]["applied"]' <<<"$out")" alpha
chk "schema 2 is per-tune"    "$(jq_ 'd["rollbacks"][0]["whole_run_only"]' <<<"$out")" False

# --- 5. a failed gate with nobody to ask rolls back -----------------------------
# health_verify failing must lead to do_revert without a dialog; stubbed here,
# since the walk itself is pt-revert's subject.
mk 40 delta low 1 'x'
registry_load
reverted=""
health_verify() { return 1; }
do_revert() { reverted=$1; }
IDS="delta"
do_apply >/dev/null 2>&1; rc=$?
chk "failed gate rc"          "$rc" 1
chk "rolled back unasked"     "$([ -n "$reverted" ] && echo yes)" yes

# --- 6. the lock ---------------------------------------------------------------
# Section 4's apply took the lock in this shell and holds it until exit, as a
# real run does; let it go so this section starts from a free lock.
exec 9>&-; LOCK_HELD=0
if have flock; then
    mkdir -p "$BACKUP_ROOT"; exec 8>"$BACKUP_ROOT/.lock"; flock -n 8
    msg=$( (LOCK_HELD=0; take_lock) 2>&1 ); rc=$?
    chk "second run refused"  "$rc" 1
    chk "says why"            "$(grep -c 'in progress' <<<"$msg")" 1
    exec 8>&-
    ( LOCK_HELD=0; take_lock ) 2>/dev/null; chk "free lock taken" "$?" 0
fi

# --- 7. the CLI refuses combinations it can't honour ---------------------------
PI_TUNE_CHECK_DIR="$cdir" bash ./pi-tune.sh --apply --json >/dev/null 2>&1; chk "--json needs --report" "$?" 1
PI_TUNE_CHECK_DIR="$cdir" bash ./pi-tune.sh --report --ids alpha >/dev/null 2>&1; chk "--ids needs --apply" "$?" 1
bash ./pi-tune.sh --revert ../../etc >/dev/null 2>&1; chk "bad rollback point" "$?" 1
PI_TUNE_CHECK_DIR="$cdir" bash ./pi-tune.sh --apply --dry-run --ids nosuch >/dev/null 2>&1; chk "unknown id exits 2" "$?" 2

exit $fail
