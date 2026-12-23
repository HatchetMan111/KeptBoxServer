# 🗂️ KeptBox-Proxmox

> **English:** One-click Proxmox LXC installer for KeptBox — a self-hosted file, photo and phone-backup cloud in a single Go binary with built-in web app and Android app.

<p align="center">
  <img src="docs/media/preview.png" alt="KeptBox preview: private cloud for files, photos and phone backups on Proxmox" width="860">
</p>

**Installer-Repo:** [github.com/HatchetMan111/KeptBoxServer](https://github.com/HatchetMan111/KeptBoxServer) · **Upstream:** [keptbox/keptbox](https://github.com/keptbox/keptbox) (AGPL-3.0)

**Deine private Cloud auf Proxmox: ein kleiner LXC-Container für Dateien, Fotos und Handy-Backups – ein einziges Go-Programm mit eingebauter Web-App, SQLite-Datenbank und Android-App. Keine Cloud, keine Tracker, deine Dateien bleiben ganz normale Dateien auf deiner Platte.**

Installer für [keptbox/keptbox](https://github.com/keptbox/keptbox) als unprivilegierten Proxmox-LXC. Das Script lädt das fertige Release-Binary (kein Build im Container), prüft die SHA-256-Summe, richtet einen gehärteten systemd-Dienst ein und verifiziert die Web-UI.

| | |
|---|---|
| **Container** | Debian 13 (Fallback 12), unprivileged, 2 vCPU · 2048 MB RAM · 16 GB Disk (Default) |
| **Dienst** | `kept serve` als systemd-Service `keptbox`, Web-UI/API auf Port **8080** |
| **Binary** | Fertiges GitHub-Release `kept-<version>-linux-<arch>` + `SHA256SUMS`-Prüfung |
| **Daten** | `/srv/kept` – Dateien als normale Dateien in `/srv/kept/files/<username>/`, DB unter `/srv/kept/.kept/` |
| **Helfer** | ffmpeg + Python/OpenCV für Vorschauen & Gesichter: lädt KeptBox auf x86-64 beim ersten Start selbst (`/srv/kept/.kept/helpers`) |
| **Sicherheit** | Unprivileged LXC, eigener Systemuser `kept`, gehärtete systemd-Unit (Upstream-Sandbox), LAN/VPN only |
| **Modi** | Install / `--update` / `--status` / `--uninstall` / `--debug` |

---

## Inhaltsverzeichnis

- [Schnellstart](#schnellstart)
- [Was ist KeptBox?](#was-ist-keptbox)
- [Ressourcen](#ressourcen)
- [Optionen](#optionen)
- [Wie der Installer arbeitet](#wie-der-installer-arbeitet)
- [Erste Schritte nach der Installation](#erste-schritte-nach-der-installation)
- [Update, Status, Deinstallieren](#update-status-deinstallieren)
- [Speicherplatz & größere Datenmengen](#speicherplatz--größere-datenmengen)
- [Sicherheit & Zugriff von außen](#sicherheit--zugriff-von-außen)
- [Bekannte Stolpersteine (LXC)](#bekannte-stolpersteine-lxc)
- [Tests & Live-Nachweis](#tests--live-nachweis)
- [Lizenzhinweise](#lizenzhinweise)

---

## Schnellstart

Auf dem Proxmox-VE-Host als root (Proxmox 8/9, x86_64 oder arm64):

```bash
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)"
```

Der Installer fragt nach Container-ID, CPU, RAM, Disk, Port, unprivileged, optional statischer IP und Root-Passwort (Enter = Defaults). Ohne Rückfragen (Automation):

```bash
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)" -- --non-interactive
```

Mit eigener Disk-Größe, statischer IP und anderem Port (Optionen hinter dem schließenden Anführungszeichen):

```bash
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)" \
  -- --id 210 --rootfs 100 --ip 192.168.1.50/24 --gateway 192.168.1.1 --port 8080
```

Am Ende zeigt der Installer die **URL** (`http://<CT-IP>:8080`), die **KeptBox-Zugangsdaten (Benutzer + Passwort)** und das Container-Root-Passwort. Das erste KeptBox-Admin-Konto legt der Installer automatisch per Setup-API an (`POST /api/v1/setup`) und zeigt Benutzername + Passwort in der Erfolgsmeldung; es gibt keine offene Registrierung. Mit `--no-admin` überspringst du das und legst das Konto beim ersten Web-Besuch selbst an.

> **Hinweis zur Storage-Wahl:** Der Installer wählt automatisch – bevorzugt einen Thin-Pool (`lvmthin`/`zfspool`/`btrfs`), aber nur wenn dort genug Platz für die Wunsch-Disk ist. Sonst nimmt er einen anderen Storage mit genug Platz; hat keiner genug, warnt er und nimmt den größten (sparse, Platz beobachten). Auf volle Thin-Pools schreibt er also nicht blind. Mit `--storage NAME` überschreibst du die Wahl.

---

## Was ist KeptBox?

KeptBox ist eine selbstgehostete Alternative zu Google Drive / iCloud / Nextcloud für Familie und kleines Büro – bewusst klein:

- **Dateien**: Uploads in beliebiger Größe (resumable), Suche nach Name und Dokumentinhalt, Favoriten; PDF, Word, Excel, PowerPoint, Video, Musik und Archive öffnen direkt im Browser.
- **Fotos**: Zeitleiste, Karte, Alben, Personen/Gesichter (optional, CPU-lastig); Vorschauen von Videos/PDFs per ffmpeg/PDFium.
- **Handy-Backup**: Android-App (APK auf GitHub Releases, Obtainium-fähig) sichert Kamera, WhatsApp und gewählte Ordner automatisch ins eigene Netz.
- **Teilen**: Links mit Passwort und Ablaufdatum, Freigaben für Ordner/Alben, Upload-Links.
- **Ordnung & Schutz**: Papierkorb, Dateiversionen, „Rewind" (Ordnerstand zu einem Datum), verschlüsselter Tresor (Vault), Passkeys, 2FA.
- **Betrieb**: einzelnes Go-Programm, SQLite (standardmäßig) oder PostgreSQL, WebDAV für Dateimanager/rclone, verschlüsselte Backups, signierte Updates.
- **Apps**: Web (im Server enthalten), Android (APK); Desktop/iOS sind angekündigt.

KeptBox braucht **kein Docker** und keine Datenbank-Installation – ein statisches Binary, ein Datenordner, ein systemd-Dienst. ~60 MB RAM im Leerlauf, ein Raspberry Pi 4 oder 1 GB RAM reichen laut Upstream.

**Upstream-Doku:** <https://keptbox.github.io/keptbox/> · [docs/install.md](https://github.com/keptbox/keptbox/blob/main/docs/install.md) · [ADR-Sammlung](https://github.com/keptbox/keptbox/tree/main/docs/adr)

---

## Ressourcen

| Lastprofil | vCPU | RAM | Disk | Bemerkung |
|---|---|---|---|---|
| leicht (nur Dateien, wenige Nutzer) | 1 | 1024 MB | 8 GB + Daten | Binary ~33 MB, ~60 MB RAM idle |
| **Default (Familie, Fotos, Handy-Backup)** | **2** | **2048 MB** | **16 GB + Daten** | Vorschauen/Gesichter laufen auf CPU |
| intensiv (große Fotoliste, Gesichtserkennung, viele parallele Vorschauen) | 4 | 4096 MB | 32 GB + Daten | `KEPT_PREVIEW_WORKERS` ggf. anpassen |

- **Disk:** 16 GB decken Debian + Binary + Helfer (~0,5 GB entpackt) + Spielraum ab. **Deine Dateien/Fotos wachsen mit** – die Disk rechtzeitig vergrößern (`pct resize <ID> rootfs +100G`) oder `--rootfs` gleich größer wählen. Upstream-Empfehlung: lieber größer planen.
- Helfer: Auf **x86-64** lädt KeptBox beim ersten Start selbst ~185 MB (Python 3.12, OpenCV headless, numpy, pypdfium2, ffmpeg) nach `/srv/kept/.kept/helpers` (~500 MB entpackt) – kein apt-Paket, kein root nötig. Auf **arm64** ist das nicht eingebaut; dort werden System-Pakete genutzt (`apt install ffmpeg poppler-utils python3-opencv`), Vorschauen/Gesichter sind optional.

---

## Optionen

Optionen werden direkt hinter dem schließenden Anführungszeichen des Einzeilers angehängt (`... " --id 210`).

| Option | Default | Bedeutung |
|---|---|---|
| `--id ID` | nächste freie ab 200 | Container-ID (prüft `pct` **und** `qm`) |
| `--hostname NAME` | `keptbox` | Container-Hostname |
| `--storage NAME` | automatisch | Storage für rootfs (Thin-Pool zuerst) |
| `--rootfs GB` | `16` | Disk-Größe in GB (>= 4) |
| `--cores N` | `2` | vCPUs |
| `--memory MB` | `2048` | RAM in MB (>= 512) |
| `--swap MB` | `1024` | Swap in MB |
| `--bridge BR` | `vmbr0` | Netzwerk-Bridge |
| `--ip CIDR` | `dhcp` | statische IP, z. B. `192.168.1.50/24` |
| `--gateway GW` | – | Gateway (Pflicht bei statischer IP) |
| `--password PW` | automatisch generiert | Root-Passwort des Containers |
| `--sshkey PFAD\|URL` | – | Public-Key für SSH-Login als root |
| `--port PORT` | `8080` | Web-UI/API-Port |
| `--tz ZONE` | Host-Zeitzone, sonst `Europe/Berlin` | Zeitzone im Container |
| `--version X.Y.Z` | neueste von GitHub | KeptBox-Release pinnen |
| `--admin-user NAME` | `admin` | Benutzername des ersten KeptBox-Admin-Kontos (2–32 Zeichen: Kleinbuchstaben, Ziffern, `. _ -`) |
| `--admin-email MAIL` | `admin@keptbox.local` | E-Mail des Admin-Kontos |
| `--admin-password PW` | automatisch generiert (20 Hex-Zeichen) | Passwort des Admin-Kontos (min. 10 Zeichen; keine `"`/`\`/Tabs/Zeilenumbrüche) |
| `--no-admin` | aus | Kein Admin-Konto automatisch anlegen – erster Web-Besuch fragt danach |
| `--privileged` | aus | Privileged Container (nicht empfohlen) |
| `--force` | aus | vorhandenen Container mit gleichem Hostname löschen und neu anlegen |
| `--yes` / `-y` | aus | Rückfragen überspringen |
| `--non-interactive` | aus | wie `--yes` (Automation ohne TTY) |
| `--update` | – | Binary im bestehenden Container aktualisieren (Daten & Port bleiben) |
| `--uninstall` | – | Container stoppen und löschen (alle Daten weg!) |
| `--status` | – | Service, Version, Health-Check und URL anzeigen |
| `--debug` | – | vollständiges `bash -x`-Trace |

Zusätzlich werden Umgebungsvariablen als Defaults akzeptiert: `CT_ID`/`CTID`, `CT_HOSTNAME`, `CT_STORAGE`/`STORAGE`, `CT_ROOTFS`/`DISK`, `CT_CORES`/`CPU`, `CT_MEMORY`/`RAM`, `CT_SWAP`, `CT_BRIDGE`/`BRIDGE`, `CT_IP`/`STATIC_IP`, `CT_GATEWAY`/`GATEWAY`, `CT_PASSWORD`, `CT_SSHKEY`, `APP_PORT`/`PORT`, `TZ_NAME`, `KEPT_VERSION`, `ADMIN_USER`, `ADMIN_EMAIL`, `ADMIN_PASSWORD`.

---

## Wie der Installer arbeitet

1. **Vorprüfung**: root + `pct`, bestehende CTs mit gleichem Hostname (bietet Update an bzw. `--force`), Eingabe-Validierung, platzbewusste Storage-Wahl (Thin-Pool zuerst – aber nur mit genug freiem Platz für die Disk; sonst Ausweich-Storage bzw. größter mit Warnung), arch-passendes Debian-13/12-Template (`pveam`, amd64/arm64).
2. **Container**: `pct create` unprivileged, `nesting=1,keyctl=1`, `onboot=1`, `--start 1`; prüft danach, ob der CT wirklich läuft (`Failed to spawn`-Falle), wartet auf DHCP-IP und DNS (3× bestätigt, sonst Fallback-Nameserver + dhclient-Hook).
3. **Im Container** (idempotent):
   - `ca-certificates` + `curl` (nur falls nötig), Zeitzone setzen
   - Systemuser `kept`, Datenordner `/srv/kept` (`kept:kept`, 0750)
   - Architektur erkennen (`amd64`/`arm64`), Zielversion bestimmen (GitHub-Release-Redirect oder `--version`)
   - Release `kept-<ver>-linux-<arch>` + `SHA256SUMS` laden, **SHA-256 prüfen**, neues Binary **vor** dem Austausch mit `kept version` testen, dann atomar nach `/usr/local/bin/kept` (bei `--update` bleibt das alte Binary bei jedem Fehler intakt)
   - `sysctl.d/99-keptbox.conf`: `fs.inotify.max_user_watches = 1048576` (große Dateibäume)
   - systemd-Unit `keptbox.service`: `User=kept`, `KEPT_DATA_DIR=/srv/kept`, `KEPT_LISTEN=:<port>`, `Restart=always`, Sandboxing wie Upstream (`ProtectSystem=strict`, `ReadWritePaths=/srv/kept`, `PrivateTmp`, `NoNewPrivileges`, `RestrictAddressFamilies`, `LimitNOFILE=65536` …)
   - `daemon-reload`, `enable`, `restart`
4. **Verifikation**: `systemctl is-active`, `kept version`, Health-Check im CT (`http://127.0.0.1:<port>/api/v1/health` → HTTP 200) und vom Proxmox-Host über `http://<CT-IP>:<port>/api/v1/health` → HTTP 200. Bei Fehlern: vollständige Diagnose (`systemctl status`, `journalctl -u keptbox`).
5. **Admin-Konto**: `GET /api/v1/setup` prüft, ob noch kein Konto existiert; falls ja, legt der Installer per `POST /api/v1/setup` das erste Admin-Konto an (`--admin-user`, `--admin-email`, `--admin-password` oder automatisch generiertes 20-Zeichen-Hex-Passwort). Existiert schon ein Konto (z. B. bei `--update`), bleibt es unangetastet – kein Reset. Mit `--no-admin` wird dieser Schritt übersprungen.
6. **Summary**: URL, Version, Datenpfad, **KeptBox-Login (Benutzer / Passwort)**, Container-Login (root / Passwort), nächste Schritte, Update-/Deinstall-Befehle.

Bei `--update` liest der Installer den Port (und `KEPT_DATA_DIR`) aus der bestehenden Unit, sofern nicht per `--port` überschrieben – dein Setup bleibt erhalten. Daten in `/srv/kept` bleiben unberührt; das Binary wird ersetzt und der Dienst neu gestartet.

---

## Erste Schritte nach der Installation

1. **URL öffnen und anmelden**: `http://<CT-IP>:8080` → mit dem in der Summary angezeigten **Admin-Konto** (`Benutzer` / `Passwort`) anmelden. Das Passwort steht nur einmal in der Installationsausgabe – bitte nach dem ersten Login unter *Settings → Account → Change Password* ändern. (Mit `--no-admin` oder falls die automatische Anlage scheiterte: beim ersten Besuch Konto anlegen.)
2. **Personen hinzufügen**: *Settings → Account → Administration → Add person* (mit Speicherlimit, wenn gewünscht). Niemand kann sich selbst registrieren.
3. **Android-App**: APK von <https://github.com/keptbox/keptbox/releases> (Obtainium-fähig); in der App Servername + Adresse `http://<CT-IP>:8080` eintragen. Laufende Sicherungen: Kamera, WhatsApp, gewählte Ordner.
4. **Dateien**: liegen als normale Dateien unter `/srv/kept/files/<username>/`. Was du per Dateimanager/rsync dort ablegst, erscheint innerhalb von Sekunden (Watch); Änderungen von anderen Maschinen (SMB/NFS) findet der periodische Scan (alle 15 min, `KEPT_SCAN_INTERVAL`).
5. **WebDAV / rclone**: unter *Settings → App-Passwörter* ein App-Passwort erzeugen; Windows/macOS/Linux-Dateimanager bzw. rclone sprechen den WebDAV-Endpunkt an (siehe Upstream-Doku).
6. **Backups**: KeptBox sichert die Datenbank täglich (7 Kopien in `/srv/kept/.kept/backups/`), bei Bedarf verschlüsselte Backups auf ein zweites Ziel (`KEPT_BACKUP_TARGETS`). **Zusätzlich**: Container per `vzdump`/`pct backup` oder Proxmox-Backup-Schedule sichern.

---

## Update, Status, Deinstallieren

```bash
# Status: Service, Version, Health-Check (im CT und über CT-IP)
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)" -- --status

# Update: neuestes (oder mit --version gepinntes) Release laden, SHA-256 prüfen, Binary tauschen, Dienst neu starten
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)" -- --update

# Update auf eine bestimmte Version
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)" -- --update --version 0.9.0

# Deinstallieren (löscht Container + ALLE Dateien/Fotos/Daten!)
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)" -- --uninstall --yes
```

Im Container selbst:

```bash
pct exec <ID> -- journalctl -u keptbox -f          # Logs
pct exec <ID> -- systemctl restart keptbox         # Dienst neu starten
pct enter <ID>                                     # Konsole
```

> Upstream liefert mit `kept update` ein eigenes signiertes Update-Kommando. Da das Binary hier root gehört und der Dienst nur in `/srv/kept` schreiben darf, blockiert die Sandbox das – der Web-Admin zeigt dann den Befehl. **Der vorgesehene Update-Weg in diesem Setup ist deshalb `--update`** (lädt das offizielle GitHub-Release + prüft `SHA256SUMS`). Ein Rollback ist möglich, indem du mit `--update --version <alte Version>` zurückgehst; vor Schema-Migrationen legt KeptBox selbst Kopien in `/srv/kept/.kept/backups/` ab.

---

## Speicherplatz & größere Datenmengen

Der Default (16 GB) reicht für das Programm + Helfer + eine kleine Bibliothek. Fotos/Videos wachsen schnell – drei Wege:

1. **Disk vergrößern** (einfachster Weg, wenn der Storage Platz hat):
   ```bash
   pct resize <ID> rootfs +100G
   ```
   In KeptBox passiert nichts weiter; das Dateisystem wächst je nach Storage automatisch (lvmthin/zfs) oder mit `resize2fs` (dir-Sparse-File).
2. **Daten auf eine Host-Disk auslagern** (Bind-Mount): Host-Ordner per `pct set <ID> -mp0 /mnt/hdd/keptbox,mp=/mnt/keptbox` einhängen, dann im Container:
   ```bash
   systemctl stop keptbox
   chown -R kept:kept /mnt/keptbox
   runuser -u kept -- kept move --data-dir /srv/kept /mnt/keptbox
   ```
   `/srv/kept` enthält danach einen Signpost auf den neuen Ort. Die systemd-Unit muss den neuen Pfad schreiben dürfen (Sandbox!):
   ```bash
   systemctl edit keptbox
   # [Service]
   # ReadWritePaths=/mnt/keptbox
   systemctl start keptbox
   ```
   (Upstream-Doku *Which disk* / `docs/install.md` beschreibt das Vorgehen ausführlich.)
3. **Frisch mit großem `--rootfs`** installieren (z. B. `--rootfs 200`), wenn der Storage genug Platz hat.

**Kein Backup, kein Mitleid:** Proxmox-`vzdump`/`pct backup` einrichten oder KeptBox-Backup-Ziel (`KEPT_BACKUP_TARGETS`) konfigurieren.

---

## Sicherheit & Zugriff von außen

- **Kein HTTPS eingebaut.** Im LAN ist `http://<CT-IP>:8080` okay; **nicht direkt ins Internet öffnen**. Für Zugriff von außen einen der Upstream-Wege nehmen:
  - **Tailscale** (empfohlen, einfach): `tailscale serve --bg 8080` auf dem Server – nur eigene Geräte, automatisch HTTPS.
  - **Caddy/nginx als Reverse Proxy** mit HTTPS. Dann **zwingend**:
    - `KEPT_LISTEN=127.0.0.1:8080` setzen (Unit-Anpassung, damit nur der Proxy erreichbar ist),
    - `KEPT_TRUST_PROXY=true` und `KEPT_PUBLIC_URL=https://kept.example.com` setzen.
    - Bei nginx: `client_max_body_size 0` und `proxy_buffering off` (sonst stoppen Uploads bei 1 MB / Live-Updates fehlen).
    Siehe Upstream `deploy/nginx/keptbox.conf` und `deploy/caddy/Caddyfile`.
- **Passkeys** funktionieren nur mit Domainname + HTTPS (Browser-Regel); im LAN reicht Passwort (+ optional 2FA).
- **Nach dem ersten Start**: KeptBox-Admin-Passwort ändern (Summary-Passwort war einmalig sichtbar); Container-Root-Passwort ändern, falls es in der Summary angezeigt wurde.
- **Container-Isolation**: unprivileged, eigener Systemuser `kept`, systemd-Sandbox (nur `/srv/kept` beschreibbar, kein Home-Zugriff, `NoNewPrivileges`, eingeschränkte Address-Familien). `--privileged` nur im Notfall.
- **Lizenz**: Upstream ist AGPL-3.0; wer KeptBox als Netzwerkdienst anbietet und ändert, muss die Änderungen offenlegen. Name/Logo sind Upstream-Trademarks.

---

## Bekannte Stolpersteine (LXC)

| Thema | Problem | Lösung |
|---|---|---|
| Storage voll | `local-lvm` (Thin-Pool) fast voll → Disk/Thin-Pool läuft voll | Installer prüft `pvesm status` und nimmt einen Thin-Pool nur bei genug freiem Platz (sonst Ausweich-Storage mit Warnung; notfalls größter Storage, ggf. sparse). Mit `--storage local` oder `--rootfs 8` selbst steuern; Thin-Pool aufräumen/vergrößern |
| Helfer auf arm64 | Kein Auto-Download von Python/OpenCV/ffmpeg | `apt install ffmpeg poppler-utils python3-opencv` (optional, Vorschauen/Gesichter gehen auch ohne) |
| DNS im CT | DHCP-DNS flaky → Downloads scheitern | Installer prüft 3× und setzt Fallback-Nameserver + dhclient-Hook |
| inotify-Limit | „cannot watch every folder" im Log bei riesigen Bäumen | Installer setzt `fs.inotify.max_user_watches = 1048576` (sysctl.d); notfalls Scan nutzen |
| `pct create --start 1` | Exit 0 trotz „Failed to spawn" (Architektur-Mismatch) | Installer prüft Status danach, lädt arch-passendes Template, gibt bei Spawn-Fehler `pct start`-Ausgabe aus |
| Port ändern | Port steckt in der Unit als `KEPT_LISTEN=:<port>` | `--update --port N` oder `systemctl edit keptbox` + restart |
| DHCP | CT-IP kann wechseln → URL/Android-App verwirrt | DHCP-Reservierung im Router oder `--ip ... --gateway ...` |
| `kept update` im Web | Sandbox blockiert Schreiben nach `/usr/local/bin` | Installer `--update` verwenden (siehe oben) |
| `KEPT_DISK_ROOTS` | Setup fragt nach Disk, wenn mehrere Disks sichtbar | Klappt nur mit gemounteten Disks; im LXC normalerweise eine Disk, `KEPT_DATA_DIR` ist gesetzt → keine Frage |
| Zeitzone | Debian-Template oft UTC | Installer setzt Host-Zeitzone bzw. `--tz` |
| Firewall | Port im CT blockiert | `pct config <ID> \| grep firewall`; net0 wird mit `firewall=0` angelegt; PVE-Firewall-Regeln prüfen |

---

## Tests & Live-Nachweis

**Mock-Harness** (`harness/run.sh`, kein Proxmox nötig – mockt `pct`/`qm`/`pveam`/`pvesm`/`curl`/`apt`/`systemctl`/DNS in einer User-Namespace, Inner-Script läuft echt):

```bash
bash harness/run.sh
# → Ergebnis: 279 bestanden, 0 fehlgeschlagen
```

Abgedeckt u. a.: alle Argument-/Validierungsfehler, Install End-to-End (inkl. nacktem Debian: `curl`/`ca-certificates` werden per apt nachinstalliert), **Admin-Konto-Anlage** (automatisch mit 20-Zeichen-Passwort + Login-Zeilen in der Summary, `--admin-user/--admin-email/--admin-password`, `--no-admin`, bestehendes Konto bei `--update` unangetastet, `--update` ohne Konto legt an, Anlage-Fehler → Warnung ohne Install-Abbruch), platzbewusste Storage-Wahl (Thin-Pool mit Platz, Thin-Pool zu voll → `local` mit Warnung, kein Storage groß genug → größter mit Warnung, kein Thin-Pool → `dir`), statische IP + alle Optionen + Versions-Pin, SSH-Key, Env-Variablen, `--non-interactive`, arm64-Pfad, Template-Download, DNS-Fallback, SHA-256-Mismatch (nichts installiert), Download-/SHA256SUMS-/Versionsfehler, defektes Binary (altes bleibt intakt), Health-Check-Fehler mit Diagnose, Spawn-Fehler, bestehender CT / `--force`, `--update` (Port aus Unit, `--port`-Override, gestoppter CT, defektes Binary, Versions-Pin), `--status` (alle Zustände), `--uninstall` (Bestätigung/`--yes`), `$0`-Fallback (`bash -c`), `--debug`.

**Live-Test auf ProxSmartHome (PVE 9.1.1, 2026-12-18) – über den GitHub-One-Liner:**

- Ablauf wie beim Nutzer: exakt der README-Einzeiler (`bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/KeptBoxServer/main/install/keptbox.sh)"`) auf 10.120.1.11 ausgeführt, ohne lokale Dateien.
- Installationsdauer ~108 s. **CT 201 `keptbox`**, unprivileged, 2 vCPU / 2048 MB / 16 GB, DHCP-IP **10.120.1.145**, Port 8080, `onboot: 1`.
- Storage-Wahl automatisch: `local-lvm` hatte nur 8,2 GB frei, `local` 14,1 GB (beides < 16 GB) → Warnung *„Kein Storage hat 16 GB frei – nutze 'local' mit 14.1 GB frei"* → Rootfs `local:201/vm-201-disk-0.raw,size=16G` (sparse).
- `kept 0.9.0 (unknown, go1.27.3)`, SHA-256 verifiziert, Helfer (ffmpeg/Python/OpenCV) beim ersten Start selbst geladen (`helpers: ready`, `faces: on`).
- Verifikation: Health im CT und vom Host **200** `{"status":"ok"}`, Web-UI `/` 200 (2829 Bytes).
- **`--status`** über den README-Einzeiler → grün. **`--update`** über den README-Einzeiler → grün (SHA-256 verifiziert, Binary ersetzt, Dienst neu gestartet, Health 200, Daten erhalten).
- **Reboot-Test**: `pct reboot 201` → nach ~4 s Dienst wieder aktiv (Uptime 6 s, frischer Prozess), Health im CT + vom Host **200**, Helfer sofort wieder da, IP unverändert 10.120.1.145.

> Vorheriger Lauf mit scp-installiertem Script (CT 201 @ 10.120.1.197, `--storage local --rootfs 8`) war ebenfalls grün; der Test-CT wurde für den GitHub-One-Liner-Lauf gelöscht und neu angelegt.

**Live-Test v1.1.0 – Admin-Konto & Zugangsdaten (19.12.2026, GitHub-One-Liner):**

- `--update` auf dem bestehenden CT 201 (10.120.1.145): *„Admin-Konto existiert bereits – bleibt unverändert (kein Reset)"*, Health 200, Daten erhalten.
- Frischer Test-CT per README-Einzeiler mit `-- --hostname keptbox-test --id 211 --storage local --rootfs 8`: **CT 211 @ 10.120.1.235:8080**, `kept 0.9.0`. Summary zeigte:
  `👤 Login: admin / <20-Zeichen-Hex>` und `Benutzer: admin   Passwort: <…>` sowie `🔑 Container: root / <CT-PW>`.
- `GET /api/v1/setup` → `{"needs_setup":false}`; Login mit dem generierten Passwort → **HTTP 200** (`is_admin: true`), `/api/v1/me` mit Session-Cookie **200**, falsches Passwort → **401**.
- Test-CT 211 danach per `--uninstall --yes` entfernt; CT 201 blieb unangetastet.

---

## Lizenzhinweise

- **KeptBox** (Upstream): [GNU AGPL v3](https://github.com/keptbox/keptbox/blob/main/LICENSE); Name/Logo sind Marken der Upstream-Urheber ([TRADEMARK.md](https://github.com/keptbox/keptbox/blob/main/TRADEMARK.md)).
- **Dieses Installer-Repo**: MIT-Lizenz (siehe `LICENSE`) – unabhängig vom Upstream, kein offizielles KeptBox-Projekt.
- Android-APK: Download ausschließlich von den offiziellen GitHub-Releases des Upstreams.

---

**Weitere Projekte:** [Self-Hosted on Proxmox – Index](https://github.com/HatchetMan111/selfhosted-on-proxmox)
