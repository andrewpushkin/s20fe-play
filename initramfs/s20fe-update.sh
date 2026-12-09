# Sourced by /init once userdata is mounted read-write on /newroot, before systemd.
# Installs a rootfs that `make update` staged in /.s20fe-update/root on the running
# system. Every step is a rename inside one ext4 filesystem, so it takes seconds,
# and marker files make it resume after a power cut instead of leaving half a root.
#   /.s20fe-update/READY   staging finished, install on this boot
#   /.s20fe-old            the replaced system (removed by the next `make update`)

s20fe_special() { case "$1" in lost+found|.s20fe-update|.s20fe-old) return 0;; esac; return 1; }

s20fe_rollback() {
    echo "!! s20fe update failed ($1): restoring the previous system"
    if [ -f "$ST/PHASE1" ]; then
        for e in $(ls -A "$N"); do s20fe_special "$e" || mv "$N/$e" "$ST/root/"; done
    fi
    for e in $(ls -A "$OLD"); do [ -e "$N/$e" ] || mv "$OLD/$e" "$N/"; done
    rm -f "$ST/READY" "$ST/STARTED" "$ST/PHASE1"; sync
    echo "update FAILED uptime $($BB cut -d' ' -f1 /proc/uptime)s: $1 (old system restored)" | esp_log update.txt
}

s20fe_update() {
    N=/newroot; ST=$N/.s20fe-update; OLD=$N/.s20fe-old
    [ -f "$ST/READY" ] || return 0
    echo "## s20fe: installing the staged rootfs update"
    if [ ! -f "$ST/PHASE1" ]; then
        if [ ! -f "$ST/STARTED" ]; then
            [ -x "$ST/root/usr/lib/systemd/systemd" ] || {
                echo "!! staged rootfs has no systemd: update discarded"; rm -f "$ST/READY"; return 0; }
            rm -rf "$OLD"; mkdir -p "$OLD"; touch "$ST/STARTED"; sync
        fi
        for e in $(ls -A "$N"); do
            s20fe_special "$e" && continue
            mv "$N/$e" "$OLD/" || { s20fe_rollback "moving out $e"; return 0; }
        done
        touch "$ST/PHASE1"; sync
    fi
    if [ ! -f "$ST/PHASE2" ]; then
        for e in $(ls -A "$ST/root"); do
            mv "$ST/root/$e" "$N/" || { s20fe_rollback "moving in $e"; return 0; }
        done
        touch "$ST/PHASE2"; sync
    fi
    # Carry over what the OLD system's preserve list names (home, host keys, ...).
    PL=$OLD/etc/s20fe/preserve; [ -f "$PL" ] || PL=$N/etc/s20fe/preserve
    if [ -f "$PL" ]; then
        set -f
        for p in $(sed 's/#.*//' "$PL"); do
            set +f
            p=${p#/}
            case "$p" in ""|"*"|*..*|.s20fe*) set -f; continue;; esac
            set -- $OLD/$p
            if [ -e "$1" ] || [ -L "$1" ]; then
                rm -rf $N/$p
                for src; do dst=$N/${src#$OLD/}; mkdir -p "${dst%/*}"; mv "$src" "$dst"; done
            fi
            set -f
        done
        set +f
    fi
    # Keep every password that was set on the old system (users present in both).
    if [ -f "$OLD/etc/shadow" ] && [ -f "$N/etc/shadow" ]; then
        awk -F: -v OFS=: 'NR==FNR { h[$1]=$2; d[$1]=$3; next } ($1 in h) { $2=h[$1]; $3=d[$1] } 1' \
            "$OLD/etc/shadow" "$N/etc/shadow" > "$N/etc/shadow.s20fe" \
            && cat "$N/etc/shadow.s20fe" > "$N/etc/shadow"
        rm -f "$N/etc/shadow.s20fe"
    fi
    rm -rf "$ST"; sync
    echo "## s20fe: update installed (previous system kept in /.s20fe-old)"
    echo "update OK uptime $($BB cut -d' ' -f1 /proc/uptime)s" | esp_log update.txt
}
s20fe_update
