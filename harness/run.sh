#!/usr/bin/env bash
# =============================================================================
#  🧪 KeptBox-Proxmox – Mock-Harness
#  Testet install/keptbox.sh End-to-End gegen gemockte Proxmox-/Container-
#  Umgebung:
#   - `unshare -rm` mappt den Harness-User auf root (EUID-Prüfung des Scripts)
#   - pct/qm/pveam/pvesm/curl/apt/systemctl/useradd/id/chown/... als Mocks
#   - Inner-Script läuft ECHT (Pfade per Env-Variablen auf Mock-Root
#     umgeschrieben; GitHub-Release-Download, SHA256SUMS, apt, useradd,
#     systemctl, curl & uname gemockt)
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/install/keptbox.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }

MK=$(mktemp -d /tmp/keptbox-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
trap 'if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi' EXIT
HS="$MK/state"                       # Mock-Status (ct_list, Calls, Schalter)
HOSTBIN="$MK/bin-host"               # Mocks für das HOST-Script
INNERBIN="$MK/bin-inner"             # Mocks für pct-exec (im CT)
CASES="$MK/cases"; mkdir -p "$HS" "$HOSTBIN" "$INNERBIN" "$CASES" \
    "$MK/etc/systemd/system" "$MK/etc/sysctl.d" "$MK/etc/ssl/certs" \
    "$MK/etc/dhcp" "$MK/root" "$MK/var/log" "$MK/tmp" \
    "$MK/usr/local/bin" "$MK/srv/kept"
CT_IP="10.120.5.42"
VER="0.9.0"                          # neueste Version (Mock)

echo "$CT_IP" > "$HS/ct_ip"
echo "x86_64" > "$HS/uname_m"
: > "$HS/ct_list"                    # Zeilen: "VMID Status Hostname"
: > "$HS/qm_list"                    # Zeilen wie `qm list`
echo "getent_mode=ok" > "$HS/getent_mode"
echo "$VER" > "$HS/latest_ver"
touch "$MK/etc/ssl/certs/ca-certificates.crt"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""

pass() { PASSED=$((PASSED+1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED+1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }

t()    { CUR_NAME="$1"; CUR_DIR=$(mktemp -d "$CASES/case.XXXXXX"); }
assert_exit() {
    local want="$1" got="$2"
    if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
    else fail "exit=$got, erwartet $want"; fi
}
assert_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
    else fail "Ausgabe enthält NICHT: $1"; fi
}
assert_no_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
    else pass "Ausgabe enthält nicht (korrekt): $1"; fi
}
assert_file() {
    if [[ -e "$1" ]]; then pass "Datei: $1"
    else fail "Datei fehlt: $1"; fi
}
assert_no_file() {
    if [[ ! -e "$1" ]]; then pass "Datei fehlt (korrekt): $1"
    else fail "Datei existiert (sollte nicht): $1"; fi
}
assert_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"
    else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_fregex() {
    if [[ -f "$1" ]] && /bin/grep -qE -- "$2" "$1"; then pass "$(basename "$1") matcht: $2"
    else fail "$(basename "$1") matcht NICHT: $2"; fi
}
assert_no_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthält (sollte nicht): $2"
    else pass "$(basename "$1") enthält nicht (korrekt): $2"; fi
}
assert_calls() { # COUNT needle in calls.log
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
    else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_no_calls() {
    local needle="$1" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -eq 0 ]]; then pass "Calls 0: $needle"
    else fail "Calls >0 (unerwartet): $needle (ist $got)"; fi
}
assert_url() {
    if [[ -f "$HS/curl_urls.log" ]] && /bin/grep -qF -- "$1" "$HS/curl_urls.log"; then pass "URL geladen: $1"
    else fail "URL NICHT geladen: $1"; fi
}
assert_no_url() {
    if [[ -f "$HS/curl_urls.log" ]] && /bin/grep -qF -- "$1" "$HS/curl_urls.log"; then fail "URL geladen (sollte nicht): $1"
    else pass "URL nicht geladen (korrekt): $1"; fi
}
dump_case() {
    echo "---- out.log ($CUR_NAME) ----"; tail -n 60 "$CUR_DIR/out.log" 2>/dev/null
    echo "---- calls.log ----"; tail -n 30 "$HS/calls.log" 2>/dev/null
}

# ── Mock-Umgebung bauen (env -i: Profil-Funktionen wie grep→ugrep meiden) ──
realbin() { env -i /bin/sh -c "command -v $1" || { echo "✘ real binary fehlt: $1"; exit 1; }; }
REAL_SLEEP=$(realbin sleep)
link_real() { # echte Binaries per Symlink verfügbar halten (Shadowing via PATH-Reihenfolge)
    local dest="$1"; shift
    local b
    for b in "$@"; do ln -sf "$(realbin "$b")" "$dest/$b"; done
}
link_real "$HOSTBIN" bash sh env awk sed grep cut head tail tr od mktemp tee openssl \
    seq cat mv cp rm mkdir chmod dirname basename sort uniq readlink date printf ls touch \
    stat id uname hostname wc sleep sha256sum ln base64
ln -sf "$MK/mock-uname" "$HOSTBIN/uname"
ln -sf "$MK/mock-curl"  "$HOSTBIN/curl"
ln -sf "$MK/mock-pct"   "$HOSTBIN/pct"
ln -sf "$MK/mock-pveam" "$HOSTBIN/pveam"
ln -sf "$MK/mock-pvesm" "$HOSTBIN/pvesm"
ln -sf "$MK/mock-qm"    "$HOSTBIN/qm"
ln -sf "$MK/mock-sleep" "$HOSTBIN/sleep"

# ── Inner-Fakebin: nacktes Debian simulieren (KEIN curl am Anfang) ─────────
# PATH im Inner ist AUSSCHLIESSLICH $INNERBIN (kein /usr/bin!) – sonst würde
# ein echtes curl/systemctl des Desktops das Bootstrap-Design aushebeln.
link_real "$INNERBIN" bash sh env awk sed grep cut head tail tr od seq cat mv cp rm \
    mkdir chmod dirname basename sort uniq printf ls touch readlink stat uname \
    tee openssl wc ln base64 mktemp sha256sum
ln -sf "$MK/mock-uname"      "$INNERBIN/uname"
ln -sf "$MK/mock-sleep"      "$INNERBIN/sleep"
ln -sf "$MK/mock-aptget"     "$INNERBIN/apt-get"
ln -sf "$MK/mock-systemctl"  "$INNERBIN/systemctl"
ln -sf "$MK/mock-journalctl" "$INNERBIN/journalctl"
ln -sf "$MK/mock-ip"         "$INNERBIN/ip"
ln -sf "$MK/mock-hostname"   "$INNERBIN/hostname"
ln -sf "$MK/mock-getent"     "$INNERBIN/getent"
ln -sf "$MK/mock-useradd"    "$INNERBIN/useradd"
ln -sf "$MK/mock-groupadd"   "$INNERBIN/groupadd"
ln -sf "$MK/mock-id"         "$INNERBIN/id"
ln -sf "$MK/mock-chown"      "$INNERBIN/chown"
ln -sf "$MK/mock-sysctl"     "$INNERBIN/sysctl"

