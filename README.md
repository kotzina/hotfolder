# Securikett Hotfolder

SMB3-Freigabe als Container. Externe Systeme legen Dateien per SMB ab, ein zweiter
Container verarbeitet sie über dasselbe Verzeichnis — die Anwendung braucht keinen
SMB-Client.

```mermaid
flowchart LR
    C[SMB-Clients] -->|TCP 445| S[hotfolder-smb<br/>smbd, SMB3 only]
    S --- V[(Bind-Mount<br/>HOTFOLDER_PATH)]
    V --- A[hotfolder-app<br/>gleiche UID/GID]
```

SMB1 und SMB2 sind serverseitig abgeschaltet (`server min protocol = SMB3`), Gastzugriff
ist aus (`map to guest = never`), NetBIOS entfällt — nur TCP 445.

## Voraussetzungen

Linux-Host mit Docker Engine und systemd, Port 445 frei. Compose v2
(`docker compose`) oder die alte v1 (`docker-compose`) — beide funktionieren.

## Installation

```bash
sudo git clone git@github.com:kotzina/hotfolder.git /opt/hotfolder
cd /opt/hotfolder

sudo cp .env.example .env
sudo chmod 600 .env
sudo nano .env                 # mindestens SMB_PASSWORD setzen

sudo docker compose up -d --build
sudo docker compose ps         # hotfolder-smb muss "healthy" werden
```

`HOTFOLDER_PATH` (Default `./upload`) wird beim ersten Start angelegt und auf
`SMB_UID:SMB_GID` gesetzt.

Alle Schlüssel aus `.env.example` müssen in `.env` stehen bleiben. `docker-compose.yml`
enthält bewusst keine `${VAR:-default}`-Fallbacks — die alte v1 lehnt diese Syntax mit
`Invalid interpolation format` ab.

### Ältere Docker-Hosts

Debian 13 bringt glibc 2.41, die den `clone3`-Syscall benutzt. Docker vor 20.10 blockt den
im Standard-seccomp-Profil und liefert `EPERM` statt `ENOSYS`, worauf glibc nicht
zurückfallen kann — jeder Kindprozess stirbt und der Build bricht mit
`Problem executing scripts APT::Update::Post-Invoke` ab. Dann in `.env`:

```
BASE_IMAGE=debian:bullseye-slim
```

Bullseye liefert Samba 4.13. Der Entrypoint erkennt die ältere Version und passt sich an;
funktional identisch, und Share-Browsing funktioniert dort sogar ohne
`SMB_ENABLE_BROWSING`, weil die RPC-Dienste noch in `smbd` stecken.

### Compose v1

Auf älteren Hosts (RHEL/CentOS 7 und Vergleichbares) liegt oft nur die Python-Variante.
Dann durchgehend `docker-compose` mit Bindestrich verwenden und in
`/etc/systemd/system/hotfolder.service` beide `ExecStart`/`ExecStop`-Zeilen von
`/usr/bin/docker compose` auf `/usr/bin/docker-compose` umstellen. Der `version: "3"`-Key
in `docker-compose.yml` ist genau dafür da; v2 ignoriert ihn mit einer Warnung.

## Autostart

```bash
sudo cp hotfolder.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now docker hotfolder
```

Die Unit fährt den Stack beim Boot hoch; `restart: unless-stopped` fängt zusätzlich
Container-Abstürze im laufenden Betrieb ab. Nach einem Reboot prüfen mit
`systemctl status hotfolder`.

## Clients verbinden

Share `SHARE_NAME` (Default `hotfolder`), Benutzer `SMB_USER`.

```bash
# Windows
\\<host>\hotfolder
net use Z: \\<host>\hotfolder /user:hotfolder *

# Linux (cifs-utils)
sudo mount -t cifs //<host>/hotfolder /mnt/hotfolder \
  -o vers=3.1.1,username=hotfolder,uid=1000,gid=1000,file_mode=0664,dir_mode=0775

# macOS: Finder → Mit Server verbinden → smb://<host>/hotfolder

# Test
smbclient //<host>/hotfolder -U hotfolder -m SMB3 -c 'ls'
```

Für `/etc/fstab` die Zugangsdaten in eine `credentials`-Datei mit `chmod 600` auslagern,
nicht in die fstab-Zeile schreiben.

### Browsing

Der direkte Pfad `\\<host>\hotfolder` funktioniert immer. Das *Auflisten* der Freigaben
(`\\<host>` im Explorer, `smbclient -L`, `net view`) läuft über die srvsvc-RPC-Pipe und
braucht den zusätzlichen Daemon `samba-dcerpcd` — deshalb `SMB_ENABLE_BROWSING=yes`
setzen und neu starten. Verifizieren:

```bash
docker compose exec hotfolder-smb smbclient -L localhost -U "$SMB_USER" -m SMB3
```

Bleibt die Liste leer, ist Browsing auf der Plattform nicht verfügbar; der direkte Pfad
bleibt davon unberührt. Unter WSL2 ist das reproduzierbar der Fall — `samba-dcerpcd` kann
dort seine Unix-Sockets nicht binden.

## Zugriff aus anderen Containern

`hotfolder-app` in `docker-compose.yml` ist der Anschlusspunkt: `APP_IMAGE` in `.env`
austauschen und das `command`-Override entfernen, damit das eigene Image seinen `CMD`
fährt. Zwei Bedingungen:

