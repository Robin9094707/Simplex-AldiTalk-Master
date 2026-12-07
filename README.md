# Simplex ALDI TALK Master

Unabhängige native iPhone-App ab iOS 26. Kein eigener Server, keine Registrierung bei Simplex, kein Tracking. Nicht mit ALDI TALK verbunden. Die App ändert keinen Tarif und lädt kein Guthaben auf.

## Version 1.1.0 – Nachfüllen im Hintergrund

- **Ein Tipp vom Home-Bildschirm:** Widget „Datenvolumen“ (klein, mittel, Sperrbildschirm) mit Knopf **Nachfüllen**, Steuerelement **Nachfüllen** für das Kontrollzentrum und die Kurzbefehle **Datenvolumen nachfüllen** (1 GB oder bis 3 GB) und **Datenvolumen prüfen**. Die App wird dabei nicht geöffnet: iOS startet sie im Hintergrund, sie nutzt dieselbe WebKit-Sitzung und meldet das Ergebnis im Widget und als Mitteilung.
- **Automatisch nachfüllen (opt-in):** Bucht 1 GB gratis, sobald weniger als 1 GB übrig ist. iOS entscheidet, wann die App Hintergrundzeit bekommt; es gibt keinen festen Takt.
- **Sicherheitsregeln bleiben:** Gebucht wird nur über den offiziellen Knopf, wenn ALDI TALK das GB ausdrücklich gratis anbietet. Ein Klick erfolgt nur, wenn noch genug Zeit bleibt, um die Bestätigung zu sehen (Hintergrundläufe haben etwa 30 Sekunden). Eine unbestätigte Buchung wird beim nächsten Prüfen geklärt; ist das Volumen nach 10 Minuten nicht gestiegen, fällt die Sperre automatisch weg.
- **Neues Design:** Volumen-Ring, Verbindungsstatus, Verlauf, Ziehen zum Aktualisieren, Haptik.

Die IPA enthält jetzt eine Widget-Erweiterung und nutzt die App-Gruppe `group.eu.simplex.alditalkmaster`, damit Widget und App den Datenstand teilen. Gibt dein Signier-Werkzeug die App-Gruppe nicht frei, funktioniert das Nachfüllen trotzdem; das Widget zeigt dann nur keinen Datenstand an. Die Erweiterung belegt bei kostenlosen Apple-Accounts eine zusätzliche App-ID.

## Version 1.0.4

**Bis 3 GB gratis auffüllen** prüft jeden 1-GB-Schritt erneut. Erst wenn die vorige Buchung durch den neuen Datenstand bestätigt wurde, kann die App die nächste auslösen. Sie überschreitet das gewählte Restvolumen-Limit nicht. Laut ALDI TALK gilt normalerweise weniger als 1 GB; ein bloß aktiver Knopf ohne ausdrückliches Gratis-Angebot hebt die Schwelle nicht auf. Preise, unklare Ergebnisse und notwendige Verifikationen stoppen den Ablauf.

## Version 1.0.3

Erkennt den offiziellen 1-GB-Knopf bei 0 MB auch dann, wenn der konkrete Gratis-Hinweis im geschlossenen Dialog „Unendlich nachbuchen“ steht. Der Dialog muss zur selben Verbrauchsübersicht gehören. Tarif, Schwelle und Preis müssen weiter passen; mehrdeutige oder kostenpflichtige Angebote werden nicht verwendet.

## Version 1.0.2

Erkennt die sichtbaren Beschriftungen der Datenkacheln und das Abmelden-Menü auch in den verschachtelten Web-Komponenten des Kundenportals. Der Fix wurde anhand der tatsächlich angemeldeten Portalübersicht überprüft. Es wurden keine Sitzungsschlüssel ausgelesen.

## Verwendung

