#!/usr/bin/env bash
# =============================================================================
#  🗂️  KeptBox – One-Click-Installer (Proxmox VE, LXC)
#  https://github.com/HatchetMan111/KeptBoxServer
#
#  Erstellt einen unprivilegierten LXC-Container und installiert darin
#  KeptBox (https://github.com/keptbox/keptbox, AGPL-3.0): die private,
#  selbstgehostete Cloud für Dateien, Fotos und Handy-Backups – ein einzelnes
#  Go-Programm mit eingebauter Web-App (Svelte), SQLite und Android-App.
#
#  Architektur im Container:
#    - Fertiges Release-Binary kept-<version>-linux-<arch> von GitHub
#      (kein Go/Node-Build im CT!) + SHA-256-Prüfung über SHA256SUMS
#    - Systemuser "kept", Daten unter /srv/kept (Dateien als ganz normale
#      Dateien in /srv/kept/files/<username>/)
#    - systemd-Unit keptbox.service (gehärtet wie die Upstream-Vorlage),
#      KEPT_LISTEN=:8080, KEPT_DATA_DIR=/srv/kept, Zeitzone Europe/Berlin
#    - Helfer (ffmpeg, Python/OpenCV für Gesichter, ~185 MB Download /
#      ~500 MB entpackt) lädt KeptBox auf x86-64 beim ersten Start selbst
#      in den Datenordner (.kept/helpers) – kein apt-Paket nötig
#    - Web-UI/API auf Port 8080, Health-Check unter /api/v1/health
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)"
#
#  Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " --id 210 --ip 192.168.1.50/24 --gateway 192.168.1.1 --rootfs 100
#
#  Update / Deinstall / Status / Debug:
#    ... " --update | ... " --uninstall | ... " --status | ... " --debug
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) sind Absicht
set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.1.0"   # wird in --status/-Logs ausgegeben – hilft bei Fehlersuche
APP_NAME="KeptBox"
APP_SLUG="keptbox"
UPSTREAM_OWNER="keptbox"
UPSTREAM_REPO="keptbox"
# Pfade im Container (per env überschreibbar – der Mock-Harness nutzt das)
APP_DIR="${APP_DIR:-/srv/kept}"            # Datenordner (KEPT_DATA_DIR), Upstream-Default /srv/kept
BIN_PATH="${BIN_PATH:-/usr/local/bin/kept}" # Release-Binary
SERVICE_NAME="${SERVICE_NAME:-keptbox}"
UNIT_DIR="/etc/systemd/system"
SYSCTL_DIR="/etc/sysctl.d"
HEALTH_PATH="/api/v1/health"
# Host-/CT-Einstellungen (Defaults per Umgebungsvariable überschreibbar)
CT_ID="${CT_ID:-${CTID:-}}"       # leer = automatisch nächste freie ID ab ID_SCAN_START
ID_SCAN_START=200
CT_HOSTNAME="${CT_HOSTNAME:-keptbox}"
CT_STORAGE="${CT_STORAGE:-${STORAGE:-}}"   # leer = automatisch (Thin-Pool zuerst)
CT_ROOTFS="${CT_ROOTFS:-${DISK:-16}}"      # GB – Binary + Helfer (~0,5 GB) + Spielraum; Daten wachsen mit
CT_CORES="${CT_CORES:-${CPU:-2}}"          # vCPU – Vorschauen/Gesichter sind CPU-lastig
CT_MEMORY="${CT_MEMORY:-${RAM:-2048}}"     # MB – ~60 MB idle, Vorschauen/Gesichter brauchen Luft
CT_SWAP="${CT_SWAP:-1024}"                 # MB Puffer für Vorschau-/Helfer-Spitzen
CT_BRIDGE="${CT_BRIDGE:-${BRIDGE:-vmbr0}}"
CT_IP="${CT_IP:-${STATIC_IP:-dhcp}}"       # dhcp oder CIDR, z. B. 192.168.1.50/24
CT_GATEWAY="${CT_GATEWAY:-${GATEWAY:-}}"   # nur bei statischer IP nötig
CT_PASSWORD="${CT_PASSWORD:-}"             # leer = automatisch generieren
CT_SSHKEY="${CT_SSHKEY:-}"                 # Pfad ODER URL zu einer Public-Key-Datei (optional)
SSH_KEY_FILE=""                            # aufgelöste Key-Datei für pct create
UNPRIV="${UNPRIV:-1}"                      # 0 nur mit --privileged (nicht empfohlen)
APP_PORT="${APP_PORT:-${PORT:-8080}}"      # Web-UI/API-Port (Upstream-Default 8080)
PORT_SET=false
TZ_NAME="${TZ_NAME:-}"                     # leer = Zeitzone des Proxmox-Hosts übernehmen
KEPT_VERSION="${KEPT_VERSION:-}"           # leer = neueste Version von GitHub; sonst z. B. 0.9.0
ADMIN_USER="${ADMIN_USER:-admin}"          # KeptBox-Admin-Konto (wird beim Setup automatisch angelegt)
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@keptbox.local}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"       # leer = automatisch generieren (20 Hex-Zeichen)
NO_ADMIN=false                             # --no-admin: Admin-Konto nicht automatisch anlegen
ADMIN_CREATED=false                        # Admin-Konto in diesem Lauf angelegt
ADMIN_EXISTS=false                         # Admin-Konto war bereits vorhanden
INSTALLED_VERSION=""                       # von `kept version` gelesen (Summary/Status)
OLD_VERSION=""                             # vor --update gelesen
UPDATE=false
UNINSTALL=false
STATUS_CHECK=false
FORCE_RECREATE=false
ASSUME_YES=false
NON_INTERACTIVE=false
INTERACTIVE=false
TMP_DIR=""
LOG_FILE="${KEPTBOX_LOG_FILE:-/tmp/${APP_SLUG}-installer-$(date +%Y%m%d-%H%M%S).log}"
# Der fertige Einzeiler für Hinweise/Fehlerausgaben – exakt kopierbar (Optionen
# hinter dem schließenden Anführungszeichen; der Installer erkennt sie via $0-Fallback)
# shellcheck disable=SC2016  # Absicht: Literal, das zum Ausgeben gedacht ist
ONE_LINER='bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)"'

# ── Farben & Logging ───────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'; BOLD='\033[1m'

info()  { echo -e "${BLUE}ℹ${NC}  $1"; }
ok()    { echo -e "${GREEN}✔${NC}  $1"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $1"; }
err()   { echo -e "${RED}✘${NC}  $1" >&2; }
die()   { err "$1"; exit 1; }
header(){ echo -e "\n${CYAN}${BOLD}━━━ $1 ━━━${NC}"; }

# ── Vollständiges Log mitschneiden (Debugging-Anforderung) ─────────────────
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
exec > >(tee "$LOG_FILE") 2>&1

# ── Cleanup & Fehlerkette ──────────────────────────────────────────────────
cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

on_error() {
    local ec=$1 line=$2 cmd=$3
    err "Installationsfehler – Exit-Code ${ec} in Zeile ${line}"
    err "Fehlgeschlagener Befehl: ${cmd}"
    if [[ -f "$LOG_FILE" ]]; then
        info "Letzte Logzeilen (${LOG_FILE}):"
        tail -n 20 "$LOG_FILE" | sed 's/^/    /' || true
    fi
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
        info "Container-Logs (Setup + KeptBox):"
        pct exec "$CT_ID" -- sh -c '
            tail -n 40 /var/log/keptbox-setup.log 2>/dev/null
            echo "--- systemctl status keptbox ---"
            systemctl status keptbox --no-pager -l 2>/dev/null | tail -n 20 || true
            echo "--- journalctl -u keptbox ---"
            journalctl -u keptbox -n 40 --no-pager 2>/dev/null || true
        ' 2>/dev/null | sed 's/^/    /' || true
        info "Container $CT_ID wurde NICHT gelöscht – Inspektion: pct enter $CT_ID"
        info "Aufräumen: pct stop $CT_ID && pct destroy $CT_ID --purge"
    fi
    info "Vollständiges Log: $LOG_FILE"
    info "Neu ausführen mit vollem bash -x-Trace (exakter Befehl):"
    echo "    ${ONE_LINER} --debug"
    exit "$ec"
}
trap 'on_error $? $LINENO "$BASH_COMMAND"' ERR

# ── Debug-Modus (voller bash -x-Trace) ─────────────────────────────────────
# (Vor parse_args, damit --debug selbst noch mitgetraced wird.)
if [[ "${1:-}" == "--debug" || "$0" == "--debug" ]]; then
    set -x
fi

# ── Hilfsfunktionen ────────────────────────────────────────────────────────
find_free_id() {
    local id="$ID_SCAN_START" used
    while true; do
        used=false
        if pct list 2>/dev/null | awk '{print $1}' | grep -qx "$id"; then
            used=true
        fi
        if command -v qm >/dev/null 2>&1 \
            && qm list 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$id"; then
            used=true
        fi
        if [[ "$used" == "false" ]]; then
            echo "$id"
            return 0
        fi
        id=$((id + 1))
    done
}

find_ct_id_by_hostname() {
    pct list 2>/dev/null | awk -v h="$CT_HOSTNAME" '$NF==h {print $1; exit}'
}

get_ct_ip() {
    local ct_id="$1"
    if [[ "$CT_IP" != "dhcp" ]]; then
        echo "${CT_IP%%/*}"
        return 0
    fi
    pct exec "$ct_id" -- hostname -I 2>/dev/null | awk '{print $1}' || true
    return 0
}

wait_for_ct_network() {
    local id="$1" tries=0 ip=""
    info "Warte auf Netzwerk im Container (DHCP) ..."
    while true; do
        ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
        if [[ -n "$ip" ]]; then
            ok "Container-IP: $ip"
            return 0
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 60 ]]; then
            err "Container hat nach 60 s keine IP bekommen."
            info "Prüfe: pct exec $id -- ip a   und DHCP am Bridge-Interface ($CT_BRIDGE)"
            return 1
        fi
        sleep 1
    done
}

