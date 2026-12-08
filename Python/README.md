# Simplex ALDI TALK – Python-Script

Ein einzelnes Script, das die Logik der iPhone-App nachbildet – für macOS, Windows oder einen Linux-VPS. Es meldet sich selbst im offiziellen ALDI-TALK-Kundenportal an, prüft das Restvolumen (standardmäßig einmal pro Minute) und bucht das kostenlose 1 GB nach, sobald weniger als 1 GB übrig ist.

## Start

Voraussetzung: Python 3.8 oder neuer.

```bash
python3 simplex_alditalk.py
```

Windows: `py simplex_alditalk.py` oder Doppelklick auf die Datei.

Beim ersten Start:

1. Das Script legt `alditalk_config.ini` neben sich an und fragt – im Terminal – nach Rufnummer/Benutzername und Passwort. Du kannst die Datei auch selbst ausfüllen.
2. Fehlt Playwright, installiert es das Script per `pip`. Chromium wird ebenfalls einmalig heruntergeladen. Auf einem Linux-VPS als root werden die nötigen Systembibliotheken mit installiert (`--with-deps`).
3. Danach läuft es dauerhaft. Beenden mit Strg+C.

## Konfiguration (`alditalk_config.ini`)

| Einstellung | Standard | Bedeutung |
|---|---|---|
| `benutzername`, `passwort` | – | Deine ALDI-TALK-Zugangsdaten (oder Umgebungsvariablen `ALDITALK_BENUTZERNAME` / `ALDITALK_PASSWORT`) |
| `angemeldet_bleiben` | ja | „Angemeldet bleiben“ anhaken |
| `intervall_sekunden` | 60 | Prüfintervall, z. B. `10` für alle 10 Sekunden (Minimum 5) |
| `automatisch_nachbuchen` | ja | `nein` = nur prüfen und protokollieren |
| `bis_3gb_auffuellen` | nein | Wie „Bis 3 GB gratis auffüllen“ in der App |
| `sperre_aufheben_nach_minuten` | 30 | Nach einer unbestätigten Buchung so lange nicht erneut buchen (0 = nie automatisch) |
| `sichtbar` | nein | Browserfenster anzeigen, z. B. um eine SMS-/Captcha-Prüfung selbst abzuschließen |
| `datensparmodus` | ja | Bilder, Videos und Schriften nicht laden |
| `logdatei` | alditalk.log | Protokoll neben dem Script, leer = keins |
| `stand_alle_minuten` | 10 | Restvolumen auch ohne Änderung regelmäßig protokollieren |

## Sicherheit wie in der App

- Dieselbe Portal-Erkennung wie die App (`App/Resources/PortalProbe.js`, unverändert eingebettet): nur die 25-GB-Inland-Kachel, nur der offizielle 1-GB-Knopf, nur mit ausdrücklichem Gratis-Hinweis. Preise oder mehrdeutige Angebote → keine Buchung.
- Höchstens ein offener Klick. Eine Buchung gilt erst als erledigt, wenn das Portal einen um mindestens 768 MB höheren Stand zeigt. Bis dahin wird nicht erneut gebucht.
- SMS-Codes und Captchas werden nie selbst gelöst. Im Terminal fragt das Script nach dem Code; mit `sichtbar = ja` kannst du die Prüfung im Browserfenster abschließen. Sonst wartet es 15 Minuten bis zum nächsten Versuch.
- Schlägt die Anmeldung fehl, versucht das Script es erst nach einer Änderung der Konfiguration oder einem Neustart erneut. Das schützt vor einer Kontosperre.
- Das Passwort steht im Klartext in `alditalk_config.ini` (auf macOS/Linux nur für dich lesbar). Die Sitzung liegt im Ordner `alditalk_browserprofil`. Beides nicht weitergeben.

## Dauerbetrieb auf einem VPS (Beispiel systemd)

```ini
# /etc/systemd/system/alditalk.service
[Unit]
Description=Simplex ALDI TALK
After=network-online.target

[Service]
WorkingDirectory=/opt/alditalk
ExecStart=/usr/bin/python3 /opt/alditalk/simplex_alditalk.py
Restart=always
RestartSec=30

[Install]
WantedBy=multi-user.target
```

Vorher einmal im Terminal starten, damit Playwright, Chromium und die Konfiguration eingerichtet sind.

Nicht mit ALDI TALK verbunden. Das Script ändert keinen Tarif und lädt kein Guthaben auf.