seed_inner_curl() {
    ln -sf "$MK/mock-curl" "$INNERBIN/curl"
}
unseed_inner_curl() {
    rm -f "$INNERBIN/curl"
}

# ══════════════════════════ Mock-Binaries ══════════════════════════════════
cat > "$MK/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$MK/mock-uname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?HARNESS_STATE fehlt}"
if [[ "${1:-}" == "-m" && -f "$HS/uname_m" ]]; then
    cat "$HS/uname_m"
    exit 0
fi
exec /bin/uname "$@"
EOF

cat > "$MK/mock-pct" <<'EOF'
#!/usr/bin/env bash
# pct-Mock: State in $HARNESS_STATE, Mock-Root = dirname davon
set -u
HS="${HARNESS_STATE:?HARNESS_STATE fehlt}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"; id="${2:-}"
if [[ $# -gt 0 ]]; then shift; fi
if [[ $# -gt 0 ]]; then shift; fi

case "$cmd" in
    list)
        printf 'VMID       Status     Lock Name\n'
        [[ -s "$HS/ct_list" ]] && cat "$HS/ct_list"
        exit 0 ;;
    status)
        f="$HS/ct_${id}.status"
        [[ -f "$f" ]] || exit 2
        echo "status: $(cat "$f")"; exit 0 ;;
    create)
        echo "pct $cmd $id $*" >> "$HS/calls.log"
        if [[ -f "$HS/create_fail" ]]; then echo "mock: create fehlgeschlagen" >&2; exit 255; fi
        tmpl="$1"; shift
        tmpl_base="${tmpl##*/}"
        if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
            echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
        fi
        { echo "TEMPLATE=$tmpl"; echo "ARGS=$*"; } > "$HS/ct_${id}.create"
        hostname="ct-$id"
        prev=""
        for a in "$@"; do
            if [[ "$prev" == "--hostname" ]]; then hostname="$a"; fi
            prev="$a"
        done
        echo "$id running $hostname" >> "$HS/ct_list"
        echo "running" > "$HS/ct_${id}.status"
        echo "$hostname" > "$HS/ct_${id}.hostname"
        if [[ -f "$HS/spawn_fail" ]]; then
            echo "sync_wait: 34 An error occurred in another process (expected sequence number 7)" >&2
            echo "__lxc_start: 2127 Failed to spawn container \"$id\"" >&2
            /bin/sed -i "s|^$id .*|$id stopped $hostname|" "$HS/ct_list"
            echo "stopped" > "$HS/ct_${id}.status"
            exit 0
        fi
        exit 0 ;;
    start)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        if [[ -f "$HS/spawn_fail" ]]; then
            echo "__lxc_start: 2127 Failed to spawn container \"$id\"" >&2
            exit 1
        fi
        echo "running" > "$HS/ct_${id}.status"
        /bin/sed -i "s|^$id .*|$id running $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
        exit 0 ;;
    stop)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        echo "stopped" > "$HS/ct_${id}.status"
        /bin/sed -i "s|^$id .*|$id stopped $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
        exit 0 ;;
    destroy)
        /bin/sed -i "/^$id /d" "$HS/ct_list"
        rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}.hostname"
        rm -f "$HS/setup_done" "$HS/admin_created"
        exit 0 ;;
    push)
        src="$1"; dst="$2"
        mkdir -p "$MK$(dirname "$dst")"
        cp "$src" "$MK$dst"
        exit 0 ;;
    exec)
        # pct exec ID -- env K=V... cmd...   (gestoppter CT → Exit 255)
        [[ "${1:-}" == "--" ]] && shift
        envs=()
        if [[ "${1:-}" == "env" ]]; then
            shift
            while [[ "${1:-}" == *=* && "${1:-}" != -* ]]; do envs+=("$1"); shift; done
        fi
        if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
            echo "mock: CT $id läuft nicht" >&2
            echo "pct exec $id (ABGELEHNT – CT gestoppt)" >> "$HS/calls.log"
            exit 255
        fi
        if [[ -f "$HS/exec_fail" ]]; then
            echo "mock: exec erzwingt Fehler" >&2
            exit 255
        fi
        INNERBIN="$MK/bin-inner"
        rewrite_path() {
            local a="$1"
            case "$a" in *"$MK"*) printf '%s' "$a"; return ;; esac
            a="${a//\/usr\/local\/bin\//$MK/usr/local/bin/}"
            a="${a//\/srv\/kept/$MK/srv/kept}"
            a="${a//\/root\//$MK/root/}"
            a="${a//\/var\/log/$MK/var/log}"
            a="${a//\/etc\//$MK/etc/}"
            printf '%s' "$a"
        }
        newargs=()
        for a in "$@"; do
            newargs+=("$(rewrite_path "$a")")
        done
        newenvs=()
        for a in ${envs[@]+"${envs[@]}"}; do
            newenvs+=("$(rewrite_path "$a")")
        done
        exec env -i PATH="$INNERBIN" \
            HARNESS_STATE="$HS" MKROOT="$MK" \
            HOME=/root TERM=dumb LANG=C.UTF-8 \
            ${newenvs[@]+"${newenvs[@]}"} \
            "${newargs[@]}"
        ;;
    enter|config|rollback|clone|resume|suspend|reboot|snapshot|delvolume|mount|resize|move|reindex|set)
        exit 0 ;;
    *)
        echo "mock-pct: unbekannter Befehl $cmd" >&2; exit 1 ;;
esac
EOF

cat > "$MK/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
sub="${1:-}"
case "$sub" in
    list)
        printf '      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n'
        [[ -s "$HS/qm_list" ]] && cat "$HS/qm_list"
        exit 0 ;;
    status)
        id="${2:-}"
        if [[ -s "$HS/qm_list" ]] && awk -v id="$id" '$1==id {found=1} END {exit !found}' "$HS/qm_list"; then
            echo "status: running"
            exit 0
        fi
        exit 2 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MK/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