1. **Gleicher Mount-Pfad** — beide Services binden `${HOTFOLDER_PATH}` ein.
2. **Gleiche UID/GID** — der App-Container läuft mit `user: "${SMB_UID}:${SMB_GID}"`.
   Sonst kann er per SMB geschriebene Dateien lesen, aber nicht löschen oder verschieben.

Nur lesend: `- ${HOTFOLDER_PATH:-./upload}:/upload:ro`. Weitere Consumer nach demselben
Muster als zusätzliche Services ergänzen.

## Konfiguration

Alles über `.env`, kommentiert in `.env.example`.

| Variable | Default | Bedeutung |
|---|---|---|
| `BASE_IMAGE` | `debian:trixie-slim` | Basis-Image; `debian:bullseye-slim` für alte Docker-Hosts |
| `SMB_USER` | — | SMB-Benutzername (Pflicht) |
| `SMB_PASSWORD` | — | SMB-Passwort (Pflicht) |
| `SHARE_NAME` | `hotfolder` | Freigabename |
| `HOTFOLDER_PATH` | `./upload` | Host-Verzeichnis hinter der Freigabe |
| `SMB_UID` / `SMB_GID` | `1000` | Owner der Dateien, muss zum App-Container passen |
| `SMB_WORKGROUP` | `WORKGROUP` | Windows-Arbeitsgruppe |
| `SMB_ENCRYPT` | `desired` | SMB3-Transportverschlüsselung: `off`/`desired`/`required` |
| `SMB_READONLY` | `no` | `yes` macht die Freigabe schreibgeschützt |
| `SMB_ENABLE_BROWSING` | `no` | Freigabenliste über RPC, siehe oben |
| `SMB_LOG_LEVEL` | `1` | smbd-Loglevel, `3` zum Debuggen |
| `SMB_BIND_ADDR` | `0.0.0.0` | Host-Interface für den SMB-Port |
| `SMB_HOST_PORT` | `445` | Host-Port; nur ändern, wenn 445 belegt ist |
| `APP_IMAGE` | `alpine:3.22` | Image des verarbeitenden Containers |

`SMB_HOST_PORT` ist ein Notnagel: Windows-Clients sprechen SMB ausschließlich über 445.
Ein abweichender Port hilft nur mit vorgeschalteter Portweiterleitung.

## Betrieb

```bash
cd /opt/hotfolder
sudo docker compose logs -f hotfolder-smb
sudo docker compose ps
sudo systemctl restart hotfolder
```

Passwort wechseln: `SMB_PASSWORD` in `.env` ändern, `systemctl restart hotfolder`. Der
Entrypoint setzt das Samba-Passwort bei jedem Start neu.

Firewall — 445 gehört nicht ins offene Netz:

```bash
sudo ufw allow from 10.0.0.0/24 to any port 445 proto tcp
```

Alternativ `SMB_BIND_ADDR` auf eine interne Adresse setzen; dann lauscht Docker gar nicht
erst auf allen Interfaces.

## Sicherheit

- `.env` enthält das Passwort im Klartext: `chmod 600`, Owner `root`, nicht ins Git
  (durch `.gitignore` abgedeckt). Härtere Variante: Docker Secrets plus ein
  `SMB_PASSWORD_FILE` im Entrypoint.
- Der Container läuft als root, weil `smbd` Port 445 bindet und die Rechte auf `/upload`
  setzt. Die Freigabe selbst arbeitet per `force user` unter `SMB_UID` und greift nie mit
  Root-Rechten auf Dateien zu.
- `SMB_ENCRYPT=required` erzwingt Transportverschlüsselung. Sinnvoll, sobald alle Clients
  SMB 3.x sprechen; ältere Scanner und Appliances scheitern daran.

## Troubleshooting

| Symptom | Ursache und Abhilfe |
|---|---|
| Build bricht ab mit `Problem executing scripts APT::Update::Post-Invoke` | Docker zu alt für Debian 13, siehe *Ältere Docker-Hosts*. `BASE_IMAGE=debian:bullseye-slim` setzen. |
| `Invalid interpolation format ... in service "services"` | Compose v1 ohne `version`-Key im File. Der Key steht drin — Repo aktualisieren (`git pull`). |
| `address already in use` auf 445 | `ss -lntp \| grep :445`. Meist Host-Samba: `systemctl disable --now smbd`. Unter WSL2 hält Windows den Port — `SMB_HOST_PORT` umstellen und per `netsh interface portproxy` weiterleiten. |
| `\\<host>` zeigt keine Freigaben | Erwartet bei `SMB_ENABLE_BROWSING=no`, siehe *Browsing*. Direkter Pfad funktioniert trotzdem. |
| `NT_STATUS_LOGON_FAILURE` | Benutzer oder Passwort falsch. `docker compose config \| grep SMB_USER` prüft, ob `.env` geladen wurde. |
| `NT_STATUS_ACCESS_DENIED` beim Schreiben | Rechte am Host-Verzeichnis: `docker compose exec hotfolder-smb ls -ldn /upload` — erwartet `drwxrwsr-x 1000 1000`. |
| App kann Dateien nicht löschen | UID/GID weichen ab. `docker compose exec hotfolder-app id` gegen `SMB_UID`/`SMB_GID` prüfen. |
| Client verbindet gar nicht | Sehr alte Clients (Windows XP/7 ohne Update, manche Multifunktionsgeräte) können kein SMB3. `server min protocol` abzusenken würde SMB1 wieder öffnen — solche Geräte gehören hinter ein separates Gateway. |
| Verdacht auf Verschlüsselung | `SMB_ENCRYPT=off` setzen, neu starten. Klappt es dann, beherrscht der Client kein SMB3-Encryption. |
