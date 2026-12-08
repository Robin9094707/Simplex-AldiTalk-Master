# Simplex ALDI TALK Master

Unabhängige native iPhone-App ab iOS 26. Kein eigener Server, keine Registrierung bei Simplex, kein Tracking. Nicht mit ALDI TALK verbunden. Die App ändert keinen Tarif und lädt kein Guthaben auf.

## Python-Script für Mac, Windows und VPS

Im Ordner [`Python/`](Python/README.md) liegt `simplex_alditalk.py`: ein einzelnes Script mit derselben Portal-Erkennung wie die App. Es meldet sich mit den Daten aus `alditalk_config.ini` selbst an, prüft standardmäßig jede Minute (einstellbar, z. B. alle 10 Sekunden) und bucht das Gratis-GB nach, wenn weniger als 1 GB übrig ist. Die App selbst bleibt unverändert.

## Version 1.0.4

**Bis 3 GB gratis auffüllen** prüft jeden 1-GB-Schritt erneut. Erst wenn die vorige Buchung durch den neuen Datenstand bestätigt wurde, kann die App die nächste auslösen. Sie überschreitet das gewählte Restvolumen-Limit nicht. Laut ALDI TALK gilt normalerweise weniger als 1 GB; ein bloß aktiver Knopf ohne ausdrückliches Gratis-Angebot hebt die Schwelle nicht auf. Preise, unklare Ergebnisse und notwendige Verifikationen stoppen den Ablauf.

## Version 1.0.3

Erkennt den offiziellen 1-GB-Knopf bei 0 MB auch dann, wenn der konkrete Gratis-Hinweis im geschlossenen Dialog „Unendlich nachbuchen“ steht. Der Dialog muss zur selben Verbrauchsübersicht gehören. Tarif, Schwelle und Preis müssen weiter passen; mehrdeutige oder kostenpflichtige Angebote werden nicht verwendet.

## Version 1.0.2

Erkennt die sichtbaren Beschriftungen der Datenkacheln und das Abmelden-Menü auch in den verschachtelten Web-Komponenten des Kundenportals. Der Fix wurde anhand der tatsächlich angemeldeten Portalübersicht überprüft. Es wurden keine Sitzungsschlüssel ausgelesen.

## Verwendung

1. Im WLAN **Konto öffnen**. Auf der offiziellen ALDI-TALK-Seite anmelden, bei Bedarf **Angemeldet bleiben** auswählen. Nach bestätigter Anmeldung schließt sich das Fenster automatisch. Prüfen und Nachbuchen verwenden dieselbe WebKit-Ansicht und Sitzung. WebKit speichert die Sitzungsdaten nach den Regeln von ALDI TALK lokal auf dem iPhone; ALDI TALK kann die Sitzung jederzeit beenden.
2. **1 GB gratis nachbuchen** starten und bestätigen. Die App prüft die bekannte 25-GB-Inland-Kachel (Tarif S), sichtbares Inland/EU-Zusatzvolumen, die Ein-Gigabyte-Grenze und den ausdrücklichen Gratis-Hinweis. Sie verwendet nur den offiziellen 1-GB-Knopf. Es gibt keinen automatischen Wiederholungsversuch bei einem unklaren Ergebnis.
3. In **Kurzbefehle → Apps → Simplex ALDI TALK** gibt es **Datenvolumen prüfen** und **Gratis-Nachbuchung öffnen**. Die App geht in den Vordergrund. Die Nachbuchung bleibt bestätigungspflichtig.

Der Datensparmodus blockiert Bilder, Medien und Webfonts bei neuen Portalaufrufen. Das spart Daten gegenüber der vollständigen Webansicht, ist aber keine Garantie bei Drosselung. Die Verbindung zu ALDI TALK und eine gültige Sitzung bleiben erforderlich. Kein öffentlich dokumentierter direkter Buchungs-Endpunkt wurde verifiziert; das Projekt imitiert keine privaten API-Aufrufe und exportiert kein Sitzungstoken. Kein garantierter Fünf-Minuten-Takt: iOS bestimmt selbst, wann Hintergrundaufgaben ausgeführt werden. Diese App bucht nicht unbeaufsichtigt im Hintergrund.

## Datenschutz

Nur das Restvolumen, sein Prüfzeitpunkt und ein Sperrvermerk für unbestätigte Buchungen werden in den App-Einstellungen gespeichert. Benutzername, Passwort, SMS-Code und Sitzungscookies werden nicht in Swift ausgelesen, nicht geloggt und nicht übertragen. Die App beschränkt die Portalnavigation auf die offiziellen HTTPS-Hosts und zeigt keine Kontodaten im Repository. Unter **Hilfe → Lokale Sitzung löschen** kannst du Browserdaten und die letzte Anzeige löschen. Ein unbestätigter Buchungsstatus bleibt dabei bis zur manuellen Prüfung gesperrt.

## Build und Installation

- GitHub Actions **iPhone Build** erzeugt ein **unsigniertes Geräte-IPA** als Artefakt. Vor der Installation muss es mit deiner eigenen Signatur eingerichtet werden; der Build ist kein App-Store-Release.
- Lokal auf dem Mac: Xcode 26 oder neuer und XcodeGen installieren, im Repo `xcodegen generate` ausführen und das Projekt öffnen. Für ein Gerät in Xcode dein eigenes Team und gegebenenfalls eine eigene Bundle-ID wählen.
- Vor der ersten echten Buchung Konto und Anzeige mit **Prüfen** testen. Die Testdaten basieren auf einer nachgebauten Portaloberfläche und enthalten kein echtes Konto.

Quellen: [ALDI TALK Tarif S](https://www.alditalk.de/tarif-s) · [Apple zu Hintergrundaufgaben](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app) · [Apples WebKit-Datenspeicher](https://developer.apple.com/documentation/webkit/wkwebsitedatastore)
