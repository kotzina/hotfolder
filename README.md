# Securikett Hotfolder

SMB3-Freigabe als Container. Externe Systeme legen Dateien per SMB ab, ein zweiter
Container verarbeitet sie über dasselbe Verzeichnis — die Anwendung braucht keinen
SMB-Client.

```mermaid
flowchart LR
    C[SMB-Clients] -->|TCP 445| S[hotfolder-smb<br/>servercontainers/samba]
    S --- V[(Bind-Mount<br/>HOTFOLDER_PATH)]
    V --- A[hotfolder-app<br/>gleiche UID]
```

Basis ist das fertige Image [`servercontainers/samba`](https://github.com/ServerContainers/samba)
— es wird nichts lokal gebaut. Die Konfiguration liegt vollständig in
`docker-compose.yml` und `.env`.

SMB1 und SMB2 sind serverseitig abgeschaltet (`server min protocol = SMB3`), Gastzugriff
ist aus (`map to guest = never`), NetBIOS, mDNS und WS-Discovery sind deaktiviert — nur
TCP 445.

## Voraussetzungen

Linux-Host mit Docker und systemd, Port 445 frei. Compose v2 (`docker compose`) oder die
alte v1 (`docker-compose`) — beide funktionieren.

## Installation

```bash
sudo git clone git@github.com:kotzina/hotfolder.git /opt/hotfolder
cd /opt/hotfolder

sudo cp .env.example .env
sudo chmod 600 .env
sudo nano .env                 # SMB_PASSWORD setzen

# Das Freigabeverzeichnis muss dem Share-User gehören — das Image chownt nicht.
sudo install -d -o 1000 -g 1000 -m 2775 upload

sudo docker compose up -d
sudo docker compose ps         # hotfolder-smb muss "healthy" werden
```

Weicht `SMB_UID` von 1000 ab, den Wert im `install`-Aufruf mitziehen. Ohne diesen Schritt
gehört das Verzeichnis root und jeder Schreibversuch endet in `NT_STATUS_ACCESS_DENIED`.

Alle Schlüssel aus `.env.example` müssen in `.env` stehen bleiben. `docker-compose.yml`
enthält bewusst keine `${VAR:-default}`-Fallbacks — die alte v1 lehnt diese Syntax mit
`Invalid interpolation format` ab.

### Compose v1

Auf älteren Hosts (RHEL/CentOS 7 und Vergleichbares) liegt oft nur die Python-Variante.
Dann durchgehend `docker-compose` mit Bindestrich verwenden und in
`/etc/systemd/system/hotfolder.service` `ExecStart`/`ExecStop` von
`/usr/bin/docker compose` auf `/usr/bin/docker-compose` umstellen. Der `version: "3"`-Key
in `docker-compose.yml` ist genau dafür da; v2 ignoriert ihn mit einer Warnung.

### Wenn `docker pull` scheitert

`servercontainers/samba` wird als OCI-Image-Index veröffentlicht. Docker-Versionen vor
19.03 können damit scheitern (`unsupported media type`). Dann das Image auf einem
aktuellen Rechner holen und als Tarball übertragen:

```bash
# auf einem Rechner mit neuerem Docker
docker pull servercontainers/samba:latest
docker save servercontainers/samba:latest | gzip > samba.tar.gz
scp samba.tar.gz <server>:/tmp/

# auf dem Zielserver
gunzip -c /tmp/samba.tar.gz | sudo docker load
```

Danach `docker-compose up -d` wie gewohnt; das lokal geladene Image wird verwendet.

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

Share `SHARE_NAME` (Default `hotfolder`), Benutzer `hotfolder`.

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

## Zugriff aus anderen Containern

`hotfolder-app` in `docker-compose.yml` ist der Anschlusspunkt: `APP_IMAGE` in `.env`
austauschen und das `command`-Override entfernen, damit das eigene Image seinen `CMD`
fährt. Zwei Bedingungen:

1. **Gleicher Mount-Pfad** — beide Services binden `${HOTFOLDER_PATH}` ein.
2. **Gleiche UID** — der App-Container läuft mit `user: "${SMB_UID}:${SMB_UID}"`. Sonst
   kann er per SMB geschriebene Dateien lesen, aber nicht löschen oder verschieben.

Nur lesend: `- ${HOTFOLDER_PATH}:/upload:ro`. Weitere Consumer nach demselben Muster als
zusätzliche Services ergänzen.

## Konfiguration

Alles über `.env`, kommentiert in `.env.example`.

| Variable | Default | Bedeutung |
|---|---|---|
| `SAMBA_IMAGE` | `servercontainers/samba:latest` | Samba-Image; für Reproduzierbarkeit auf einen datierten Tag pinnen |
| `SMB_PASSWORD` | — | SMB-Passwort (Pflicht) |
| `SHARE_NAME` | `hotfolder` | Freigabename |
| `HOTFOLDER_PATH` | `./upload` | Host-Verzeichnis hinter der Freigabe |
| `SMB_UID` | `1000` | Owner der Dateien, muss zum App-Container passen |
| `SMB_WORKGROUP` | `WORKGROUP` | Windows-Arbeitsgruppe |
| `SMB_ENCRYPT` | `desired` | SMB3-Transportverschlüsselung: `off`/`desired`/`required` |
| `SMB_READONLY` | `no` | `yes` macht die Freigabe schreibgeschützt |
| `SMB_LOG_LEVEL` | `1` | smbd-Loglevel, `3` zum Debuggen |
| `SMB_BIND_ADDR` | `0.0.0.0` | Host-Interface für den SMB-Port |
| `SMB_HOST_PORT` | `445` | Host-Port; nur ändern, wenn 445 belegt ist |
| `APP_IMAGE` | `alpine:3.22` | Image des verarbeitenden Containers |

Der **SMB-Benutzername ist auf `hotfolder` festgelegt**. Das Image kodiert ihn im
Variablen*namen* (`ACCOUNT_hotfolder`), und Compose kann Namen nicht interpolieren.
Umbenennen heißt: `ACCOUNT_`, `UID_` sowie `valid users`/`force user`/`force group` in
`docker-compose.yml` gemeinsam ändern.

`SMB_HOST_PORT` ist ein Notnagel: Windows-Clients sprechen SMB ausschließlich über 445.
Ein abweichender Port hilft nur mit vorgeschalteter Portweiterleitung.

## Betrieb

```bash
cd /opt/hotfolder
sudo docker compose logs -f hotfolder-smb
sudo docker compose ps
sudo systemctl restart hotfolder
```

Passwort wechseln: `SMB_PASSWORD` in `.env` ändern, dann den Container **neu erzeugen** —
ein bloßer Neustart genügt nicht, weil das Image seine Initialisierung über
`/.initialized` im Container-Dateisystem merkt:

```bash
sudo docker compose up -d --force-recreate hotfolder-smb
```

Firewall — 445 gehört nicht ins offene Netz:

```bash
sudo ufw allow from 10.0.0.0/24 to any port 445 proto tcp
```

Alternativ `SMB_BIND_ADDR` auf eine interne Adresse setzen; dann lauscht Docker gar nicht
erst auf allen Interfaces.

## Sicherheit

- `.env` enthält das Passwort im Klartext: `chmod 600`, Owner `root`, nicht ins Git
  (durch `.gitignore` abgedeckt).
- Das Passwort steht als Umgebungsvariable im Container und ist über
  `docker inspect hotfolder-smb` lesbar — wer Docker-Zugriff hat, sieht es.
- Der Container läuft als root, die Freigabe arbeitet per `force user` aber unter
  `SMB_UID` und greift nie mit Root-Rechten auf Dateien zu.
- `SMB_ENCRYPT=required` erzwingt Transportverschlüsselung. Sinnvoll, sobald alle Clients
  SMB 3.x sprechen; ältere Scanner und Appliances scheitern daran.

## Troubleshooting

| Symptom | Ursache und Abhilfe |
|---|---|
| `NT_STATUS_ACCESS_DENIED` beim Schreiben | Freigabeverzeichnis gehört root. `docker compose exec hotfolder-smb ls -ldn /shares/hotfolder` — erwartet `drwxrwsr-x 1000 1000`. Reparatur: `docker compose exec hotfolder-smb sh -c 'chown 1000:1000 /shares/hotfolder && chmod 2775 /shares/hotfolder'` |
| Container in Endlosschleife, Log endet auf `uid '1000' in use` | Eine Gruppe belegt bereits GID 1000. `docker-compose.yml` darf deshalb keinen `GROUP_`-Eintrag haben — busybox `adduser` legt die Gruppe selbst an. |
| `unsupported media type` bei `docker pull` | Docker zu alt für OCI-Indexe, siehe *Wenn docker pull scheitert*. |
| `Invalid interpolation format ... in service "services"` | Compose v1 ohne `version`-Key im File. Der Key steht drin — Repo aktualisieren (`git pull`). |
| `address already in use` auf 445 | `ss -lntp \| grep :445`. Meist Host-Samba: `systemctl disable --now smbd`. |
| `NT_STATUS_LOGON_FAILURE` | Passwort falsch, oder `.env` geändert ohne `--force-recreate`. Siehe *Betrieb*. |
| App kann Dateien nicht löschen | UID weicht ab. `docker compose exec hotfolder-app id` gegen `SMB_UID` prüfen. |
| `Anonymous login successful` beim Test | Kein Problem — das ist nur die Session-Phase. Der anschließende Zugriff scheitert mit `tree connect failed`. |
| Client verbindet gar nicht | Sehr alte Clients (Windows XP/7 ohne Update, manche Multifunktionsgeräte) können kein SMB3. `server min protocol` abzusenken würde SMB1 wieder öffnen — solche Geräte gehören hinter ein separates Gateway. |
| Verdacht auf Verschlüsselung | `SMB_ENCRYPT=off` setzen, Container neu erzeugen. Klappt es dann, beherrscht der Client kein SMB3-Encryption. |