TMPL_AMD="local:vztmpl/debian-13-standard_13.2-1_amd64.tar.zst"
TMPL_ARM="local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst"
case "${1:-}" in
    list)
        if [[ -f "$HS/template_downloaded" && ! -f "$HS/pveam_empty" ]]; then
            [[ -f "$HS/templates/debian-13-standard_13.2-1_amd64.tar.zst" ]] && echo "$TMPL_AMD  123456789"
            [[ -f "$HS/templates/debian-13-standard_13.6-1_arm64.tar.zst" ]] && echo "$TMPL_ARM  123456789"
        fi
        exit 0 ;;
    available)
        if [[ ! -f "$HS/pveam_empty" ]]; then
            echo "system          $TMPL_AMD  123456789"
            echo "system          $TMPL_ARM  123456789"
        fi
        exit 0 ;;
    update)   exit 0 ;;
    download)
        mkdir -p "$HS/templates"
        touch "$HS/templates/debian-13-standard_13.2-1_amd64.tar.zst"
        touch "$HS/templates/debian-13-standard_13.6-1_arm64.tar.zst"
        touch "$HS/template_downloaded"
        exit 0 ;;
esac
exit 0
EOF

cat > "$MK/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
# pvesm-Mock: pvesm status --content rootdir liefert local (dir) + local-lvm (lvmthin)
# Werte in KiB wie PVE 9 (Header mit "(KiB)"); Standard: reichlich Platz.
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
if [[ "${1:-}" == "status" ]]; then
    printf 'Name             Type     Status           Total (KiB)      Used (KiB) Available (KiB)        %%\n'
    avail_lvm=939524096    # ~896 GiB
    avail_local=100663296  # ~96 GiB
    [[ -f "$HS/thin_full" ]] && avail_lvm=8388608        # 8 GiB
    if [[ -f "$HS/all_full" ]]; then
        avail_lvm=8388608     # 8 GiB
        avail_local=12582912  # 12 GiB
    fi
    if [[ ! -f "$HS/no_thin" ]]; then
        printf 'local-lvm        lvmthin  active       1073741824       134217728       %s   12.50%%\n' "$avail_lvm"
    fi
    printf 'local            dir      active        134217728        33554432       %s   25.00%%\n' "$avail_local"
    exit 0
fi
exit 0
EOF

cat > "$MK/mock-curl" <<'EOF'
#!/usr/bin/env bash
# curl-Mock: GitHub-Releases (Binary + SHA256SUMS + latest-Redirect), Health-Checks
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
url=""; outfile=""; writefmt=""
method="GET"; data=""
prev=""
for a in "$@"; do
    if [[ "$prev" == "-o" ]]; then outfile="$a"; fi
    if [[ "$prev" == "-w" ]]; then writefmt="$a"; fi
    if [[ "$prev" == "-X" || "$prev" == "--request" ]]; then method="$a"; fi
    if [[ "$prev" == "-d" || "$prev" == "--data" || "$prev" == "--data-binary" ]]; then data="$a"; fi
    case "$a" in http://*|https://*) url="$a" ;; esac
    prev="$a"
done
echo "curl $*" >> "$HS/calls.log" 2>/dev/null || true
[[ -n "$url" ]] && echo "$url" >> "$HS/curl_urls.log" 2>/dev/null || true

gen_stub() { # $1=version
    if [[ -f "$HS/bin_broken" ]]; then
        printf '#!/usr/bin/env bash\necho "stub: kaputtes Binary" >&2\nexit 1\n'
    else
        printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "version" ]]; then echo "kept v%s (mock, go1.27.0)"; exit 0; fi\nexit 0\n' "$1"
    fi
}

case "$url" in
    https://github.com/keptbox/keptbox/releases/latest)
        [[ -f "$HS/latest_fail" ]] && exit 22
        [[ -f "$HS/latest_empty" ]] && exit 0
        ver=$(cat "$HS/latest_ver" 2>/dev/null || echo "0.9.0")
        if [[ "$writefmt" == *url_effective* ]]; then
            echo "https://github.com/keptbox/keptbox/releases/tag/v${ver}"
        fi
        exit 0 ;;
    https://github.com/keptbox/keptbox/releases/download/v*/SHA256SUMS)
        [[ -f "$HS/download_fail" ]] && exit 22
        ver="${url#*/releases/download/v}"; ver="${ver%%/*}"
        stubtmp=$(mktemp)
        gen_stub "$ver" > "$stubtmp"
        sum=$(sha256sum "$stubtmp" | awk '{print $1}')
        rm -f "$stubtmp"
        [[ -f "$HS/checksum_bad" ]] && sum="0000000000000000000000000000000000000000000000000000000000000000"
        [[ -n "$outfile" ]] || { echo "curl mock: SHA256SUMS ohne -o" >&2; exit 1; }
        {
            if [[ ! -f "$HS/sums_missing" ]]; then
                printf '%s  kept-%s-linux-amd64\n' "$sum" "$ver"
                printf '%s  kept-%s-linux-arm64\n' "$sum" "$ver"
            fi
        } > "$outfile"
        exit 0 ;;
    https://github.com/keptbox/keptbox/releases/download/v*/kept-*)
        [[ -f "$HS/download_fail" ]] && exit 22
        file="${url##*/}"
        rest="${file#kept-}"
        ver="${rest%-linux-*}"
        [[ -n "$outfile" ]] || { echo "curl mock: Binary ohne -o" >&2; exit 1; }
        gen_stub "$ver" > "$outfile"
        exit 0 ;;
    https://github.com/keptbox/keptbox/releases/download/v*/KeptBox.apk)
        [[ -f "$HS/download_fail" ]] && exit 22
        [[ -n "$outfile" ]] && printf 'APK-STUB\n' > "$outfile"
        exit 0 ;;
esac

case "$url" in
    http://127.0.0.1:*/api/v1/setup)
        if [[ "$method" == "POST" ]]; then
            if [[ -f "$HS/setup_fail" ]]; then
                [[ "$writefmt" == *http_code* ]] && echo 500
                exit 0
            fi
            if [[ -f "$HS/setup_done" ]]; then
                [[ "$writefmt" == *http_code* ]] && echo 409
                exit 0
            fi
            if [[ -z "$data" ]]; then
                [[ "$writefmt" == *http_code* ]] && echo 400
                exit 0
            fi
            printf '%s' "$data" > "$HS/admin_created"
            touch "$HS/setup_done"
            [[ "$writefmt" == *http_code* ]] && echo 201
            exit 0
        fi
        if [[ -f "$HS/setup_done" ]]; then
            printf '{"needs_setup":false}\n'
        else
            printf '{"needs_setup":true}\n'
        fi
        exit 0 ;;
esac

case "$url" in
    http://127.0.0.1:*|http://10.*|http://192.168.*)
        code="200"
        if [[ -n "${MKROOT:-}" ]]; then
            [[ -f "$HS/fail_web" ]] && code="000"
        else
            [[ -f "$HS/host_curl_fail" ]] && code="000"
        fi
        if [[ "$writefmt" == *http_code* ]]; then echo "$code"; fi
        [[ "$code" == "000" ]] && exit 7 || exit 0 ;;
esac

echo "curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