verify_ct_dns() {
    # IP allein reicht nicht – GitHub-Release + apt brauchen Namensauflösung.
    # DHCP-DNS war live flaky: 3 Erfolge in Folge verlangen; eine Störung →
    # Fallback + dauerhafter dhclient-Hook.
    local id="$1" ok_count=0 tries=0
    info "Prüfe DNS im Container (3x hintereinander) ..."
    while true; do
        if pct exec "$id" -- getent hosts github.com >/dev/null 2>&1; then
            ok_count=$((ok_count + 1))
            if [[ $ok_count -ge 3 ]]; then
                ok "DNS im Container funktioniert (3x bestätigt)"
                return 0
            fi
        else
            ok_count=0
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 10 ]]; then
            break
        fi
        sleep 2
    done
    local host_ns ns_list
    host_ns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -1 || true)
    ns_list="1.1.1.1 8.8.8.8 9.9.9.9"
    if [[ -n "$host_ns" ]]; then
        ns_list="$host_ns $ns_list"
    fi
    warn "DNS im Container defekt – schreibe Fallback-Nameserver ($ns_list) nach /etc/resolv.conf"
    pct exec "$id" -- sh -c "printf 'nameserver %s\n' $ns_list > /etc/resolv.conf"
    pct exec "$id" -- bash -c 'mkdir -p /etc/dhcp/dhclient-enter-hooks.d && printf "make_resolv_conf() { :; }\n" > /etc/dhcp/dhclient-enter-hooks.d/no-dns'
    if pct exec "$id" -- getent hosts github.com >/dev/null 2>&1; then
        ok "DNS-Fallback aktiv und gegen DHCP-Überschreiben geschützt – Auflösung funktioniert"
        return 0
    fi
    die "DNS im Container weiterhin ohne Funktion (auch mit Fallback).\n  Prüfe: pct exec $id -- cat /etc/resolv.conf && pct exec $id -- ping -c2 1.1.1.1\n  Firewall/Router: ausgehende DNS-Anfragen (Port 53) am Bridge-Netz erlauben."
}

ensure_ct_running() {
    local ct_id="$1"
    local state
    state=$(pct status "$ct_id" 2>/dev/null || echo "unknown")
    state="${state#status: }"
    if [[ "$state" == *"running"* ]]; then
        return 0
    fi
    warn "Container $ct_id läuft nicht (Status: ${state}) – starte ihn ..."
    if ! pct start "$ct_id" 2>&1 | tail -2; then
        die "Container $ct_id konnte nicht gestartet werden.\n  Manuell prüfen: pct start $ct_id && pct status $ct_id"
    fi
    info "Warte auf Netzwerk des Containers ..."
    local i ip=""
    for i in $(seq 1 60); do
        ip=$(pct exec "$ct_id" -- hostname -I 2>/dev/null | tr -d ' \n' || true)
        if [[ -n "$ip" ]]; then
            ok "Container läuft (IP: ${ip%% *})"
            return 0
        fi
        sleep 1
    done
    die "Container $ct_id hat nach 60 s keine IP (Bridge/Netz prüfen: pct exec $ct_id -- ip a)"
}

host_arch() {
    # Host-Architektur auf die Template-Suffixe mappen (Live-Grube: auf einem
    # x86-Host darf NIE ein arm64-Template gewählt werden, auch wenn es die
    # neuere Versionsnummer trägt).
    case "$(uname -m 2>/dev/null || echo "unbekannt")" in
        x86_64)         echo "amd64" ;;
        aarch64|arm64)  echo "arm64" ;;
        *)              echo "" ;;
    esac
}

verify_ct_started() {
    # `pct create --start 1` kann Exit 0 liefern, obwohl der Start intern
    # scheitert ("Failed to spawn container" – u. a. bei Architektur-Mismatch).
    local id="$1" state out=""
    state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" == "running" ]]; then
        ok "Container $id läuft (Status: running)"
        return 0
    fi
    warn "Container $id läuft NICHT (Status: ${state:-unbekannt}) – 'pct create --start 1' hat es nicht gestartet."
    info "Start-Versuch mit vollständiger Fehlerausgabe:"
    out=$(pct start "$id" 2>&1 || true)
    while IFS= read -r line; do
        echo "    $line"
    done <<< "$out"
    if pct status "$id" 2>/dev/null | grep -q 'status: running'; then
        warn "Container $id läuft nach manuellem pct start – fahre fort."
        return 0
    fi
    die "Container $id startet nicht (pct create --start lief trotzdem Exit 0).\n  pct start sagte: ${out:-<keine Ausgabe>}\n  Häufigste Ursache: Template-Architektur passt nicht zum Host ($(uname -m) → $(host_arch || echo unbekannt)) – dies ist ein Installer-Bug, bitte melden.\n  Aufräumen: pct destroy $id --purge\n  Neu aufsetzen: ${ONE_LINER} --force\n  Manuell prüfen: pct start $id && pct status $id && journalctl -u pveproxy -n 50"
}