1. Im WLAN **Konto** antippen. Auf der offiziellen ALDI-TALK-Seite anmelden, bei Bedarf **Angemeldet bleiben** auswählen. Nach bestätigter Anmeldung schließt sich das Fenster automatisch. Prüfen und Nachbuchen verwenden dieselbe WebKit-Ansicht und Sitzung. WebKit speichert die Sitzungsdaten nach den Regeln von ALDI TALK lokal auf dem iPhone; ALDI TALK kann die Sitzung jederzeit beenden.
2. **Jetzt nachfüllen** antippen. Die App prüft die bekannte 25-GB-Inland-Kachel (Tarif S), sichtbares Inland/EU-Zusatzvolumen, die Ein-Gigabyte-Grenze und den ausdrücklichen Gratis-Hinweis. Sie verwendet nur den offiziellen 1-GB-Knopf. Es gibt keinen automatischen Wiederholungsversuch bei einem unklaren Ergebnis.
3. Widget „Datenvolumen“ auf den Home-Bildschirm legen oder **Nachfüllen** im Kontrollzentrum hinzufügen. In **Kurzbefehle → Apps → Simplex ALDI TALK** gibt es **Datenvolumen nachfüllen** und **Datenvolumen prüfen**. Alle laufen im Hintergrund, ohne die App zu öffnen.

Der Datensparmodus blockiert Bilder, Medien und Webfonts bei neuen Portalaufrufen. Das spart Daten gegenüber der vollständigen Webansicht, ist aber keine Garantie bei Drosselung. Die Verbindung zu ALDI TALK und eine gültige Sitzung bleiben erforderlich. Kein öffentlich dokumentierter direkter Buchungs-Endpunkt wurde verifiziert; das Projekt imitiert keine privaten API-Aufrufe und exportiert kein Sitzungstoken. Kein garantierter Takt: iOS bestimmt selbst, wann Hintergrundaufgaben ausgeführt werden. Unbeaufsichtigt im Hintergrund bucht die App nur, wenn du „Automatisch nachfüllen“ einschaltest.

## Datenschutz

Nur das Restvolumen, sein Prüfzeitpunkt, das letzte Ergebnis, ein kurzer Nachfüll-Verlauf und ein Sperrvermerk für unbestätigte Buchungen werden lokal gespeichert (Restvolumen und Status zusätzlich in der App-Gruppe für das Widget). Benutzername, Passwort, SMS-Code und Sitzungscookies werden nicht in Swift ausgelesen, nicht geloggt und nicht übertragen. Die App beschränkt die Portalnavigation auf die offiziellen HTTPS-Hosts und zeigt keine Kontodaten im Repository. Unter **Hilfe → Lokale Sitzung löschen** kannst du Browserdaten und die letzte Anzeige löschen. Ein unbestätigter Buchungsstatus bleibt dabei bis zur manuellen Prüfung gesperrt.

## Build und Installation

- GitHub Actions **iPhone Build** erzeugt ein nur ad-hoc signiertes Geräte-IPA (mit eingebetteter App-Gruppe) und veröffentlicht es als **GitHub-Release** sowie als Artefakt. Vor der Installation muss es mit deiner eigenen Signatur eingerichtet werden; der Build ist kein App-Store-Release.
- Lokal auf dem Mac: Xcode 26 oder neuer und XcodeGen installieren, im Repo `xcodegen generate` ausführen und das Projekt öffnen. Für ein Gerät in Xcode dein eigenes Team und gegebenenfalls eine eigene Bundle-ID wählen.
- Vor der ersten echten Buchung Konto und Anzeige mit **Prüfen** testen. Die Testdaten basieren auf einer nachgebauten Portaloberfläche und enthalten kein echtes Konto.

Quellen: [ALDI TALK Tarif S](https://www.alditalk.de/tarif-s) · [Apple zu Hintergrundaufgaben](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app) · [Apples WebKit-Datenspeicher](https://developer.apple.com/documentation/webkit/wkwebsitedatastore)
