#!/usr/bin/env bash
# shellcheck disable=SC2034  # CHECK_* metadata is read by the pi-tune driver after sourcing
# systemd-timesyncd is an SNTP client and drifts more than MLAT likes.
# chrony disciplines the clock properly.
CHECK_ID="chrony-timesync"
CHECK_TITLE="Use chrony instead of systemd-timesyncd"
CHECK_RISK="low"

check_detect() {
    [[ $DOES_MLAT -eq 1 ]] || return 2
    unit_active chrony.service && return 0
    unit_active chronyd.service && return 0
    return 1
}

check_why() {
    echo "MLAT workload detected but time is kept by $(unit_active systemd-timesyncd.service && echo systemd-timesyncd || echo 'no disciplined NTP client')."
}

check_apply() {
    pkg_install chrony || return 1
    if unit_exists systemd-timesyncd.service; then
        run systemctl disable --now systemd-timesyncd.service
    fi
    run systemctl enable --now chrony.service
    require_manual "Check sync quality in a few minutes with \`chronyc tracking\` (RMS offset should settle under a millisecond)."
}

check_revert() {
    run systemctl disable --now chrony.service
    unit_exists systemd-timesyncd.service && run systemctl enable --now systemd-timesyncd.service
    require_manual "chrony was installed but not removed; purge it manually if you want it gone."
    return 0
}
