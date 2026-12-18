#!/usr/bin/env bash
# shellcheck disable=SC2034  # CHECK_* metadata is read by the pi-tune driver after sourcing
# Bound Docker's json-file logs. Default is unlimited, which quietly eats
# the disk on any container that logs steadily.
CHECK_ID="docker-log-caps"
CHECK_TITLE="Cap Docker container log size"
CHECK_RISK="medium"

_dconf="/etc/docker/daemon.json"

check_detect() {
    [[ $HAS_DOCKER -eq 1 ]] || return 2
    [[ -f $_dconf ]] || return 1
    grep -q 'max-size' "$_dconf" && return 0
    return 1
}

check_why() {
    local biggest=""
    biggest=$(find /var/lib/docker/containers -name '*-json.log' -printf '%s\n' 2>/dev/null \
              | sort -n | tail -n1 | awk '{printf "%.0f MB", $1/1048576}')
    echo "Container logs are unbounded${biggest:+ (largest today: $biggest)}."
}

check_apply() {
    local tmp; tmp=$(mktemp) || return 1

    if have python3; then
        python3 - "$_dconf" > "$tmp" <<'PY' || { rm -f "$tmp"; return 1; }
import json, os, sys
path = sys.argv[1]
cfg = {}
if os.path.exists(path):
    with open(path) as fh:
        text = fh.read().strip()
    if text:
        cfg = json.loads(text)
cfg.setdefault("log-driver", "json-file")
opts = cfg.setdefault("log-opts", {})
opts.setdefault("max-size", "10m")
opts.setdefault("max-file", "3")
print(json.dumps(cfg, indent=2))
PY
    elif [[ ! -f $_dconf ]]; then
        cat > "$tmp" <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
EOF
    else
        rm -f "$tmp"
        err "daemon.json exists and python3 is unavailable to merge it safely"
        return 1
    fi

    install_file "$tmp" "$_dconf" 0644 || return 1
    require_manual "Restart Docker to pick up log caps (\`systemctl restart docker\`) — this restarts containers unless live-restore is on. Existing containers keep their old settings until recreated."
    return 0
}

check_revert() { require_manual "Restart Docker to drop the reverted log settings."; }