cat > "$MK/mock-systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "systemctl $*" >> "$HS/calls.log"
unitdir="$MK/etc/systemd/system"
sub="${1:-}"
shift || true
svc=""
for a in "$@"; do
    [[ "$a" == -* ]] && continue
    svc="$a"
    break
done
norm_unit() {
    case "$1" in
        *.service) printf '%s' "$1" ;;
        "")        printf '' ;;
        *)         printf '%s.service' "$1" ;;
    esac
}
need_unit() {
    local u; u=$(norm_unit "$svc")
    if [[ -n "$u" && ! -f "$unitdir/$u" ]]; then
        echo "mock-systemctl: $unitdir/$u fehlt" >&2
        return 1
    fi
    return 0
}
case "$sub" in
    daemon-reload) exit 0 ;;
    enable)
        mkdir -p "$unitdir"
        echo "${svc:-keptbox}.service" >> "$HS/enabled_units"
        exit 0 ;;
    restart)
        need_unit || exit 1
        touch "$HS/kept_active"
        echo "restart $svc" >> "$HS/restarts.log"
        exit 0 ;;
    start)
        need_unit || exit 1
        touch "$HS/kept_active"
        exit 0 ;;
    stop)
        rm -f "$HS/kept_active"
        exit 0 ;;
    is-active)
        u=$(norm_unit "$svc")
        if [[ "$u" == "keptbox.service" && -f "$HS/kept_active" ]]; then exit 0; fi
        exit 3 ;;
    is-enabled)
        exit 0 ;;
    status)
        echo "mock: ${svc:-keptbox}.service active (mock)"; exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MK/mock-journalctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "journalctl $*" >> "$HS/calls.log"
echo "-- mock journalctl: keine Einträge --"
exit 0
EOF

cat > "$MK/mock-hostname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/no_ip" ]]; then exit 0; fi
IP=$(cat "$HS/ct_ip" 2>/dev/null || echo "10.120.5.42")
if [[ "${1:-}" == "-I" ]]; then printf '%s 2601:db8::1 \n' "$IP"; exit 0; fi
echo "keptbox"; exit 0
EOF

cat > "$MK/mock-ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/no_ip" ]]; then exit 0; fi
IP=$(cat "$HS/ct_ip" 2>/dev/null || echo "10.120.5.42")
printf '2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc fq state UP group default qlen 1000\n'
printf '    inet %s/24 scope global eth0\n       valid_lft forever preferred_lft forever\n' "$IP"
exit 0
EOF

cat > "$MK/mock-getent" <<'EOF'
#!/usr/bin/env bash
# DNS-Mock: ok | fail | flaky | fail_then_ok
set -u
HS="${HARNESS_STATE:?}"
mode="ok"
[[ -f "$HS/getent_mode" ]] && mode=$(/bin/sed -n 's/^getent_mode=//p' "$HS/getent_mode")
case "$mode" in
    ok) exit 0 ;;
    fail) exit 2 ;;
    flaky)
        n=$(cat "$HS/getent_count" 2>/dev/null || echo 0)
        n=$((n+1)); echo "$n" > "$HS/getent_count"
        if [[ $((n % 4)) -eq 0 ]]; then exit 2; fi
        exit 0 ;;
    fail_then_ok)
        n=$(cat "$HS/getent_count" 2>/dev/null || echo 0)
        n=$((n+1)); echo "$n" > "$HS/getent_count"
        [[ "$n" -le 9 ]] && exit 2
        exit 0 ;;
esac
exit 0
EOF

cat > "$MK/mock-aptget" <<'EOF'
#!/usr/bin/env bash
# apt-Mock: "installiert" curl in die Inner-Fakebin (Bootstrap-Reihenfolge)
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
INNERBIN_DIR="$MK/bin-inner"
echo "apt-get $*" >> "$HS/calls.log"
if [[ "${1:-}" == "install" ]]; then
    for a in "$@"; do
        if [[ "$a" == "curl" && ! -e "$INNERBIN_DIR/curl" ]]; then
            ln -sf "$MK/mock-curl" "$INNERBIN_DIR/curl"
        fi
        if [[ "$a" == "ca-certificates" ]]; then
            mkdir -p "$MK/etc/ssl/certs"
            touch "$MK/etc/ssl/certs/ca-certificates.crt"
        fi
    done
fi
exit 0
EOF

cat > "$MK/mock-useradd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "useradd $*" >> "$HS/calls.log"
for a in "$@"; do
    case "$a" in
        kept) touch "$HS/user_kept" ;;
        --user-group) touch "$HS/group_kept" ;;
    esac
done
exit 0
EOF

cat > "$MK/mock-groupadd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "groupadd $*" >> "$HS/calls.log"
touch "$HS/group_kept"
exit 0
EOF

cat > "$MK/mock-id" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-u" ]]; then
    if [[ "${2:-}" == "kept" ]]; then
        [[ -f "$HS/user_kept" ]] && { echo 999; exit 0; }
        exit 1
    fi
    echo 0; exit 0
fi
exit 0
EOF

cat > "$MK/mock-chown" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "chown $*" >> "$HS/calls.log"
exit 0
EOF

cat > "$MK/mock-sysctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "sysctl $*" >> "$HS/calls.log"
exit 0
EOF