select_storage() {
    if [[ -n "$CT_STORAGE" ]]; then
        if command -v pvesm >/dev/null 2>&1; then
            if ! pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$CT_STORAGE"; then
                die "Storage '$CT_STORAGE' existiert nicht oder unterstützt kein rootdir.\n  Verfügbar: pvesm status --content rootdir"
            fi
        fi
        return 0
    fi
    # pvesm status: Name Type Status Total Used Available [%]. PVE 9 druckt KiB
    # (Header enthält "KiB"), ältere Versionen Bytes — der Header verrät es.
    # Available ist die letzte Zahl vor der %-Spalte.
    local -a rows=()
    if command -v pvesm >/dev/null 2>&1; then
        mapfile -t rows < <(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
            NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
            $3 != "active" { next }
            {
                nf = NF
                if ($nf ~ /%$/) nf--
                if (nf < 4) next
                v = $nf + 0
                gb = kib ? v / 1048576 : v / 1073741824
                printf "%s %s %.1f\n", $1, $2, gb
            }')
    fi
    local thin_q="" thin_q_gb="" other_q="" other_q_gb=""
    local thin_any="" thin_any_gb="" best="" best_gb=""
    local row name type avail
    for row in "${rows[@]}"; do
        read -r name type avail <<< "$row"
        case "$type" in
            lvmthin|zfspool|btrfs)
                [[ -z "$thin_any" ]] && { thin_any="$name"; thin_any_gb="$avail"; } ;;
        esac
        if [[ -z "$best" ]]; then
            best="$name"; best_gb="$avail"
        elif awk -v a="$avail" -v b="$best_gb" 'BEGIN { exit !(a > b) }'; then
            best="$name"; best_gb="$avail"
        fi
        # Nur Storage mit genug freiem Platz für die Wunsch-Disk nehmen.
        if ! awk -v a="$avail" -v need="$CT_ROOTFS" 'BEGIN { exit !(a >= need) }'; then
            continue
        fi
        case "$type" in
            lvmthin|zfspool|btrfs)
                [[ -z "$thin_q" ]] && { thin_q="$name"; thin_q_gb="$avail"; } ;;
            dir|lvm)
                [[ -z "$other_q" ]] && { other_q="$name"; other_q_gb="$avail"; } ;;
        esac
    done
    if [[ -n "$thin_q" ]]; then
        CT_STORAGE="$thin_q"
        info "Storage automatisch gewählt: ${CT_STORAGE} (Thin-Pool, ${thin_q_gb} GB frei)"
    elif [[ -n "$other_q" ]]; then
        CT_STORAGE="$other_q"
        if [[ -n "$thin_any" ]]; then
            warn "Thin-Pool '${thin_any}' hat nur ${thin_any_gb} GB frei (< ${CT_ROOTFS} GB) – nutze '${CT_STORAGE}' (${other_q_gb} GB frei)"
        else
            info "Storage automatisch gewählt: ${CT_STORAGE} (${other_q_gb} GB frei)"
        fi
    elif [[ -n "$best" ]]; then
        CT_STORAGE="$best"
        warn "Kein Storage hat ${CT_ROOTFS} GB frei – nutze '${CT_STORAGE}' mit ${best_gb} GB frei (ggf. sparse, Platz beobachten!). Thin-Pool aufräumen oder --rootfs kleiner wählen."
    else
        CT_STORAGE="local-lvm"
        warn "Storage nicht ermittelbar (pvesm) – Fallback 'local-lvm'."
    fi
}

# ── Argumente parsen ───────────────────────────────────────────────────────
parse_args() {
    # Grube (bash -c): `bash -c "$(wget -qLO - URL)" --id 5` belegt das ERSTE
    # Argument nach dem Script-String mit $0, nicht $1 – die Option würde
    # still geschluckt. Fallback: startet $0 mit "-", ist es eine Option.
    local args=("$@")
    if [[ "$0" == -* && "$0" != "--" ]]; then
        args=("$0" "${args[@]}")
    fi
    # Wert-Pflicht: "--id" ohne Wert darf nicht still zum Auto-Wert werden.
    local j=0
    while [[ $j -lt ${#args[@]} ]]; do
        case "${args[$j]}" in
            --id|--hostname|--storage|--rootfs|--cores|--memory|--swap|--bridge|--ip|--gateway|--port|--tz|--version|--sshkey|--admin-user|--admin-email)
                if [[ $((j + 1)) -ge ${#args[@]} || "${args[$((j + 1))]}" == --* ]]; then
                    die "Option ${args[$j]} braucht einen Wert (${args[$j]} <Wert>)"
                fi
                ;;
            --password|--admin-password)
                if [[ $((j + 1)) -ge ${#args[@]} ]]; then
                    die "Option ${args[$j]} braucht einen Wert (${args[$j]} <Wert>)"
                fi
                ;;
        esac
        j=$((j + 1))
    done
    local i=0 arg
    while [[ $i -lt ${#args[@]} ]]; do
        arg="${args[$i]}"
        case "$arg" in
            --)               i=$((i+1)) ;;
            --id)             CT_ID="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --hostname)       CT_HOSTNAME="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --storage)        CT_STORAGE="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --rootfs)         CT_ROOTFS="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --cores)          CT_CORES="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --memory)         CT_MEMORY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --swap)           CT_SWAP="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --bridge)         CT_BRIDGE="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --ip)             CT_IP="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --gateway)        CT_GATEWAY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --password)       CT_PASSWORD="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --sshkey)         CT_SSHKEY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --port)           APP_PORT="${args[$((i+1))]:-}"; PORT_SET=true; i=$((i+2)) ;;
            --tz)             TZ_NAME="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --version)        KEPT_VERSION="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --admin-user)     ADMIN_USER="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --admin-email)    ADMIN_EMAIL="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --admin-password) ADMIN_PASSWORD="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --no-admin)       NO_ADMIN=true; i=$((i+1)) ;;
            --privileged)     UNPRIV=0; i=$((i+1)) ;;
            --force)          FORCE_RECREATE=true; i=$((i+1)) ;;
            --yes|-y)         ASSUME_YES=true; i=$((i+1)) ;;
            --non-interactive) NON_INTERACTIVE=true; ASSUME_YES=true; i=$((i+1)) ;;
            --update)         UPDATE=true; i=$((i+1)) ;;
            --uninstall)      UNINSTALL=true; i=$((i+1)) ;;
            --status)         STATUS_CHECK=true; i=$((i+1)) ;;
            --debug)          set -x; i=$((i+1)) ;;
            --help|-h)        print_help; exit 0 ;;
            *) die "Unbekannte Option: ${arg}  (--help zeigt alle Optionen)" ;;
        esac
    done

    validate_settings
}