chmod +x "$MK"/mock-* "$MK"/bin-host/* "$MK"/bin-inner/* 2>/dev/null

# ── Runner ─────────────────────────────────────────────────────────────────
reset_state() {
    rm -rf "$HS" "$MK/etc/systemd/system" "$MK/usr/local/bin/kept" "$MK/usr/local/bin/kept.new" "$MK/srv/kept" 2>/dev/null
    mkdir -p "$HS" "$HS/templates" "$MK/etc/systemd/system" "$MK/etc/sysctl.d" \
        "$MK/etc/dhcp" "$MK/etc/ssl/certs" "$MK/root" "$MK/var/log" "$MK/tmp" \
        "$MK/usr/local/bin" "$MK/srv/kept"
    touch "$MK/etc/ssl/certs/ca-certificates.crt"
    echo "$CT_IP" > "$HS/ct_ip"
    echo "x86_64" > "$HS/uname_m"
    : > "$HS/ct_list"
    : > "$HS/qm_list"
    echo "getent_mode=ok" > "$HS/getent_mode"
    echo "$VER" > "$HS/latest_ver"
    touch "$HS/template_downloaded"
    touch "$HS/templates/debian-13-standard_13.2-1_amd64.tar.zst"
    touch "$HS/templates/debian-13-standard_13.6-1_arm64.tar.zst"
    unseed_inner_curl
}
run_installer() {
    ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
        KEPTBOX_LOG_FILE="$CUR_DIR/installer.log" \
        bash "$SCRIPT" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
    local ec=$?
    "$REAL_SLEEP" 0.1   # tee-Prozess des Installer-Logs zu Ende schreiben lassen
    echo $ec
}
run_installer_env() { # "K=V K2=V2" [args...]
    local envs="$1"; shift
    local -a ev=()
    read -r -a ev <<< "$envs"
    ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
        KEPTBOX_LOG_FILE="$CUR_DIR/installer.log" "${ev[@]}" \
        bash "$SCRIPT" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
    local ec=$?
    "$REAL_SLEEP" 0.1
    echo $ec
}
run_installer_bash_c() { # ECHTES bash -c-Muster: Option wird als $0 geliefert
    ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
        KEPTBOX_LOG_FILE="$CUR_DIR/installer.log" \
        bash -c "$(cat "$SCRIPT")" "--status" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
    local ec=$?
    "$REAL_SLEEP" 0.1
    echo $ec
}
seed_ct() { # laufender CT mit installierter KeptBox (alte Version 0.8.0, Port 8080)
    reset_state
    echo "200 running keptbox" > "$HS/ct_list"
    echo "running" > "$HS/ct_200.status"
    echo "keptbox" > "$HS/ct_200.hostname"
    seed_inner_curl
    touch "$HS/kept_active" "$HS/setup_done"
    cat > "$MK/etc/systemd/system/keptbox.service" <<UNITSEED
[Unit]
Description=KeptBox
[Service]
User=kept
Environment=KEPT_DATA_DIR=$MK/srv/kept
Environment=KEPT_LISTEN=:8080
ExecStart=/usr/local/bin/kept serve
UNITSEED
    cat > "$MK/usr/local/bin/kept" <<'STUBOLD'
#!/usr/bin/env bash
if [[ "${1:-}" == "version" ]]; then echo "kept v0.8.0 (old, go1.27.0)"; exit 0; fi
exit 0
STUBOLD
    chmod +x "$MK/usr/local/bin/kept"
}

UNIT_PATH="$MK/etc/systemd/system/keptbox.service"
BIN_MOCK="$MK/usr/local/bin/kept"

echo "════════════════════════════════════════════════════════════"
echo " 🧪 KeptBox-Proxmox Harness – $(date +%H:%M:%S)"
echo "════════════════════════════════════════════════════════════"

# ════════════════ A. Argumente & Grundlagen ════════════════
t "--help"
ec=$(run_installer --help); assert_exit 0 "$ec"
assert_out "KeptBox – Proxmox-Installer"
assert_out "--update"
assert_out "--version"
assert_out "--rootfs"

t "unbekannte Option"
ec=$(run_installer --schnulli); assert_exit 1 "$ec"
assert_out "Unbekannte Option: --schnulli"

t "--port ungültig (Text)"
ec=$(run_installer --port abc); assert_exit 1 "$ec"
assert_out "Ungültiger Port: 'abc'"

t "--port ungültig (>65535)"
ec=$(run_installer --port 70000); assert_exit 1 "$ec"
assert_out "Ungültiger Port: '70000'"

t "--rootfs zu klein"
ec=$(run_installer --rootfs 2); assert_exit 1 "$ec"
assert_out "Ungültige Disk-Größe: '2'"

t "--cores 0"
ec=$(run_installer --cores 0); assert_exit 1 "$ec"
assert_out "Ungültige CPU-Anzahl"

t "--memory zu klein"
ec=$(run_installer --memory 256); assert_exit 1 "$ec"
assert_out "Ungültige RAM-Größe"

t "--id nicht numerisch"
ec=$(run_installer --id abc); assert_exit 1 "$ec"
assert_out "Ungültige Container-ID"

t "--version ungültig"
ec=$(run_installer --version "abc def"); assert_exit 1 "$ec"
assert_out "Ungültige KeptBox-Version"

t "--id ohne Wert"
ec=$(run_installer --id); assert_exit 1 "$ec"
assert_out "Option --id braucht einen Wert"

t "statische IP ohne Gateway"
ec=$(run_installer --ip 192.168.178.50/24); assert_exit 1 "$ec"
assert_out "verlangt --gateway"

t "--ip ungültig"
ec=$(run_installer --ip "kaputt"); assert_exit 1 "$ec"
assert_out "Ungültige --ip-Angabe"

t "--tz ungültig"
ec=$(run_installer --tz "Europe/Berlin; rm -rf /"); assert_exit 1 "$ec"
assert_out "Ungültige Zeitzone"

t "--hostname ungültig"
ec=$(run_installer --hostname "Bad_Name"); assert_exit 1 "$ec"
assert_out "Ungültiger Hostname"

t "\$0-Fallback (bash -c-Muster: Option als \$0)"
seed_ct
ec=$(run_installer_bash_c); assert_exit 0 "$ec"
assert_out "Status KeptBox"
assert_out "Service:   keptbox läuft"

t "nächste freie CT-ID (pct 200/201 + VM 202 belegt → 203)"
reset_state
printf '200 running foo\n201 running bar\n' > "$HS/ct_list"
printf '202 dummy_vm running 2048 32 -\n' > "$HS/qm_list"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Nächste freie CT-ID: 203"
assert_fcontains "$HS/ct_203.create" "hostname keptbox"

t "explizite --id belegt (CT)"
reset_state
printf '200 running foo\n' > "$HS/ct_list"
echo "running" > "$HS/ct_200.status"
ec=$(run_installer --id 200); assert_exit 1 "$ec"
assert_out "ID 200 ist bereits belegt"

t "explizite --id belegt (VM)"
reset_state
printf '205 dummy_vm running 2048 32 -\n' > "$HS/qm_list"
ec=$(run_installer --id 205); assert_exit 1 "$ec"
assert_out "ID 205 ist bereits belegt"

t "--storage unbekannt"
reset_state
ec=$(run_installer --storage gibtsnicht); assert_exit 1 "$ec"
assert_out "Storage 'gibtsnicht' existiert nicht"

t "--sshkey Datei fehlt"
reset_state
ec=$(run_installer --sshkey /nonexistent/id.pub); assert_exit 1 "$ec"
assert_out "SSH-Key-Datei nicht gefunden"

# ════════════════ B. Install End-to-End ════════════════
t "Install End-to-End (nacktes Debian: curl+ca-certificates bootstrappen)"
reset_state
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Container-IP: $CT_IP"
assert_out "DNS im Container funktioniert (3x bestätigt)"
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool, 896.0 GB frei)"
assert_out "Template: debian-13-standard_13.2-1_amd64.tar.zst (arch amd64)"
assert_fcontains "$HS/ct_200.create" "--unprivileged 1"
assert_fcontains "$HS/ct_200.create" "nesting=1,keyctl=1"
assert_fcontains "$HS/ct_200.create" "onboot 1"
assert_fcontains "$HS/ct_200.create" "memory 2048"
assert_fcontains "$HS/ct_200.create" "swap 1024"
assert_fcontains "$HS/ct_200.create" "cores 2"
assert_fcontains "$HS/ct_200.create" "rootfs local-lvm:16"
assert_fcontains "$HS/ct_200.create" "hostname keptbox"
assert_fcontains "$HS/ct_200.create" "firewall=0"
assert_fcontains "$HS/ct_200.create" "description KeptBox"
assert_calls 1 "apt-get install"
assert_calls 1 "ca-certificates"
assert_url "https://github.com/keptbox/keptbox/releases/download/v${VER}/kept-${VER}-linux-amd64"
assert_url "https://github.com/keptbox/keptbox/releases/download/v${VER}/SHA256SUMS"
assert_out "Zielversion: v${VER} (linux-amd64)"
assert_out "SHA-256 verifiziert: kept-${VER}-linux-amd64"
assert_out "Binary startet: kept v${VER} (mock, go1.27.0)"
assert_out "Binary installiert: ${BIN_MOCK}"
assert_file "$HS/user_kept"
assert_file "$BIN_MOCK"
if [[ -x "$BIN_MOCK" ]]; then pass "Binary ist ausführbar"; else fail "Binary nicht ausführbar"; fi
assert_fcontains "$UNIT_PATH" "User=kept"
assert_fcontains "$UNIT_PATH" "Group=kept"
assert_fcontains "$UNIT_PATH" "Environment=KEPT_DATA_DIR=$MK/srv/kept"
assert_fcontains "$UNIT_PATH" "Environment=KEPT_LISTEN=:8080"
assert_fcontains "$UNIT_PATH" "ExecStart=$BIN_MOCK serve"
assert_fcontains "$UNIT_PATH" "Restart=always"
assert_fcontains "$UNIT_PATH" "ProtectSystem=strict"
assert_fcontains "$UNIT_PATH" "ReadWritePaths=$MK/srv/kept"
assert_fcontains "$UNIT_PATH" "WantedBy=multi-user.target"
assert_no_fcontains "$UNIT_PATH" "127.0.0.1:8080"
assert_fcontains "$MK/etc/sysctl.d/99-keptbox.conf" "fs.inotify.max_user_watches = 1048576"
assert_fcontains "$HS/enabled_units" "keptbox.service"
assert_file "$HS/kept_active"
assert_out "Service keptbox läuft (systemctl is-active)"
assert_out "Health-Check im Container: HTTP 200 (/api/v1/health)"
assert_out "Vom Host erreichbar: http://$CT_IP:8080 (HTTP 200 auf /api/v1/health)"
assert_out "🗂️  KeptBox ist bereit!"
assert_out "Web-UI:     http://$CT_IP:8080"
assert_out "Erste Schritte:"
assert_out "Android-App"
assert_out "https://github.com/keptbox/keptbox/releases"

t "Install mit statischer IP + allen Optionen + Versions-Pin"
reset_state
ec=$(run_installer --ip 192.168.1.50/24 --gateway 192.168.1.1 --rootfs 50 \
     --cores 4 --memory 4096 --swap 2048 --port 9090 --version 0.8.1 \
     --hostname mybox --id 250 --tz Europe/Vienna); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_250.create" "ip=192.168.1.50/24,gateway=192.168.1.1"
assert_fcontains "$HS/ct_250.create" "memory 4096"
assert_fcontains "$HS/ct_250.create" "cores 4"
assert_fcontains "$HS/ct_250.create" "swap 2048"
assert_fcontains "$HS/ct_250.create" "rootfs local-lvm:50"
assert_fcontains "$HS/ct_250.create" "hostname mybox"
assert_fcontains "$UNIT_PATH" "Environment=KEPT_LISTEN=:9090"
assert_fcontains "$UNIT_PATH" "Environment=TZ=Europe/Vienna"
assert_url "https://github.com/keptbox/keptbox/releases/download/v0.8.1/kept-0.8.1-linux-amd64"
assert_no_url "https://github.com/keptbox/keptbox/releases/latest"
assert_out "Zielversion: v0.8.1 (linux-amd64)"
assert_out "Web-UI:     http://192.168.1.50:9090"
assert_out "Vom Host erreichbar: http://192.168.1.50:9090 (HTTP 200"

t "Install mit lokalem SSH-Key"
reset_state
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockKey test@mock\n' > "$CUR_DIR/id.pub"
ec=$(run_installer --sshkey "$CUR_DIR/id.pub"); assert_exit 0 "$ec"
assert_out "SSH-Public-Key wird in den Container installiert"
assert_fcontains "$HS/ct_200.create" "--ssh-public-keys"

t "--non-interactive (Default-Werte ohne Rückfragen)"
reset_state
ec=$(run_installer --non-interactive); assert_exit 0 "$ec"
assert_file "$HS/ct_200.create"
assert_fcontains "$UNIT_PATH" "Environment=KEPT_LISTEN=:8080"

t "Umgebungsvariablen (CT_ID/CT_CORES/CT_ROOTFS/CT_MEMORY)"
reset_state
ec=$(run_installer_env "CT_ID=210 CT_CORES=3 CT_ROOTFS=20 CT_MEMORY=3072"); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_210.create" "memory 3072"
assert_fcontains "$HS/ct_210.create" "cores 3"
assert_fcontains "$HS/ct_210.create" "rootfs local-lvm:20"

t "arm64-Host → arm64-Template + arm64-Binary"
reset_state
echo "aarch64" > "$HS/uname_m"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Template: debian-13-standard_13.6-1_arm64.tar.zst (arch arm64)"
assert_url "https://github.com/keptbox/keptbox/releases/download/v${VER}/kept-${VER}-linux-arm64"
assert_out "Zielversion: v${VER} (linux-arm64)"
assert_fcontains "$HS/ct_200.create" "debian-13-standard_13.6-1_arm64"

t "nicht unterstützte Host-Architektur (riscv64)"
reset_state
echo "riscv64" > "$HS/uname_m"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "wird nicht unterstützt (amd64/arm64 erwartet)"

t "Template fehlt → pveam download"
reset_state
rm -f "$HS/template_downloaded" "$HS/templates/debian-13-standard_13.2-1_amd64.tar.zst" "$HS/templates/debian-13-standard_13.6-1_arm64.tar.zst"
ec=$(run_installer); assert_exit 0 "$ec"
assert_calls 1 "pveam download local debian-13-standard"
assert_out "Template: debian-13-standard_13.2-1_amd64.tar.zst (arch amd64)"

t "DNS-Fallback (fail_then_ok) → resolv.conf + Hook"
reset_state
echo "getent_mode=fail_then_ok" > "$HS/getent_mode"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "DNS-Fallback aktiv und gegen DHCP-Überschreiben geschützt"
assert_file "$MK/etc/resolv.conf"
assert_fcontains "$MK/etc/dhcp/dhclient-enter-hooks.d/no-dns" "make_resolv_conf"

t "DNS permanent kaputt → die()"
reset_state
echo "getent_mode=fail" > "$HS/getent_mode"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "DNS im Container weiterhin ohne Funktion"

t "Admin-Konto wird beim Install automatisch angelegt + Zugangsdaten in der Summary"
reset_state
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Admin-Konto angelegt: admin (admin@keptbox.local)"
assert_file "$HS/admin_created"
assert_fcontains "$HS/admin_created" '"username":"admin"'
assert_fcontains "$HS/admin_created" '"email":"admin@keptbox.local"'
pw=$(sed -n 's/.*"password":"\([^"]*\)".*/\1/p' "$HS/admin_created")
if [[ ${#pw} -eq 20 ]]; then pass "Admin-Passwort 20 Zeichen generiert"; else fail "Admin-Passwort unerwartet lang: ${#pw}"; fi
assert_out "👤 Login:      admin / ${pw}"
assert_out "Benutzer: admin"
assert_out "Passwort: ${pw}"

t "Admin-Flags (--admin-user / --admin-email / --admin-password)"
reset_state
ec=$(run_installer --admin-user chef --admin-email chef@example.org --admin-password 'StartPasswort123'); assert_exit 0 "$ec"
assert_fcontains "$HS/admin_created" '"username":"chef"'
assert_fcontains "$HS/admin_created" '"email":"chef@example.org"'
assert_fcontains "$HS/admin_created" '"password":"StartPasswort123"'
assert_out "👤 Login:      chef / StartPasswort123"
assert_out "Admin-Konto angelegt: chef (chef@example.org)"

t "--no-admin: kein Konto anlegen, Hinweis auf Web-UI"
reset_state
ec=$(run_installer --no-admin); assert_exit 0 "$ec"
assert_out "wird nicht automatisch angelegt (--no-admin)"
assert_out "beim ersten Besuch das Administrator-Konto anlegen"
assert_no_file "$HS/admin_created"
assert_no_out "👤 Login:"

t "Admin-Konto existiert bei --update → kein Reset, keine Zugangsdaten"
seed_ct
ec=$(run_installer --update); assert_exit 0 "$ec"
assert_out "Admin-Konto existiert bereits"
assert_no_file "$HS/admin_created"
assert_no_out "👤 Login:"

t "--update ohne bestehendes Konto legt Admin an und zeigt Daten"
seed_ct
rm -f "$HS/setup_done"
ec=$(run_installer --update); assert_exit 0 "$ec"
assert_out "Admin-Konto angelegt: admin"
assert_file "$HS/admin_created"
assert_out "👤 Login:      admin / "

t "Admin-Anlage schlägt fehl (HTTP 500) → Warnung, Installation trotzdem erfolgreich"
reset_state
touch "$HS/setup_fail"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Admin-Konto konnte nicht automatisch angelegt werden (HTTP 500)"
assert_file "$HS/ct_200.create"
assert_no_file "$HS/admin_created"
assert_out "beim ersten Besuch das Administrator-Konto anlegen"

t "Admin-Validierung: Benutzer / E-Mail / Passwort ungültig"
reset_state
ec=$(run_installer --admin-user "ADMIN!"); assert_exit 1 "$ec"; assert_out "Ungültiger Admin-Benutzername"
ec=$(run_installer --admin-email "kaputt"); assert_exit 1 "$ec"; assert_out "Ungültige Admin-E-Mail"
ec=$(run_installer --admin-password "kurz"); assert_exit 1 "$ec"; assert_out "mindestens 10 Zeichen"
ec=$(run_installer --admin-password 'mit"quote123'); assert_exit 1 "$ec"; assert_out "keine Anführungszeichen"
ec=$(run_installer --admin-password); assert_exit 1 "$ec"; assert_out "Option --admin-password braucht einen Wert"

t "Thin-Pool zu voll (8 GB < 16 GB) → automatisch 'local' + Warnung"
reset_state
touch "$HS/thin_full"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Thin-Pool 'local-lvm' hat nur 8.0 GB frei (< 16 GB) – nutze 'local' (96.0 GB frei)"
assert_fcontains "$HS/ct_200.create" "rootfs local:16"
assert_no_fcontains "$HS/ct_200.create" "rootfs local-lvm"

t "kein Storage groß genug → größter mit Warnung (sparse)"
reset_state
touch "$HS/all_full"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Kein Storage hat 16 GB frei – nutze 'local' mit 12.0 GB frei"
assert_fcontains "$HS/ct_200.create" "rootfs local:16"

t "kein Thin-Pool vorhanden → 'local' (dir)"
reset_state
touch "$HS/no_thin"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local (96.0 GB frei)"
assert_fcontains "$HS/ct_200.create" "rootfs local:16"

# ════════════════ C. Sicherheit / Fehlerfälle ════════════════
t "SHA-256-Mismatch → Abbruch, nichts installiert"
reset_state
touch "$HS/checksum_bad"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "SHA-256-Prüfung FEHLGESCHLAGEN"
assert_no_file "$BIN_MOCK"
assert_no_file "$HS/kept_active"
assert_no_calls "systemctl restart"

t "Download-Fehler → Abbruch"
reset_state
touch "$HS/download_fail"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "Download fehlgeschlagen"
assert_no_file "$BIN_MOCK"

t "SHA256SUMS ohne passende Zeile → Abbruch"
reset_state
touch "$HS/sums_missing"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "Keine SHA-256-Summe für kept-${VER}-linux-amd64"

t "Neueste Version nicht ermittelbar → klare Meldung"
reset_state
touch "$HS/latest_fail"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "KeptBox-Version konnte nicht ermittelt werden"
assert_out "--version 0.9.0"

t "Defektes Binary (version schlägt fehl) → Abbruch, alter Stand bleibt"
reset_state
touch "$HS/bin_broken"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "Neues Binary startet nicht"
assert_no_file "$BIN_MOCK"

t "Health-Check schlägt fehl → Diagnose + die()"
reset_state
touch "$HS/fail_web"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "KeptBox-Health-Check antwortet nicht"
assert_calls 1 "systemctl status keptbox"
assert_calls 1 "journalctl -u keptbox"

t "Health im CT OK, aber vom Host nicht erreichbar → Warnung (kein Abbruch)"
reset_state
touch "$HS/host_curl_fail"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Health-Check im Container: HTTP 200"
assert_out "vom Proxmox-Host nicht erreichbar (HTTP 000"

t "pct create --start scheitert still (spawn_fail) → Diagnose + die()"
reset_state
touch "$HS/spawn_fail"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "startet nicht"
assert_out "Failed to spawn container"

# ════════════════ D. Bestehende CTs / Update / Force ════════════════
t "bestehender CT (gleicher Hostname) ohne --update → die()"
reset_state
printf '200 running keptbox\n' > "$HS/ct_list"
echo "running" > "$HS/ct_200.status"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "existiert bereits"
assert_out "Update:  "
assert_out "--force"

t "--force: bestehenden CT löschen und neu anlegen"
seed_ct
ec=$(run_installer --force); assert_exit 0 "$ec"
assert_calls 1 "pct stop 200"
assert_calls 1 "pct destroy 200 --purge"
assert_file "$HS/ct_200.create"
assert_out "KeptBox ist bereit"

t "--update: Binary erneuern, Daten/Unit behalten, Version 0.8.0 → 0.9.0"
seed_ct
ec=$(run_installer --update); assert_exit 0 "$ec"
assert_out "Installierte Version: kept v0.8.0 (old, go1.27.0)"
assert_url "https://github.com/keptbox/keptbox/releases/download/v${VER}/kept-${VER}-linux-amd64"
assert_out "Update abgeschlossen"
assert_out "→ kept v${VER} (mock, go1.27.0)"
assert_fcontains "$UNIT_PATH" "Environment=KEPT_LISTEN=:8080"
assert_fcontains "$UNIT_PATH" "Environment=KEPT_DATA_DIR=$MK/srv/kept"
assert_calls 1 "systemctl restart keptbox.service"
if /bin/grep -q "kept v${VER}" "$BIN_MOCK" 2>/dev/null; then pass "Binary wurde ersetzt (neue Version)"; else fail "Binary nicht ersetzt"; fi

t "--update übernimmt abweichenden Port aus bestehender Unit (8443)"
seed_ct
/bin/sed -i 's|Environment=KEPT_LISTEN=:8080|Environment=KEPT_LISTEN=:8443|' "$UNIT_PATH"
ec=$(run_installer --update); assert_exit 0 "$ec"
assert_fcontains "$UNIT_PATH" "Environment=KEPT_LISTEN=:8443"
assert_out "http://$CT_IP:8443"
assert_calls 1 "http://127.0.0.1:8443/api/v1/health"

t "--update mit --port 7070 überschreibt Port"
seed_ct
/bin/sed -i 's|Environment=KEPT_LISTEN=:8080|Environment=KEPT_LISTEN=:8443|' "$UNIT_PATH"
ec=$(run_installer --update --port 7070); assert_exit 0 "$ec"
assert_fcontains "$UNIT_PATH" "Environment=KEPT_LISTEN=:7070"
assert_out "Web-UI:     http://$CT_IP:7070"
assert_calls 1 "http://127.0.0.1:7070/api/v1/health"

t "--update auf gestopptem CT → startet ihn vorher"
seed_ct
echo "stopped" > "$HS/ct_200.status"
printf '200 stopped keptbox\n' > "$HS/ct_list"
ec=$(run_installer --update); assert_exit 0 "$ec"
assert_calls 1 "pct start 200"
assert_out "Container läuft"
assert_out "Update abgeschlossen"

t "--update ohne vorhandenen CT → die()"
reset_state
ec=$(run_installer --update); assert_exit 1 "$ec"
assert_out "Kein Container mit Hostname 'keptbox' gefunden"

t "--update mit defektem neuem Binary → altes Binary bleibt intakt"
seed_ct
touch "$HS/bin_broken"
ec=$(run_installer --update); assert_exit 1 "$ec"
assert_out "Neues Binary startet nicht"
if /bin/grep -q "v0.8.0" "$BIN_MOCK" 2>/dev/null; then pass "Altes Binary (v0.8.0) unverändert vorhanden"; else fail "Altes Binary wurde beschädigt/entfernt"; fi

t "--update mit --version 0.8.5 lädt genau diese Version"
seed_ct
ec=$(run_installer --update --version 0.8.5); assert_exit 0 "$ec"
assert_url "https://github.com/keptbox/keptbox/releases/download/v0.8.5/kept-0.8.5-linux-amd64"
assert_out "→ kept v0.8.5 (mock, go1.27.0)"

# ════════════════ E. Status ════════════════
t "--status (laufend, alles gesund)"
seed_ct
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "Status KeptBox"
assert_out "Service:   keptbox läuft (systemctl is-active)"
assert_out "Version:   kept v0.8.0 (old, go1.27.0)"
assert_out "Health:    im Container HTTP 200 (/api/v1/health auf Port 8080)"
assert_out "Web-UI:    http://$CT_IP:8080  (HTTP 200)"
assert_out "Daten:     $MK/srv/kept | Port: 8080"

t "--status: Service läuft nicht"
seed_ct
rm -f "$HS/kept_active"
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "Service:   keptbox läuft NICHT"

t "--status: gestoppter CT → Start-Hinweis"
seed_ct
echo "stopped" > "$HS/ct_200.status"
printf '200 stopped keptbox\n' > "$HS/ct_list"
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "nicht gestartet (stopped)"
assert_out "Starten:    pct start 200"

t "--status: Host-curl_fail → Warnung mit HTTP 000"
seed_ct
touch "$HS/host_curl_fail"
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "HTTP-Code 000 von http://$CT_IP:8080"

t "--status: Health im CT 000"
seed_ct
touch "$HS/fail_web"
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "Health:    im Container HTTP 000"

t "--status ohne CT → Hinweis + Install-Befehl (exit 0)"
reset_state
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "Kein Container mit Hostname 'keptbox' gefunden"

# ════════════════ F. Uninstall ════════════════
t "--uninstall ohne CT → nichts zu tun (exit 0)"
reset_state
ec=$(run_installer --uninstall); assert_exit 0 "$ec"
assert_out "nichts zu tun"

t "--uninstall ohne --yes auf nicht-TTY → Abbruch mit Hinweis"
seed_ct
ec=$(run_installer --uninstall); assert_exit 1 "$ec"
assert_out "Keine Bestätigung erhalten"
assert_no_calls "pct destroy 200"

t "--uninstall --yes → CT stoppen + löschen"
seed_ct
ec=$(run_installer --uninstall --yes); assert_exit 0 "$ec"
assert_out "Container 200 entfernt"
assert_calls 1 "pct stop 200"
assert_calls 1 "pct destroy 200 --purge"

# ════════════════ G. Debug ════════════════
t "--debug --help → Trace aktiv, exit 0"
ec=$(run_installer --debug --help); assert_exit 0 "$ec"
assert_out "KeptBox – Proxmox-Installer"
assert_out "+ "

# ════════════════ Zusammenfassung ════════════════
echo "════════════════════════════════════════════════════════════"
echo " Ergebnis: $PASSED bestanden, $FAILED fehlgeschlagen"
echo "════════════════════════════════════════════════════════════"
if [[ "$FAILED" -gt 0 ]]; then
    KEEP=1   # Trap überlebt lassen – Artefakte für Fehlersuche
    echo "(Behalten für Fehlersuche: $MK)"
    exit 1
fi
exit 0