validate_settings() {
    if ! [[ "$APP_PORT" =~ ^[0-9]+$ ]] || ((APP_PORT < 1 || APP_PORT > 65535)); then
        die "Ungültiger Port: '$APP_PORT' (1–65535 erwartet, z. B. --port 8080)"
    fi
    if ! [[ "$CT_ROOTFS" =~ ^[0-9]+$ ]] || ((CT_ROOTFS < 4)); then
        die "Ungültige Disk-Größe: '$CT_ROOTFS' GB (>= 4 erwartet)"
    fi
    if ! [[ "$CT_CORES" =~ ^[0-9]+$ ]] || ((CT_CORES < 1)); then
        die "Ungültige CPU-Anzahl: '$CT_CORES' (>= 1 erwartet)"
    fi
    if ! [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] || ((CT_MEMORY < 512)); then
        die "Ungültige RAM-Größe: '$CT_MEMORY' MB (>= 512 erwartet)"
    fi
    if ! [[ "$CT_SWAP" =~ ^[0-9]+$ ]]; then
        die "Ungültige Swap-Größe: '$CT_SWAP' MB"
    fi
    if [[ -n "$CT_ID" ]]; then
        if ! [[ "$CT_ID" =~ ^[0-9]+$ ]] || ((CT_ID < 100 || CT_ID > 999999999)); then
            die "Ungültige Container-ID: '$CT_ID' (Zahl 100–999999999 erwartet)"
        fi
    fi
    if ! [[ "$CT_HOSTNAME" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then
        die "Ungültiger Hostname: '$CT_HOSTNAME' (nur Kleinbuchstaben/Ziffern/Bindestrich, max. 63 Zeichen)"
    fi
    if [[ -n "$KEPT_VERSION" ]] && ! [[ "$KEPT_VERSION" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+([-.+][A-Za-z0-9]+)*$ ]]; then
        die "Ungültige KeptBox-Version: '$KEPT_VERSION' (z. B. --version 0.9.0)"
    fi
    if [[ -n "$TZ_NAME" ]] && ! [[ "$TZ_NAME" =~ ^[A-Za-z0-9_+.-]+(/[A-Za-z0-9_+.-]+)*$ ]]; then
        die "Ungültige Zeitzone: '$TZ_NAME' (z. B. Europe/Berlin)"
    fi
    if [[ "$CT_IP" != "dhcp" && ! "$CT_IP" =~ ^[0-9a-fA-F:.]+/[0-9]+$ ]]; then
        die "Ungültige --ip-Angabe: '$CT_IP' (CIDR wie 192.168.1.50/24 oder 'dhcp' erwartet)"
    fi
    if [[ "$CT_IP" != "dhcp" && -z "$CT_GATEWAY" ]]; then
        die "Statische IP '$CT_IP' verlangt --gateway (z. B. --gateway 192.168.1.1)"
    fi
    if ! [[ "$ADMIN_USER" =~ ^[a-z0-9][a-z0-9._-]{1,31}$ ]]; then
        die "Ungültiger Admin-Benutzername: '$ADMIN_USER' (2–32 Zeichen: Kleinbuchstaben, Ziffern, . _ -)"
    fi
    if ! [[ "$ADMIN_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+$ ]]; then
        die "Ungültige Admin-E-Mail: '$ADMIN_EMAIL' (z. B. admin@keptbox.local)"
    fi
    if [[ -n "$ADMIN_PASSWORD" ]]; then
        if (( ${#ADMIN_PASSWORD} < 10 )); then
            die "Admin-Passwort muss mindestens 10 Zeichen lang sein."
        fi
        if (( ${#ADMIN_PASSWORD} > 1024 )); then
            die "Admin-Passwort ist zu lang (max. 1024 Zeichen)."
        fi
        if [[ "$ADMIN_PASSWORD" == *\"* || "$ADMIN_PASSWORD" == *\\* || "$ADMIN_PASSWORD" == *$'\n'* || "$ADMIN_PASSWORD" == *$'\t'* ]]; then
            die "Admin-Passwort darf keine Anführungszeichen, Backslashes, Tabs oder Zeilenumbrüche enthalten."
        fi
    fi
    return 0
}

print_help() {
    cat <<'EOF'
🗂️  KeptBox – Proxmox-Installer (private Cloud für Dateien, Fotos & Handy-Backups)

Installation:   bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)"

Optionen (hinter dem schließenden Anführungszeichen anhängen, z. B. ... " --id 210):
  --id ID            Container-ID (Default: nächste freie ab 200)
  --hostname NAME    Container-Hostname (Default: keptbox)
  --storage NAME     Storage für rootfs (Default: automatisch – Thin-Pool zuerst)
  --rootfs GB        Disk-Größe (Default: 16 – Binary + Helfer; Daten wachsen mit!)
  --cores N          vCPUs (Default: 2)
  --memory MB        RAM (Default: 2048)
  --swap MB          Swap (Default: 1024)
  --bridge BR        Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR          Statt DHCP, z. B. 192.168.1.50/24 (+ --gateway 192.168.1.1)
  --gateway GW       Gateway für statische IP
  --password PW      Root-Passwort (Default: automatisch generiert)
  --sshkey PFAD      Public-Key-Datei oder URL – ssh-key-Login als root im CT
  --port PORT        Web-UI/API-Port (Default: 8080)
  --tz ZONE          Zeitzone (Default: Host-Zeitzone, sonst Europe/Berlin)
  --version X.Y.Z    KeptBox-Release pinnen (Default: neueste Version von GitHub)
  --admin-user NAME  Benutzername des KeptBox-Admin-Kontos (Default: admin)
  --admin-email MAIL E-Mail des Admin-Kontos (Default: admin@keptbox.local)
  --admin-password PW Passwort des Admin-Kontos (Default: automatisch generiert, 20 Zeichen)
  --no-admin         Kein Admin-Konto automatisch anlegen (erster Besuch der Web-UI fragt danach)
  --privileged       Privileged Container (NICHT empfohlen – mehr Host-Angriffsfläche)
  --force            Vorhandenen Container mit gleichem Hostname löschen und neu anlegen
  --yes / -y         Rückfragen überspringen (Default-Werte verwenden)
  --non-interactive  Wie --yes (Automation ohne TTY)
  --update           KeptBox-Binary im bestehenden Container aktualisieren
                     (Daten in /srv/kept bleiben erhalten; Port wird aus der Unit übernommen)
  --uninstall        Container stoppen und löschen (ALLE Dateien/Fotos/Daten gehen verloren!)
  --status           Status, Version, Service und Health-Check anzeigen
  --debug            Vollständiges bash -x Trace

  Modus:  Install (Default) / --update / --uninstall / --status / --debug
EOF
}

# ── Interaktion (nur TTY, nicht bei --yes/--non-interactive) ───────────────
ask_value() { # prompt default varname
    local prompt=$1 default=$2 __var=$3 answer=""
    if [[ -n "$default" ]]; then
        read -erp "${prompt} [${default}]: " answer || answer=""
    else
        read -erp "${prompt}: " answer || answer=""
    fi
    printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # prompt default y|n
    local prompt=$1 default=${2:-n} answer=""
    read -r -p "${prompt} [j/N]: " answer || answer=""
    answer=${answer:-$default}
    [[ "$answer" =~ ^[jJyY]$ ]]
}

detect_interactive() {
    INTERACTIVE=false
    if ! $ASSUME_YES && ! $NON_INTERACTIVE && [[ -t 0 ]]; then
        INTERACTIVE=true
    fi
}

prompt_ct_settings() {
    $INTERACTIVE || return 0
    header "🛠️  Container-Einstellungen"

    local auto_id
    auto_id=$(find_free_id)
    while true; do
        ask_value "Container-ID" "${CT_ID:-$auto_id}" CT_ID
        if [[ "$CT_ID" =~ ^[0-9]+$ ]] && ((CT_ID >= 100 && CT_ID <= 999999999)); then
            break
        fi
        warn "Container-ID muss eine Zahl zwischen 100 und 999999999 sein."
    done
    while true; do
        ask_value "CPU-Kerne" "$CT_CORES" CT_CORES
        if [[ "$CT_CORES" =~ ^[0-9]+$ ]] && ((CT_CORES >= 1)); then break; fi
        warn "CPU-Kerne: Zahl >= 1 erwartet."
    done
    while true; do
        ask_value "RAM in MB" "$CT_MEMORY" CT_MEMORY
        if [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] && ((CT_MEMORY >= 512)); then break; fi
        warn "RAM: Zahl >= 512 MB erwartet."
    done
    while true; do
        ask_value "Disk in GB (Daten wachsen mit – lieber größer)" "$CT_ROOTFS" CT_ROOTFS
        if [[ "$CT_ROOTFS" =~ ^[0-9]+$ ]] && ((CT_ROOTFS >= 4)); then break; fi
        warn "Disk: Zahl >= 4 GB erwartet."
    done
    while true; do
        ask_value "Web-Port (KeptBox, HTTP)" "$APP_PORT" APP_PORT
        if [[ "$APP_PORT" =~ ^[0-9]+$ ]] && ((APP_PORT >= 1 && APP_PORT <= 65535)); then break; fi
        warn "Port: Zahl 1–65535 erwartet."
    done
    if ask_yes_no "Unprivileged Container (empfohlen)?" j; then
        UNPRIV=1
    else
        UNPRIV=0
        warn "Privileged Container: mehr Rechte im Host-Kernel – nur wenn die App es zwingend braucht."
    fi
    local ip_in=""
    [[ "$CT_IP" != "dhcp" ]] && ip_in="$CT_IP"
    while true; do
        ask_value "Statische IP (CIDR, leer = DHCP)" "$ip_in" CT_IP
        if [[ -z "$CT_IP" ]]; then
            CT_IP="dhcp"
            break
        fi
        if [[ "$CT_IP" =~ ^[0-9a-fA-F:.]+/[0-9]+$ ]]; then
            break
        fi
        warn "Ungültige IP-Angabe – CIDR wie 192.168.1.50/24 oder leer für DHCP."
        ip_in="$CT_IP"
    done
    if [[ "$CT_IP" != "dhcp" ]]; then
        while [[ -z "$CT_GATEWAY" ]]; do
            ask_value "Gateway (z. B. 192.168.1.1)" "${CT_GATEWAY:-}" CT_GATEWAY
            [[ -n "$CT_GATEWAY" ]] || warn "Gateway ist für eine statische IP erforderlich."
        done
    fi
    if [[ -z "$CT_PASSWORD" ]]; then
        local pw=""
        read -rsp "Root-Passwort für den Container (leer = automatisch generieren): " pw || pw=""
        echo
        CT_PASSWORD="$pw"
    fi
}

# ── In-Container-Setup-Script (idempotent) ─────────────────────────────────
# ACHTUNG: QUOTETER Heredoc ('INNEREOF') – nichts wird vom HOST-Script expandiert.
# Alle Werte kommen als Umgebungsvariablen via `pct exec -- env …` in den Container.
# Der Harness überschreibt die Pfade über dieselben Env-Variablen.
write_inner_script() {
    cat > "$TMP_DIR/setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# =============================================================================
# KeptBox In-Container-Setup (idempotent – safe für Update & Re-Run)
# Variablen via env: DATA_DIR, BIN_PATH, UNIT_DIR, SYSCTL_DIR, APP_PORT,
#                    SERVICE_NAME, KEPT_VERSION_IN, TZ_IN
# =============================================================================
set -Eeuo pipefail
trap 'echo "✘ Setup-Fehler: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C   # verhindert perl/locale-Warnungen im frischen Debian-CT

err(){ echo "✘ $1" >&2; }
ok(){ echo "✔ $1"; }
warn(){ echo "⚠ $1"; }
die(){ err "$1"; exit 1; }

: "${DATA_DIR:?DATA_DIR fehlt (env)}"
: "${BIN_PATH:?BIN_PATH fehlt (env)}"
: "${UNIT_DIR:?UNIT_DIR fehlt (env)}"
: "${SYSCTL_DIR:?SYSCTL_DIR fehlt (env)}"
: "${APP_PORT:?APP_PORT fehlt (env)}"
: "${SERVICE_NAME:?SERVICE_NAME fehlt (env)}"
TZ_IN="${TZ_IN:-Europe/Berlin}"
KEPT_VERSION_IN="${KEPT_VERSION_IN:-}"
SERVICE_UNIT="${SERVICE_NAME}.service"

echo ">>> Basis-Abhängigkeiten prüfen (ca-certificates, curl) ..."
if ! command -v curl >/dev/null 2>&1 || [ ! -f /etc/ssl/certs/ca-certificates.crt ]; then
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends ca-certificates curl
fi
command -v curl >/dev/null 2>&1 || die "curl fehlt auch nach apt-get install"
ok "curl + CA-Zertifikate bereit"

echo ">>> Zeitzone setzen: ${TZ_IN}"
if [ -f "/usr/share/zoneinfo/${TZ_IN}" ]; then
    ( ln -sf "/usr/share/zoneinfo/${TZ_IN}" /etc/localtime; echo "${TZ_IN}" > /etc/timezone ) 2>/dev/null || true
fi

echo ">>> Systemuser kept anlegen/prüfen ..."
if ! id -u kept >/dev/null 2>&1; then
    useradd --system --user-group --home-dir "$DATA_DIR" --create-home --shell /usr/sbin/nologin kept
fi
mkdir -p "$DATA_DIR"
chown kept:kept "$DATA_DIR" 2>/dev/null || true
chmod 0750 "$DATA_DIR"
ok "Datenordner: ${DATA_DIR} (Besitzer kept:kept)"

echo ">>> Architektur erkennen ..."
case "$(uname -m)" in
    x86_64|amd64)  KEPT_ARCH="amd64" ;;
    aarch64|arm64) KEPT_ARCH="arm64" ;;
    *) die "Nicht unterstützte Architektur: $(uname -m) (amd64/arm64 erwartet)" ;;
esac

echo ">>> Zielversion ermitteln ..."
if [ -n "${KEPT_VERSION_IN}" ]; then
    VER="${KEPT_VERSION_IN#v}"
else
    effective=$(curl -fsSL -o /dev/null -w '%{url_effective}' --max-time 25 \
        https://github.com/keptbox/keptbox/releases/latest || true)
    tag="${effective##*/}"
    VER="${tag#v}"
fi
if ! [[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.+][A-Za-z0-9]+)*$ ]]; then
    die "KeptBox-Version konnte nicht ermittelt werden (erhalten: '${VER:-leer}').
  Prüfe die Internetverbindung des Containers oder gib eine Version an: --version 0.9.0"
fi
ok "Zielversion: v${VER} (linux-${KEPT_ARCH})"

tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT
FILE="kept-${VER}-linux-${KEPT_ARCH}"
BASE="https://github.com/keptbox/keptbox/releases/download/v${VER}"

echo ">>> Lade ${FILE} (${BASE}) ..."
curl -fsSL --retry 3 --connect-timeout 15 -o "$tmpd/$FILE" "${BASE}/${FILE}" \
    || die "Download fehlgeschlagen: ${BASE}/${FILE}"
curl -fsSL --retry 3 --connect-timeout 15 -o "$tmpd/SHA256SUMS" "${BASE}/SHA256SUMS" \
    || die "Download fehlgeschlagen: ${BASE}/SHA256SUMS"

expected=$(awk -v f="$FILE" '$2==f {print $1; exit}' "$tmpd/SHA256SUMS" || true)
[ -n "$expected" ] || die "Keine SHA-256-Summe für ${FILE} in SHA256SUMS."
actual=$(sha256sum "$tmpd/$FILE" | awk '{print $1}')
if [ "$expected" != "$actual" ]; then
    die "SHA-256-Prüfung FEHLGESCHLAGEN für ${FILE}:
  erwartet: ${expected}
  erhalten: ${actual}
  Download verworfen – nichts installiert."
fi
ok "SHA-256 verifiziert: ${FILE}"

chmod 0755 "$tmpd/$FILE"
# Neue Version VOR dem Austausch testen – so bleibt das alte Binary bei einem
# defekten Download intakt (wichtig für --update).
new_ver=$("$tmpd/$FILE" version 2>&1) || die "Neues Binary startet nicht: ${new_ver:-keine Ausgabe}"
[ -n "$new_ver" ] || die "Neues Binary liefert keine Versionsausgabe."
ok "Binary startet: ${new_ver}"

echo ">>> Installiere Binary nach ${BIN_PATH} ..."
mkdir -p "$(dirname "$BIN_PATH")"
cp "$tmpd/$FILE" "${BIN_PATH}.new"
chmod 0755 "${BIN_PATH}.new"
mv -f "${BIN_PATH}.new" "$BIN_PATH"
ok "Binary installiert: ${BIN_PATH}"

echo ">>> systemd-Unit schreiben (${UNIT_DIR}/${SERVICE_UNIT}) ..."
mkdir -p "$UNIT_DIR" "$SYSCTL_DIR"
# KeptBox-Troubleshooting: große Dateibäume brauchen viele inotify-Watches
cat > "${SYSCTL_DIR}/99-keptbox.conf" <<SYSCTL
fs.inotify.max_user_watches = 1048576
SYSCTL
sysctl -p "${SYSCTL_DIR}/99-keptbox.conf" >/dev/null 2>&1 || true

cat > "${UNIT_DIR}/${SERVICE_UNIT}" <<UNIT
[Unit]
Description=KeptBox – your files, at home
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=kept
Group=kept
Environment=KEPT_DATA_DIR=${DATA_DIR}
Environment=KEPT_LISTEN=:${APP_PORT}
Environment=TZ=${TZ_IN}
ExecStart=${BIN_PATH} serve
Restart=always
RestartSec=5
LimitNOFILE=65536
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=${DATA_DIR}
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes
LockPersonality=yes
RestrictNamespaces=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
SystemCallArchitectures=native

[Install]
WantedBy=multi-user.target
UNIT

echo ">>> Service aktivieren + starten ..."
systemctl daemon-reload
systemctl enable "${SERVICE_UNIT}" >/dev/null 2>&1 || true
systemctl restart "${SERVICE_UNIT}"
echo ">>> Setup abgeschlossen. Log: /var/log/keptbox-setup.log"
INNEREOF
}

run_inner_setup() {
    local ct_id="$1"
    header "⚙️  Installiere KeptBox im Container $ct_id"

    local host_dns
    host_dns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null \
               | awk '{print $2}' | grep -v '^127\.' | head -1 || true)

    local tz_in="$TZ_NAME"
    if [[ -z "$tz_in" ]]; then
        if [[ -r /etc/timezone ]]; then
            tz_in=$(tr -d '[:space:]' < /etc/timezone)
        elif [[ -L /etc/localtime ]]; then
            tz_in=$(readlink /etc/localtime | sed 's#.*/zoneinfo/##')
        fi
    fi
    [[ -n "$tz_in" ]] || tz_in="Europe/Berlin"
    if ! [[ "$tz_in" =~ ^[A-Za-z0-9_+.-]+(/[A-Za-z0-9_+.-]+)*$ ]]; then
        warn "Host-Zeitzone '${tz_in}' ungültig – nutze Europe/Berlin"
        tz_in="Europe/Berlin"
    fi

    write_inner_script
    pct push "$ct_id" "$TMP_DIR/setup-inner.sh" /root/setup-inner.sh
    # Variablen via env in den Container (kein Expansion-Heredoc → keine
    # Escaping-Gruben). set -o pipefail: ein Crash im Inner-Script darf nicht
    # durch `tee` maskiert werden.
    if ! pct exec "$ct_id" -- env \
        DATA_DIR="$APP_DIR" \
        BIN_PATH="$BIN_PATH" \
        UNIT_DIR="$UNIT_DIR" \
        SYSCTL_DIR="$SYSCTL_DIR" \
        APP_PORT="$APP_PORT" \
        SERVICE_NAME="$SERVICE_NAME" \
        KEPT_VERSION_IN="$KEPT_VERSION" \
        TZ_IN="$tz_in" \
        HOST_DNS="${host_dns:-1.1.1.1}" \
        bash -c 'set -o pipefail; bash /root/setup-inner.sh 2>&1 | tee /var/log/keptbox-setup.log'; then
        err "In-Container-Setup fehlgeschlagen – Details im Log oben (Setup-Log: /var/log/keptbox-setup.log)."
        return 1
    fi
}

# ── Verifikation ───────────────────────────────────────────────────────────
verify_installation() {
    local ct_id="$1" tries=0 code=""

    header "✅ Verifikation"

    local active=false
    while true; do
        if pct exec "$ct_id" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            active=true
            break
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 30 ]]; then
            break
        fi
        sleep 1
    done
    if $active; then
        ok "Service ${SERVICE_NAME} läuft (systemctl is-active)"
    else
        pct exec "$ct_id" -- systemctl status "$SERVICE_NAME" --no-pager -l || true
        pct exec "$ct_id" -- journalctl -u "$SERVICE_NAME" -n 50 --no-pager || true
        die "Service ${SERVICE_NAME} läuft nicht.\n  Debug: pct exec $ct_id -- journalctl -u ${SERVICE_NAME} -e && pct exec $ct_id -- systemctl status ${SERVICE_NAME}"
    fi

    INSTALLED_VERSION=""
    INSTALLED_VERSION=$(pct exec "$ct_id" -- "$BIN_PATH" version 2>/dev/null | head -1 || true)
    if [[ -n "$INSTALLED_VERSION" ]]; then
        ok "Binary: ${INSTALLED_VERSION}"
    else
        warn "Versionsausgabe von ${BIN_PATH} version war leer."
    fi

    tries=0
    code="000"
    while true; do
        code=$(pct exec "$ct_id" -- curl -s -o /dev/null --max-time 3 -w '%{http_code}' \
               "http://127.0.0.1:${APP_PORT}${HEALTH_PATH}" || true)
        if [[ "$code" == "200" ]]; then
            ok "Health-Check im Container: HTTP 200 (${HEALTH_PATH})"
            break
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 30 ]]; then
            pct exec "$ct_id" -- systemctl status "$SERVICE_NAME" --no-pager -l || true
            pct exec "$ct_id" -- journalctl -u "$SERVICE_NAME" -n 50 --no-pager || true
            die "KeptBox-Health-Check antwortet nicht (letzter HTTP-Code: ${code:-unbekannt}).\n  Debug: pct exec $ct_id -- journalctl -u ${SERVICE_NAME} -e --no-pager | tail -50"
        fi
        sleep 2
    done

    local ct_ip="" host_code=""
    ct_ip=$(get_ct_ip "$ct_id")
    if [[ -n "$ct_ip" ]]; then
        host_code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
                    "http://${ct_ip}:${APP_PORT}${HEALTH_PATH}" || true)
        if [[ "$host_code" == "200" ]]; then
            ok "Vom Host erreichbar: http://${ct_ip}:${APP_PORT} (HTTP 200 auf ${HEALTH_PATH})"
        else
            warn "Im CT OK, aber vom Proxmox-Host nicht erreichbar (HTTP ${host_code:-000} über http://${ct_ip}:${APP_PORT}${HEALTH_PATH})."
            info "Prüfe CT-Firewall (pct config $ct_id | grep -E 'net0|firewall') und Bridge-Setup."
        fi
    else
        warn "Container-IP konnte nicht ermittelt werden."
    fi
}

# ── Admin-Konto automatisch anlegen (POST /api/v1/setup) ───────────────────
bootstrap_admin() {
    local ct_id="$1" state code json
    ADMIN_CREATED=false
    ADMIN_EXISTS=false
    if $NO_ADMIN; then
        info "Admin-Konto wird nicht automatisch angelegt (--no-admin) – bitte beim ersten Besuch in der Web-UI einrichten."
        return 0
    fi
    # 1) Steht das Setup noch aus? GET /api/v1/setup → {"needs_setup":true}
    state=$(pct exec "$ct_id" -- curl -s --max-time 10 \
        "http://127.0.0.1:${APP_PORT}/api/v1/setup" 2>/dev/null || true)
    if [[ "$state" != *'"needs_setup":true'* ]]; then
        if [[ "$state" == *'"needs_setup":false'* ]]; then
            ADMIN_EXISTS=true
            ok "Admin-Konto existiert bereits – bleibt unverändert (kein Reset)."
        else
            warn "Setup-Status nicht lesbar (${state:-leer}) – Admin-Konto bitte in der Web-UI anlegen."
        fi
        return 0
    fi
    # 2) Erstes Admin-Konto anlegen (POST /api/v1/setup, Schema NewUser)
    if [[ -z "$ADMIN_PASSWORD" ]]; then
        ADMIN_PASSWORD=$(openssl rand -hex 10 2>/dev/null || true)
        if [[ -z "$ADMIN_PASSWORD" ]]; then
            ADMIN_PASSWORD="keptbox-$(date +%s)"
        fi
    fi
    json=$(printf '{"username":"%s","email":"%s","display_name":"%s","password":"%s"}' \
        "$ADMIN_USER" "$ADMIN_EMAIL" "$ADMIN_USER" "$ADMIN_PASSWORD")
    code=$(pct exec "$ct_id" -- curl -s -o /dev/null --max-time 15 -w '%{http_code}' \
        -H 'Content-Type: application/json' -X POST --data "$json" \
        "http://127.0.0.1:${APP_PORT}/api/v1/setup" || true)
    if [[ "$code" == "201" ]]; then
        ADMIN_CREATED=true
        ok "Admin-Konto angelegt: ${ADMIN_USER} (${ADMIN_EMAIL})"
    elif [[ "$code" == "409" || "$code" == "403" ]]; then
        ADMIN_EXISTS=true
        warn "Admin-Konto wurde nicht neu angelegt (HTTP ${code}) – es existiert bereits."
    else
        warn "Admin-Konto konnte nicht automatisch angelegt werden (HTTP ${code:-unbekannt}) – bitte beim ersten Besuch in der Web-UI anlegen."
    fi
}

# ── Zusammenfassung ────────────────────────────────────────────────────────
print_summary() {
    header "🗂️  KeptBox ist bereit!"

    local ct_ip=""
    ct_ip=$(get_ct_ip "$CT_ID")
    if [[ -z "$ct_ip" ]]; then
        ct_ip="<IP-ADRESSE>"
    fi

    echo ""
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo -e "  ${GREEN}  🌐 Web-UI:     http://${ct_ip}:${APP_PORT}${NC}"
    echo -e "  ${GREEN}  🩺 Health:     http://${ct_ip}:${APP_PORT}${HEALTH_PATH}${NC}"
    echo -e "  ${GREEN}  🖥️  Container: ${CT_ID} (${CT_HOSTNAME})${NC}"
    if [[ -n "$INSTALLED_VERSION" ]]; then
        echo -e "  ${GREEN}  📦 Version:    ${INSTALLED_VERSION}${NC}"
    fi
    echo -e "  ${GREEN}  📁 Daten:      ${APP_DIR} (Dateien: ${APP_DIR}/files/<user>/, DB: ${APP_DIR}/.kept/)${NC}"
    if $ADMIN_CREATED; then
        echo -e "  ${GREEN}${BOLD}  👤 Login:      ${ADMIN_USER} / ${ADMIN_PASSWORD}   (KeptBox-Admin, E-Mail: ${ADMIN_EMAIL})${NC}"
    fi
    echo -e "  ${GREEN}  🐚 Terminal:   pct enter ${CT_ID}${NC}"
    if [[ -n "$CT_PASSWORD" ]]; then
        echo -e "  ${GREEN}  🔑 Container:  root / ${CT_PASSWORD}  (nur für die Container-Konsole)${NC}"
    fi
    echo -e "  ${GREEN}  🔧 Installer:  v${INSTALLER_VERSION} (Upstream: ${UPSTREAM_OWNER}/${UPSTREAM_REPO})${NC}"
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  ${CYAN}Erste Schritte:${NC}"
    if $ADMIN_CREATED; then
        echo "  1. URL oben öffnen und mit dem Admin-Konto anmelden:"
        echo "       Benutzer: ${ADMIN_USER}   Passwort: ${ADMIN_PASSWORD}"
        echo "     (Das Konto wurde automatisch angelegt. Bitte das Passwort nach dem"
        echo "     ersten Login unter Settings → Account → Change Password ändern.)"
        echo "     Es gibt keine offene Registrierung – weitere Personen legst du unter"
        echo "     Settings → Account → Administration an."
    elif $ADMIN_EXISTS; then
        echo "  1. URL oben öffnen und mit dem bestehenden Admin-Konto anmelden"
        echo "     (Konto blieb unverändert – kein Passwort-Reset)."
    else
        echo "  1. URL oben öffnen → beim ersten Besuch das Administrator-Konto anlegen"
        echo "     (Name + Passwort). Es gibt keine offene Registrierung – weitere"
        echo "     Personen legst du unter Settings → Account → Administration an."
    fi
    echo "  2. Android-App: APK von https://github.com/keptbox/keptbox/releases"
    echo "     (Obtainium-fähig) – in der App Server-Adresse http://${ct_ip}:${APP_PORT} eintragen."
    echo "  3. Fotos/Dateien liegen als ganz normale Dateien unter ${APP_DIR}/files/<user>/."
    echo "     Was du dort per Dateimanager/rsync ablegst, erscheint innerhalb von Sekunden."
    echo "  4. Helfer (ffmpeg, Python/OpenCV für Gesichter, ~185 MB) lädt KeptBox auf"
    echo "     x86-64 beim ersten Start selbst nach ${APP_DIR}/.kept/helpers."
    echo ""
    echo -e "  ${CYAN}Nützliche Befehle (exakt kopierbar):${NC}"
    echo "  Status:    ${ONE_LINER} --status"
    echo "  Update:    ${ONE_LINER} --update"
    echo "  Deinstall: ${ONE_LINER} --uninstall"
    echo "  Logs:      pct exec ${CT_ID} -- journalctl -u ${SERVICE_NAME} -f"
    echo "  Konsole:   pct enter ${CT_ID}"
    echo ""
    warn "Kein HTTPS eingebaut: Port ${APP_PORT} nur im LAN/VPN nutzen – nicht ins Internet öffnen."
    warn "Für HTTPS/Zugriff von außen: Tailscale, Caddy oder nginx davorschalten (README → Sicherheit)."
    warn "Daten liegen im CT-Disk (${CT_ROOTFS} GB) – wächst mit deinen Dateien. Vergrößern:"
    warn "  pct resize ${CT_ID} rootfs +100G   |   Backups: vzdump / pct backup – kein Backup, kein Mitleid."
    if [[ "$CT_IP" == "dhcp" ]]; then
        warn "CT hat DHCP – empfohlen: DHCP-Reservierung im Router, damit die URL stabil bleibt."
    fi
}

# ── Bestehende Unit lesen (für --update: Port/Datenordner übernehmen) ──────
read_existing_unit_settings() {
    local ct_id="$1" listen data
    listen=$(pct exec "$ct_id" -- sed -n 's/^Environment=KEPT_LISTEN=://p' "/etc/systemd/system/${SERVICE_NAME}.service" 2>/dev/null | head -1 || true)
    data=$(pct exec "$ct_id" -- sed -n 's/^Environment=KEPT_DATA_DIR=//p' "/etc/systemd/system/${SERVICE_NAME}.service" 2>/dev/null | head -1 || true)
    if ! $PORT_SET && [[ "$listen" =~ ^:?([0-9]+)$ ]]; then
        APP_PORT="${BASH_REMATCH[1]}"
    fi
    if [[ "$data" == /* && "$data" != *..* ]]; then
        APP_DIR="$data"
    fi
}

# ── Install ────────────────────────────────────────────────────────────────
do_install() {
    header "🗂️  Installiere KeptBox (LXC)"
    info "Installer-Version: v${INSTALLER_VERSION}"

    if [[ $EUID -ne 0 ]]; then
        die "Bitte als root ausführen (auf dem Proxmox-Host)."
    fi
    if ! command -v pct >/dev/null 2>&1; then
        die "pct nicht gefunden – das Script muss auf einem Proxmox-VE-Host laufen."
    fi

    detect_interactive

    local existing
    existing=$(find_ct_id_by_hostname || true)
    if [[ -n "$existing" ]]; then
        if $FORCE_RECREATE; then
            warn "Container $existing ($CT_HOSTNAME) existiert – --force: lösche und lege neu an."
            warn "ALLE Daten in diesem Container (Dateien/Fotos unter ${APP_DIR}) gehen verloren!"
            pct stop "$existing" || true
            pct destroy "$existing" --purge
        elif $INTERACTIVE && ask_yes_no "Container $existing ($CT_HOSTNAME) existiert bereits – Update durchführen?" j; then
            UPDATE=true
            do_update
            exit 0
        else
            die "Container $existing mit Hostname '$CT_HOSTNAME' existiert bereits.\n  Update:  ${ONE_LINER} --update\n  Neu aufsetzen:  ${ONE_LINER} --force"
        fi
    fi

    prompt_ct_settings
    validate_settings

    # Debian-Template sicherstellen (13 bevorzugt, Fallback 12), arch-bewusst.
    header "🧱 Container-Template"
    local arch template="" t_arch
    arch=$(host_arch)
    if [[ -z "$arch" ]]; then
        die "Host-Architektur $(uname -m) wird nicht unterstützt (amd64/arm64 erwartet)."
    fi
    info "Host-Architektur: $(uname -m) → Template-Suffix '${arch}'"

    template=$(pveam list local 2>/dev/null | awk '{print $1}' \
        | grep -o "debian-1[23]-standard[^ ]*_${arch}\\.tar[^ ]*" | sort -rV | head -1 || true)
    if [[ -z "$template" ]]; then
        info "Kein passendes Debian-12/13-Template (${arch}) vorhanden – lade es herunter ..."
        pveam update >/dev/null 2>&1 || true
        template=$(pveam available --section system 2>/dev/null \
            | grep -o "debian-1[23]-standard[^ ]*_${arch}\\.tar[^ ]*" | sort -rV | head -1 || true)
        if [[ -z "$template" ]]; then
            die "Kein debian-12/13-standard-Template für ${arch} gefunden (pveam available leer?)."
        fi
        pveam download local "$template" >/dev/null 2>&1 || true
    fi
    ok "Template: ${template} (arch ${arch})"

    t_arch="${template%.tar*}"
    t_arch="${t_arch##*_}"
    if [[ "$t_arch" != "$arch" ]]; then
        die "Template '${template}' passt nicht zur Host-Architektur ($(uname -m) → ${arch}).\n  Bitte ein ${arch}-Template bereitstellen: pveam available --section system | grep ${arch}"
    fi

    select_storage

    # ID, Passwort & Validierung
    if [[ -z "$CT_ID" ]]; then
        CT_ID=$(find_free_id)
        info "Nächste freie CT-ID: $CT_ID"
    fi
    if ! [[ "$CT_ID" =~ ^[0-9]+$ ]] || ((CT_ID < 100 || CT_ID > 999999999)); then
        die "Ungültige Container-ID: '$CT_ID' (100–999999999 erwartet)"
    fi
    if pct status "$CT_ID" &>/dev/null || { command -v qm >/dev/null 2>&1 && qm status "$CT_ID" &>/dev/null; }; then
        die "ID ${CT_ID} ist bereits belegt (CT oder VM)."
    fi
    if [[ -z "$CT_PASSWORD" ]]; then
        CT_PASSWORD=$(openssl rand -base64 12 2>/dev/null || true)
        if [[ -z "$CT_PASSWORD" ]]; then
            CT_PASSWORD="${APP_SLUG}-$(date +%s)"
        fi
    fi

    # Container anlegen
    header "🚀 Erzeuge Container $CT_ID ($CT_HOSTNAME)"
    local net0="name=eth0,bridge=${CT_BRIDGE},ip=${CT_IP}"
    if [[ -n "$CT_GATEWAY" ]]; then
        net0+=",gateway=${CT_GATEWAY}"
    fi
    net0+=",firewall=0"
    local ssh_keys_args=()
    if [[ -n "$CT_SSHKEY" ]]; then
        if [[ "$CT_SSHKEY" == http://* || "$CT_SSHKEY" == https://* ]]; then
            info "Lade SSH-Public-Key herunter ..."
            wget -q --tries=3 -O "$TMP_DIR/sshkey.pub" "$CT_SSHKEY" || die "SSH-Key-URL nicht ladbar: $CT_SSHKEY"
        elif [[ -f "$CT_SSHKEY" ]]; then
            cp "$CT_SSHKEY" "$TMP_DIR/sshkey.pub"
        else
            die "SSH-Key-Datei nicht gefunden: $CT_SSHKEY"
        fi
        if [[ ! -s "$TMP_DIR/sshkey.pub" ]]; then
            die "SSH-Key-Datei ist leer: $CT_SSHKEY"
        fi
        SSH_KEY_FILE="$TMP_DIR/sshkey.pub"
        ok "SSH-Public-Key wird in den Container installiert (ssh-key-Login als root)"
        ssh_keys_args=(--ssh-public-keys "$SSH_KEY_FILE")
    fi
    pct create "$CT_ID" "local:vztmpl/${template}" \
        --hostname "$CT_HOSTNAME" \
        --cores "$CT_CORES" \
        --memory "$CT_MEMORY" \
        --swap "$CT_SWAP" \
        --rootfs "${CT_STORAGE}:${CT_ROOTFS}" \
        --net0 "$net0" \
        --unprivileged "$UNPRIV" \
        --features nesting=1,keyctl=1 \
        --onboot 1 \
        --start 1 \
        --description "${APP_NAME} – https://github.com/${UPSTREAM_OWNER}/${UPSTREAM_REPO}" \
        --password "$CT_PASSWORD" \
        ${ssh_keys_args[@]+"${ssh_keys_args[@]}"}
    verify_ct_started "$CT_ID"

    wait_for_ct_network "$CT_ID"
    verify_ct_dns "$CT_ID"

    run_inner_setup "$CT_ID"
    verify_installation "$CT_ID"
    bootstrap_admin "$CT_ID"
    print_summary
}

# ── Update ─────────────────────────────────────────────────────────────────
do_update() {
    header "🔄 Update KeptBox (Daten in ${APP_DIR} bleiben erhalten)"

    local ct_id=""
    if [[ -n "$CT_ID" ]] && pct status "$CT_ID" &>/dev/null; then
        ct_id="$CT_ID"
    else
        ct_id=$(find_ct_id_by_hostname || true)
    fi
    if [[ -z "$ct_id" ]]; then
        die "Kein Container mit Hostname '$CT_HOSTNAME' gefunden.\n  Erst installieren:  ${ONE_LINER}"
    fi
    CT_ID="$ct_id"

    ensure_ct_running "$ct_id"
    verify_ct_dns "$ct_id"

    # Bestehende Unit lesen: Port (falls nicht per --port gesetzt) und Datenordner übernehmen
    read_existing_unit_settings "$ct_id"

    OLD_VERSION=$(pct exec "$ct_id" -- "$BIN_PATH" version 2>/dev/null | head -1 || true)
    if [[ -n "$OLD_VERSION" ]]; then
        info "Installierte Version: ${OLD_VERSION}"
    else
        warn "Konnte die installierte Version nicht lesen (${BIN_PATH} version) – installiere neu."
    fi

    run_inner_setup "$ct_id"
    verify_installation "$ct_id"
    bootstrap_admin "$ct_id"

    if [[ -n "$OLD_VERSION" && -n "$INSTALLED_VERSION" && "$OLD_VERSION" != "$INSTALLED_VERSION" ]]; then
        ok "Update abgeschlossen: ${OLD_VERSION} → ${INSTALLED_VERSION} (Daten blieben erhalten)"
    else
        ok "Update abgeschlossen: ${INSTALLED_VERSION:-KeptBox ist aktuell} (Daten blieben erhalten)"
    fi
    print_summary
}

# ── Uninstall ──────────────────────────────────────────────────────────────
do_uninstall() {
    header "🗑️  Deinstalliere KeptBox"

    local ct_id
    ct_id=$(find_ct_id_by_hostname || true)
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden – nichts zu tun."
        return 0
    fi
    CT_ID="$ct_id"

    warn "Container $ct_id ($CT_HOSTNAME) wird GESTOPPT und GELÖSCHT."
    warn "ALLE Daten gehen verloren: Dateien/Fotos/Datenbank unter ${APP_DIR}!"
    if ! $ASSUME_YES; then
        local answer=""
        if ! read -r -t 60 -p "Wirklich löschen? (ja/NEIN): " answer; then
            die "Keine Bestätigung erhalten (nicht-interaktiv?) – nichts gelöscht.\n  Erzwingen:  ${ONE_LINER} --uninstall --yes"
        fi
        if [[ "$answer" != "ja" ]]; then
            info "Abgebrochen – nichts gelöscht."
            return 0
        fi
    fi
    pct stop "$ct_id" || true
    pct destroy "$ct_id" --purge
    ok "Container $ct_id entfernt."
}

# ── Status ─────────────────────────────────────────────────────────────────
do_status() {
    header "📊 Status KeptBox"
    info "Installer-Version: v${INSTALLER_VERSION} | Upstream: ${UPSTREAM_OWNER}/${UPSTREAM_REPO}"

    local ct_id=""
    if [[ -n "$CT_ID" ]] && pct status "$CT_ID" &>/dev/null; then
        ct_id="$CT_ID"
    else
        ct_id=$(find_ct_id_by_hostname || true)
    fi
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden."
        info "Installieren:  ${ONE_LINER}"
        return 0
    fi
    CT_ID="$ct_id"

    pct list 2>/dev/null | awk -v id="$ct_id" '$1==id {print "Container:  " $1 " (" $2 ") – " $NF}'

    local state
    state=$(pct status "$ct_id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" != "running" ]]; then
        warn "Container $ct_id ist nicht gestartet (${state:-unbekannt}) – Service/Web-UI ohne Start nicht prüfbar."
        info "Starten:    pct start $ct_id"
        return 0
    fi

    read_existing_unit_settings "$ct_id"

    if pct exec "$ct_id" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        ok "Service:   ${SERVICE_NAME} läuft (systemctl is-active)"
    else
        err "Service:   ${SERVICE_NAME} läuft NICHT"
        info "Logs:      pct exec $ct_id -- journalctl -u ${SERVICE_NAME} -e"
    fi

    INSTALLED_VERSION=$(pct exec "$ct_id" -- "$BIN_PATH" version 2>/dev/null | head -1 || true)
    if [[ -n "$INSTALLED_VERSION" ]]; then
        info "Version:   ${INSTALLED_VERSION}"
    else
        warn "Version:   nicht lesbar (${BIN_PATH} version)"
    fi

    local code=""
    code=$(pct exec "$ct_id" -- curl -s -o /dev/null --max-time 3 -w '%{http_code}' \
           "http://127.0.0.1:${APP_PORT}${HEALTH_PATH}" 2>/dev/null || true)
    if [[ "$code" == "200" ]]; then
        ok "Health:    im Container HTTP 200 (${HEALTH_PATH} auf Port ${APP_PORT})"
    else
        warn "Health:    im Container HTTP ${code:-unbekannt} (${HEALTH_PATH} auf Port ${APP_PORT})"
    fi

    local ip host_code=""
    ip=$(get_ct_ip "$ct_id")
    if [[ -n "$ip" ]]; then
        host_code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
                    "http://${ip}:${APP_PORT}${HEALTH_PATH}" || true)
        if [[ "$host_code" == "200" ]]; then
            ok "Web-UI:    http://${ip}:${APP_PORT}  (HTTP 200)"
        else
            warn "Web-UI:    HTTP-Code ${host_code:-unbekannt} von http://${ip}:${APP_PORT}"
        fi
        info "Daten:     ${APP_DIR} | Port: ${APP_PORT}"
    else
        warn "Container hat keine IP (läuft er?)."
    fi
}

# ── Main ───────────────────────────────────────────────────────────────────
parse_args "$@"

TMP_DIR=$(mktemp -d)

if $UNINSTALL; then
    do_uninstall
elif $UPDATE; then
    do_update
elif $STATUS_CHECK; then
    do_status
else
    do_install
fi
