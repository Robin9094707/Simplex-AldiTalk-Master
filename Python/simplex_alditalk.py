#!/usr/bin/env python3
"""Simplex ALDI TALK – Python-Version der iPhone-App.

Einfach starten, ohne Parameter (macOS, Windows, Linux/VPS):

    python3 simplex_alditalk.py      (Windows: py simplex_alditalk.py)

Beim ersten Start wird neben dem Script die Datei ``alditalk_config.ini``
angelegt. Dort trägst du deine ALDI-TALK-Zugangsdaten und Einstellungen ein.
Danach meldet sich das Script selbst im offiziellen Kundenportal an, prüft
standardmäßig einmal pro Minute das Restvolumen und bucht das kostenlose
1-GB-Paket nach, sobald weniger als 1 GB übrig ist und ALDI TALK es anbietet.

Die Erkennung im Portal ist dieselbe wie in der App (PortalProbe.js): nur der
offizielle 1-GB-Knopf der 25-GB-Inland-Kachel, nur mit ausdrücklichem
Gratis-Hinweis, keine Preise, keine SMS-Codes ohne dich. Jede Buchung muss
durch einen höheren Datenstand bestätigt werden, bevor erneut gebucht wird.

Nicht mit ALDI TALK verbunden. Ändert keinen Tarif und lädt kein Guthaben auf.
"""

from __future__ import annotations

import configparser
import getpass
import json
import logging
import logging.handlers
import os
import platform
import re
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit

VERSION = "1.0.4-py"
APP_DIR = Path(__file__).resolve().parent
CONFIG_FILE = APP_DIR / "alditalk_config.ini"
STATE_FILE = APP_DIR / "alditalk_status.json"
PROFILE_DIR = APP_DIR / "alditalk_browserprofil"

START = "https://www.alditalk-kundenportal.de/portal/auth/uebersicht/"
PORTAL_HOSTS = {"www.alditalk-kundenportal.de", "alditalk-kundenportal.de"}
LOGIN_HOST = "login.alditalk-kundenbetreuung.de"
FILL_CEILING_MB = 3072
MIN_INTERVAL = 5

log = logging.getLogger("simplex")

CONFIG_TEMPLATE = """\
# Simplex ALDI TALK – Konfiguration
# Zeilen, die mit # beginnen, sind Kommentare. Nach Änderungen das Script neu starten.
# Diese Datei enthält dein Passwort im Klartext: nicht weitergeben.
# Alternativ: Umgebungsvariablen ALDITALK_BENUTZERNAME und ALDITALK_PASSWORT.

[konto]
# Rufnummer bzw. Benutzername, genau wie auf der ALDI-TALK-Anmeldeseite
benutzername = {user}
passwort = {password}
# „Angemeldet bleiben“ auf der Anmeldeseite anhaken (ja/nein)
angemeldet_bleiben = ja

[pruefung]
# Wie oft das Restvolumen geprüft wird, in Sekunden (Standard 60, z. B. 10 für alle 10 Sekunden)
intervall_sekunden = 60
# Automatisch das kostenlose 1 GB nachbuchen, wenn weniger als 1 GB übrig ist (ja/nein)
# nein = nur prüfen und protokollieren
automatisch_nachbuchen = ja
# Wie „Bis 3 GB gratis auffüllen“ in der App: weitere GB nur bei ausdrücklichem
# Gratis-Angebot, jeden Schritt einzeln bestätigt, nie über 3 GB (ja/nein)
bis_3gb_auffuellen = nein
# Wurde eine Buchung nicht durch einen höheren Datenstand bestätigt, bucht das Script
# nicht erneut. Nach so vielen Minuten ohne Bestätigung wird diese Sperre aufgehoben.
# 0 = nie automatisch (dann alditalk_status.json löschen, nachdem du im Portal geprüft hast)
sperre_aufheben_nach_minuten = 30

[browser]
# ja = Browserfenster anzeigen (z. B. um einen SMS-Code oder eine Prüfung selbst einzugeben)
# Auf einem VPS ohne Bildschirm: nein
sichtbar = nein
# Bilder, Videos und Schriften nicht laden (spart Daten)
datensparmodus = ja

[protokoll]
# Logdatei neben dem Script; leer lassen für keine Datei
logdatei = alditalk.log
# Restvolumen auch ohne Änderung alle so vielen Minuten ins Protokoll schreiben (0 = nur bei Änderung)
stand_alle_minuten = 10
"""

# Identisch mit App/Resources/PortalProbe.js (Tests/test_python_script.py prüft das).
PROBE_JS = r"""
// Runs in an isolated WebKit world, only on the provider's overview.
// Reads the rendered page; never reads storage, credentials, or request internals.
const run = (book, authOnly = false, ceilingMB = 0) => {
  const trusted = location.protocol === "https:" && (!location.port || location.port === "443");
  const portal = trusted && ["www.alditalk-kundenportal.de","alditalk-kundenportal.de"].includes(location.hostname);
  const signin = trusted && location.hostname === "login.alditalk-kundenbetreuung.de";
  const overview = portal && /^\/portal\/auth\/uebersicht\/?$/.test(location.pathname);
  const authPage = portal && /^\/logged-in-home-page\/?$/.test(location.pathname);
  const out = (kind, extra={}) => JSON.stringify({kind,...extra});
  if (!portal && !signin) return out("wrongPage");
  if (book && (!overview || authOnly)) return out("wrongPage");
  if (!document.body) return out("loading");
  const clean = s => (s || "").replace(/\s+/g," ").trim();
  const walk = (root) => {
    const list = [], visited = new Set();
    const go = n => {
      if (!n || visited.has(n)) return;
      visited.add(n);
      if (n.nodeType === 1) list.push(n);
      const children = n.localName === "slot" && n.assignedElements({flatten:true}).length
        ? n.assignedElements({flatten:true}) : (n.shadowRoot || n).children || [];
      for (const child of children) go(child);
    };
    go(root);
    return list;
  };
  const display = e => {
    const style = getComputedStyle(e);
    // Custom text elements can paint their projected children without a box.
    if (style.visibility !== "visible" || (!e.getClientRects().length && style.display !== "contents")) return false;
    for (let n=e;n;) {
      if (n.hidden || n.inert || n.getAttribute("aria-hidden") === "true" || getComputedStyle(n).display === "none") return false;
      n=n.assignedSlot || n.parentElement || n.getRootNode()?.host;
    }
    return true;
  };
  const component = e => e.getRootNode()?.host;
  const t = e => {
    const host = component(e);
    // The provider's native button and heading can consist entirely of slots.
    // Only use the label of their own known component, not a surrounding card.
    const projected = ["one-button","one-heading"].includes(host?.localName) ? host.textContent : "";
    const slotText = slot => slot.assignedNodes({flatten:true}).map(n=>n.textContent).join(" ");
    const slotted = e.localName === "slot" ? slotText(e)
      : Array.from(e.querySelectorAll("slot")).map(slotText).join(" ");
    return [e.getAttribute("aria-label"), e.innerText, slotted, e.textContent, projected].map(clean).find(Boolean) || "";
  };
  const all=walk(document.body).filter(display);
  const words = all.filter(e => (e.children.length === 0 || e.localName === "slot") && t(e).length < 330).map(t);
  if (words.some(s=>/SMS[- ]?Code|Bestätigungscode|Sicherheitscode|Verifizierungscode|per SMS gesendet|Verify you are human|Bestätige, dass du (ein Mensch|kein Roboter) bist/i.test(s))) return out("verification");
  if (words.some(s=>/^(?:Zugriff verweigert|Zu viele Anfragen|Service nicht verfügbar|Service unavailable|Access denied|Too many requests)[.!]?$/i.test(s))) return out("blocked");
  // Neither the identity-provider host nor a callback URL is a login result.
  // Wait for a real password form, challenge, or signed-in portal content.
  if (all.some(e=>e.localName === "input" && e.autocomplete === "one-time-code")) return out("verification");
  if (all.some(e=>e.localName === "input" && (e.type === "password" || e.autocomplete === "current-password"))) return out("login");
  const signedIn = () => authOnly && (overview || authPage) && all.some(e =>
    (e.localName === "a" || e.localName === "button" || ["button","link"].includes(e.getAttribute("role"))) &&
    /^(?:Abmelden|Ausloggen|Logout)$/.test(t(e)));
  if (!overview || !words.some(s=>s === "Verbrauchsübersicht")) return out(signedIn() ? "signedIn" : "loading");
  const buttons = list => list.filter(e=>e.localName === "button" || (e.getAttribute("role") === "button" && !e.shadowRoot));
  const groups = all.filter(e=>/^Element \d+ von \d+$/.test(clean(e.getAttribute("aria-label"))));
  const amount = (s) => {
    const m=/^([\d]+(?:[.,][\d]+)?)\s*(MB|GB)$/i.exec(s);
    return m ? Number(m[1].replace(",","."))*(m[2].toUpperCase()==="GB"?1024:1) : NaN;
  };
  // Above the standard threshold a plain "1 GB" action is not consent or
  // free-price evidence. Only a provider action explicitly labeled free qualifies.
  const explicitOffer = s => /^(?:1 GB (?:gratis|kostenlos) nachbuchen|(?:gratis|kostenlos) 1 GB nachbuchen)$/i.test(s);
  const state=[];
  for(const g of groups){
    const elems=walk(g).filter(display), bs=buttons(elems);
    const labels=bs.map(t), leaf=elems.filter(e=>e.children.length===0||e.localName==="slot").map(t);
    const has=(label)=>labels.includes(label)||leaf.includes(label);
    const locale=has("Inland")?"domestic":has("Inland & EU")?"bonus":"other";
    if(locale==="other") continue;
    const heads=elems.filter(e=>/^(h[1-6])$/.test(e.localName)||e.getAttribute("role")==="heading");
    const levels=[...new Set(heads.map(t).filter(s=>Number.isFinite(amount(s))))];
    const totals=[...new Set(leaf.map(s=>/^von ([\d]+(?:[.,][\d]+)?\s*(MB|GB))$/i.exec(s)?.[1]).filter(Boolean))];
    if(levels.length!==1||totals.length!==1) continue;
    const shown=amount(levels[0]);
    const total=amount(totals[0]);
    const progress=elems.find(e=>e.getAttribute("role")==="progressbar");
    const pctText=progress?.getAttribute("aria-label") || "";
    const m=pctText.match(/^([\d.]+)%$/);
    const refined=m ? total*Number(m[1])/100 : shown;
    if(!Number.isFinite(refined)||refined<0||refined>total||Math.abs(shown-refined)>65) continue;
    const atOneWithoutPrecision=!m && shown===1024;
    const controls=bs.filter(e=>t(e)==="1 GB"||clean(e.textContent)==="1 GB"||explicitOffer(t(e)));
    state.push({locale,total,remaining:refined,display:levels[0],controls,atOneWithoutPrecision});
  }
  const main=state.filter(s=>s.locale==="domestic" && s.total===25*1024);
  if(main.length!==1) return out(signedIn() ? "signedIn" : "unsupported");
  const base=main[0];
  const bonusCards=state.filter(s=>s.locale==="bonus");
  const bonus=bonusCards.reduce((n,s)=>n+s.remaining,0);
  const b=base.controls[0], host=b && component(b);
  const enabled=base.controls.length===1 && !b.disabled && b.getAttribute("aria-disabled")!=="true" &&
    !(host?.localName === "one-button" && (host.hasAttribute("disabled") || host.getAttribute("aria-disabled")==="true"));
  const freeTerms = /Sobald du weniger als 1 GB übrig hast, kannst du kostenlos ein weiteres GB nachbuchen\./i;
  const paid = text => /(?:^|[^\d])(?:[1-9]\d*(?:[.,]\d{1,2})?|0[.,](?!00)\d{1,2})\s*(?:€|EUR)|kostenpflichtig|gegen Aufpreis/i.test(text);
  const ancestor = (e, test) => {
    for(let n=e;n;n=n.assignedSlot || n.parentElement || n.getRootNode()?.host) if(test(n)) return n;
  };
  const meter=b && ancestor(b,n=>n.localName==="one-usage-meter");
  const actionPanel = () => {
    // Match the known consumption panel and its sole visible purchase control.
    if (!meter || host?.localName!=="one-button" || host.getAttribute("slot")!=="action" ||
        host.getAttribute("variant")!=="solid" || meter.getAttribute("variant")!=="gauge") return false;
    const panel=ancestor(meter,n=>n.localName==="one-panel");
    if (!panel) return false;
    const actions=Array.from(panel.querySelectorAll('one-usage-meter one-button[slot="action"]')).filter(display);
    if (actions.length!==1 || actions[0]!==host) return false;
    if (!Array.from(panel.querySelectorAll("one-heading")).some(e=>display(e)&&t(e)==="Verbrauchsübersicht")) return false;
    return panel;
  };
  const boundFreeDialog = panel => {
    // At 0 GB, the portal leaves the official price notice in a closed dialog.
    const dialogs=Array.from(panel.querySelectorAll("one-modal")).filter(modal=>{
      if (ancestor(modal,n=>n.localName==="one-panel")!==panel) return false;
      const dialog=modal.shadowRoot?.querySelector('[role="dialog"][aria-labelledby]');
      if(!dialog) return false;
      const title=modal.shadowRoot.getElementById(dialog.getAttribute("aria-labelledby"));
      const sameOffer=clean(title?.textContent)==="Unendlich nachbuchen";
      const terms=clean(modal.textContent);
      return sameOffer&&freeTerms.test(terms)&&/ohne weitere Kosten/i.test(terms)&&!paid(terms);
    });
    return dialogs.length===1;
  };
  const localPaid = paid(clean(host?.textContent)) || paid(clean(meter?.textContent));
  // Text gathered from a generic slot may include siblings in a closed,
  // unrelated dialog. In the actual portal require the panel-bound proof.
  const visibleFree=all.some(e=>e.localName!=="slot" && e.children.length===0 &&
    !ancestor(e,n=>n.localName==="one-modal") && freeTerms.test(t(e)) && !paid(t(e)));
  const panel=meter && actionPanel();
  const standardFree=!localPaid && (meter ? !!panel && boundFreeDialog(panel) : visibleFree);
  const explicitFree=!localPaid && !!panel && explicitOffer(t(b));
  const free=standardFree||explicitFree;
  const totalMB=base.remaining+bonus;
  const enoughHeadroom=ceilingMB===0 || (ceilingMB===3072 && totalMB+1024<=ceilingMB);
  const eligible=enabled&&enoughHeadroom&&
    (explicitFree||(standardFree&&!base.atOneWithoutPrecision&&totalMB<1024));
  const data={label:base.display,primaryMB:base.remaining,bonusMB:bonus,totalMB,
    buttonDetected:base.controls.length===1,eligible,free};
  if(!book || authOnly) return out("ready",data);
  // Only after a native foreground confirmation and a second atomic UI check.
  if(!data.eligible) return out("notEligible",data);
  b.click();
  return out("clicked",data);
};
"""


# --------------------------------------------------------------------------
# Einrichtung: Playwright + Chromium automatisch installieren
# --------------------------------------------------------------------------

def pause_before_exit() -> None:
    """Beim Doppelklick unter Windows bleibt das Fenster offen."""
    if platform.system() == "Windows" and sys.stdin and sys.stdin.isatty():
        try:
            input("\nEnter drücken zum Beenden …")
        except (EOFError, KeyboardInterrupt):
            pass


def fatal(msg: str) -> "None":
    print("\nFEHLER: " + msg, file=sys.stderr)
    pause_before_exit()
    sys.exit(1)


def ensure_playwright():
    try:
        import playwright.sync_api as api  # noqa: F401
        return api
    except ImportError:
        pass
    print("Playwright fehlt – wird einmalig installiert (pip install playwright) …")
    cmd = [sys.executable, "-m", "pip", "install", "--upgrade", "playwright"]
    if subprocess.call(cmd) != 0:
        fatal("Playwright konnte nicht installiert werden.\n"
              "Bitte manuell ausführen (ggf. in einer virtuellen Umgebung):\n"
              f"  {sys.executable} -m pip install playwright\n"
              "Linux mit „externally-managed-environment“:\n"
              "  python3 -m venv venv && venv/bin/pip install playwright && venv/bin/python simplex_alditalk.py")
    import importlib
    importlib.invalidate_caches()
    import playwright.sync_api as api
    return api


def install_chromium() -> None:
    print("Chromium für Playwright wird einmalig heruntergeladen …")
    cmd = [sys.executable, "-m", "playwright", "install"]
    if platform.system() == "Linux" and hasattr(os, "geteuid") and os.geteuid() == 0:
        cmd.append("--with-deps")  # Systembibliotheken auf einem frischen VPS
    cmd.append("chromium")
    if subprocess.call(cmd) != 0:
        fatal("Chromium konnte nicht installiert werden. Manuell:\n"
              f"  {sys.executable} -m playwright install chromium\n"
              "Auf Linux als root zusätzlich: --with-deps")


# --------------------------------------------------------------------------
# Konfiguration und Status
# --------------------------------------------------------------------------

class Config:
    def __init__(self, path: Path):
        self.path = path
        cp = configparser.ConfigParser(interpolation=None, inline_comment_prefixes=None)
        with open(path, encoding="utf-8") as f:
            cp.read_file(f)
        self.mtime = path.stat().st_mtime

        def get(section, key, default=""):
            return cp.get(section, key, fallback=default).strip()

        def flag(section, key, default):
            raw = get(section, key, "ja" if default else "nein").lower()
            if raw in ("ja", "j", "yes", "y", "true", "1", "an", "on"):
                return True
            if raw in ("nein", "n", "no", "false", "0", "aus", "off"):
                return False
            raise ValueError(f"[{section}] {key} = {raw!r}: bitte ja oder nein")

        def number(section, key, default):
            raw = get(section, key, str(default))
            try:
                return float(raw.replace(",", "."))
            except ValueError:
                raise ValueError(f"[{section}] {key} = {raw!r}: bitte eine Zahl") from None

        self.user = os.environ.get("ALDITALK_BENUTZERNAME") or get("konto", "benutzername")
        self.password = os.environ.get("ALDITALK_PASSWORT") or cp.get("konto", "passwort", fallback="").strip()
        self.remember = flag("konto", "angemeldet_bleiben", True)
        self.interval = max(MIN_INTERVAL, number("pruefung", "intervall_sekunden", 60))
        self.auto_book = flag("pruefung", "automatisch_nachbuchen", True)
        self.fill_to_three = flag("pruefung", "bis_3gb_auffuellen", False)
        self.lock_minutes = max(0.0, number("pruefung", "sperre_aufheben_nach_minuten", 30))
        self.visible = flag("browser", "sichtbar", False)
        self.data_saver = flag("browser", "datensparmodus", True)
        self.logfile = get("protokoll", "logdatei", "alditalk.log")
        self.heartbeat = max(0.0, number("protokoll", "stand_alle_minuten", 10))


def create_config() -> None:
    user = password = ""
    print(f"Keine Konfiguration gefunden. Lege {CONFIG_FILE.name} an …")
    if sys.stdin and sys.stdin.isatty():
        print("Du kannst die Zugangsdaten jetzt eingeben (oder leer lassen und die Datei später bearbeiten).")
        try:
            user = input("ALDI TALK Rufnummer/Benutzername: ").strip()
            if user:
                password = getpass.getpass("ALDI TALK Passwort (Eingabe unsichtbar): ").strip()
        except (EOFError, KeyboardInterrupt):
            user = password = ""
    CONFIG_FILE.write_text(CONFIG_TEMPLATE.format(user=user, password=password), encoding="utf-8")
    try:
        os.chmod(CONFIG_FILE, 0o600)
    except OSError:
        pass
    if not (user and password):
        print(f"\nBitte trage deine Daten in {CONFIG_FILE} ein und starte das Script erneut.")
        pause_before_exit()
        sys.exit(0)


class State:
    """Merkt sich eine Buchung, deren Ergebnis noch nicht bestätigt wurde."""

    def __init__(self, path: Path):
        self.path = path
        self.data = {}
        if path.exists():
            try:
                self.data = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                self.data = {}

    def save(self) -> None:
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.data, indent=2, ensure_ascii=False), encoding="utf-8")
        os.replace(tmp, self.path)

    @property
    def pending(self) -> bool:
        return bool(self.data.get("unbestaetigt"))

    def set_pending(self, base_mb: float) -> None:
        self.data["unbestaetigt"] = {"basis_mb": base_mb, "seit": time.time()}
        self.save()

    def clear_pending(self) -> None:
        if self.data.pop("unbestaetigt", None) is not None:
            self.save()

    def record(self, st: dict) -> None:
        self.data["letzter_stand"] = {
            "anzeige": st.get("label"), "inland_mb": st.get("primaryMB"),
            "gesamt_mb": st.get("totalMB"), "zeit": datetime.now().isoformat(timespec="seconds"),
        }
        self.save()


# --------------------------------------------------------------------------
# Hilfsfunktionen
# --------------------------------------------------------------------------

def volume_label(mb) -> str:
    if mb is None:
        return "?"
    if mb < 1024:
        return f"{round(mb)} MB"
    return f"{mb / 1024:.2f}".rstrip("0").rstrip(".").replace(".", ",") + " GB"


def host_of(url: str) -> str:
    try:
        parts = urlsplit(url)
    except ValueError:
        return ""
    if parts.scheme != "https" or parts.username or parts.password or parts.port not in (None, 443):
        return ""
    return parts.hostname or ""


def known(url: str) -> bool:
    h = host_of(url)
    return h in PORTAL_HOSTS or h == LOGIN_HOST


def is_overview(url: str) -> bool:
    return host_of(url) in PORTAL_HOSTS and urlsplit(url).path.strip("/") == "portal/auth/uebersicht"


def describe(st: dict) -> str:
    """Gleiche Meldungen wie PortalEngine.apply() in der App."""
    if st.get("eligible"):
        return "Das Portal bietet ein kostenloses GB an."
    if (st.get("primaryMB") or 0) + (st.get("bonusMB") or 0) >= 1024:
        return "Mindestens 1 GB vorhanden. Kein Gratis-GB nötig."
    if st.get("buttonDetected") and not st.get("free"):
        return "1-GB-Knopf erkannt, aber kein sicherer Gratis-Hinweis. Es wird nichts gebucht."
    if st.get("buttonDetected"):
        return "Der Gratis-Knopf ist gerade nicht freigegeben. Es wird nichts gebucht."
    return "Kein eindeutiger 1-GB-Knopf in der Inland-Kachel. Es wird nichts gebucht."


USER_SELECTORS = [
    'input[autocomplete="username"]', 'input[name="callback_0"]', 'input#idToken1',
    'input[type="email"]', 'input[type="tel"]', 'input[type="text"]', 'input:not([type])',
]
SUBMIT_NAMES = re.compile(r"^\s*(Anmelden|Einloggen|Login|Log in|Weiter|Fortfahren|Bestätigen|Absenden|Next|Submit)\s*$", re.I)
CONSENT_REJECT = re.compile(r"^\s*(Alle ablehnen|Ablehnen|Verweigern|Nur (notwendige|erforderliche|essenzielle).*)\s*$", re.I)
CONSENT_ACCEPT = re.compile(r"^\s*(Alle akzeptieren|Akzeptieren|Zustimmen|Alle zulassen|Einverstanden)\s*$", re.I)


# --------------------------------------------------------------------------
# Portal
# --------------------------------------------------------------------------

class Portal:
    def __init__(self, api, cfg: Config, state: State):
        self.api = api
        self.cfg = cfg
        self.state = state
        self.pw = None
        self.ctx = None
        self.page = None
        self.http_error = None
        self.login_failed_mtime = None
        self.last_reason = None
        self.last_volume = None
        self.last_volume_log = 0.0
        self.pending_logged = False

    # ---- Browser ----------------------------------------------------------

    def start(self) -> None:
        self.pw = self.api.sync_playwright().start()
        PROFILE_DIR.mkdir(exist_ok=True)
        opts = dict(
            user_data_dir=str(PROFILE_DIR), headless=not self.cfg.visible,
            locale="de-DE", timezone_id="Europe/Berlin",
            viewport={"width": 430, "height": 932},
        )
        try:
            self.ctx = self.pw.chromium.launch_persistent_context(**opts)
        except self.api.Error as e:
            text = str(e)
            if "Executable doesn't exist" in text or "playwright install" in text:
                install_chromium()
                self.ctx = self.pw.chromium.launch_persistent_context(**opts)
            elif "ProcessSingleton" in text or "already in use" in text or "SingletonLock" in text:
                fatal(f"Das Browserprofil {PROFILE_DIR.name} wird bereits benutzt – läuft das Script schon?")
            else:
                raise
        page = self.ctx.pages[0] if self.ctx.pages else self.ctx.new_page()
        ua = page.evaluate("navigator.userAgent")
        if "HeadlessChrome" in ua:
            # Wie ein normaler Chrome auftreten, damit das Portal die Seite ausliefert.
            self.ctx.close()
            opts["user_agent"] = ua.replace("HeadlessChrome", "Chrome")
            self.ctx = self.pw.chromium.launch_persistent_context(**opts)
        self.ctx.set_default_timeout(15000)
        self.new_page()

    def new_page(self) -> None:
        for p in list(self.ctx.pages):
            try:
                p.close()
            except self.api.Error:
                pass
        self.page = self.ctx.new_page()
        self.page.on("response", self._on_response)
        if self.cfg.data_saver:
            try:
                cdp = self.ctx.new_cdp_session(self.page)
                cdp.send("Network.enable")
                cdp.send("Network.setBlockedURLs", {"urls": [
                    f"*.{ext}*" for ext in ("png", "jpg", "jpeg", "gif", "webp", "avif", "ico",
                                            "mp4", "webm", "mp3", "woff", "woff2", "ttf", "otf")]})
            except self.api.Error:
                pass

    def _on_response(self, response) -> None:
        try:
            if response.request.is_navigation_request() and response.frame == self.page.main_frame \
                    and response.status >= 400 and known(response.url):
                self.http_error = response.status
        except self.api.Error:
            pass

    def stop(self) -> None:
        for closer in (lambda: self.ctx and self.ctx.close(), lambda: self.pw and self.pw.stop()):
            try:
                closer()
            except Exception:
                pass

    def restart(self) -> None:
        log.warning("Browser wird neu gestartet …")
        self.stop()
        self.start()

    def wait(self, ms: int) -> None:
        try:
            self.page.wait_for_timeout(ms)
        except self.api.Error:
            time.sleep(ms / 1000)

    # ---- Probe ------------------------------------------------------------

    def probe(self, book=False, auth=False, ceiling=0) -> dict:
        url = self.page.url
        if not known(url) or (book and not is_overview(url)):
            return {"kind": "wrongPage"}
        try:
            raw = self.page.evaluate(
                "([b, a, c]) => {" + PROBE_JS + "\nreturn run(b, a, c);}", [book, auth, ceiling])
        except self.api.Error:
            return {"kind": "loading"}  # Seite navigiert gerade
        try:
            return json.loads(raw)
        except (TypeError, ValueError):
            return {"kind": "unsupported"}

    def dismiss_consent(self) -> None:
        for pattern in (CONSENT_REJECT, CONSENT_ACCEPT):
            try:
                btn = self.page.get_by_role("button", name=pattern)
                for i in range(min(btn.count(), 3)):
                    if btn.nth(i).is_visible():
                        btn.nth(i).click(timeout=3000)
                        self.wait(500)
                        return
            except self.api.Error:
                pass

    def load_overview(self) -> None:
        self.http_error = None
        try:
            self.page.goto(START, wait_until="domcontentloaded", timeout=75000)
        except self.api.TimeoutError:
            pass

    def read_state(self, ceiling=0, reload=True) -> dict:
        """Wie requestState() in der App: Übersicht laden und auf ein klares Ergebnis warten."""
        if reload or not is_overview(self.page.url):
            self.load_overview()
        loaded = time.monotonic()
        consent_tried = False
        while time.monotonic() - loaded < 65:
            if self.http_error:
                return {"kind": "blocked", "status": self.http_error}
            url = self.page.url
            host = host_of(url)
            if host == LOGIN_HOST:
                st = self.probe(auth=True)
                if st["kind"] in ("verification", "blocked", "login"):
                    return st
                if self.first_visible(USER_SELECTORS) is not None:
                    return {"kind": "login"}  # mehrstufige Anmeldung: erst Benutzername
            elif host in PORTAL_HOSTS:
                st = self.probe(ceiling=ceiling)
                if st["kind"] in ("ready", "login", "verification", "blocked"):
                    return st
                if st["kind"] == "unsupported" and time.monotonic() - loaded > 10:
                    return st
                if not is_overview(url) and time.monotonic() - loaded > 8:
                    self.load_overview()  # z. B. nach der Anmeldung auf der Startseite gelandet
            elif url not in ("about:blank", "") and time.monotonic() - loaded > 8:
                return {"kind": "wrongPage", "url": url}
            if not consent_tried and time.monotonic() - loaded > 3:
                consent_tried = True
                self.dismiss_consent()
            self.wait(650)
        return {"kind": "slow"}

    # ---- Anmeldung --------------------------------------------------------

    def first_visible(self, selectors):
        for sel in selectors:
            try:
                loc = self.page.locator(sel)
                for i in range(min(loc.count(), 5)):
                    el = loc.nth(i)
                    if el.is_visible() and el.is_editable() and \
                            (el.get_attribute("autocomplete") or "") != "one-time-code":
                        return el
            except self.api.Error:
                continue
        return None

    def submit(self, field) -> None:
        for loc in (self.page.locator('button[type="submit"], input[type="submit"]'),
                    self.page.get_by_role("button", name=SUBMIT_NAMES)):
            try:
                for i in range(min(loc.count(), 5)):
                    if loc.nth(i).is_visible() and loc.nth(i).is_enabled():
                        loc.nth(i).click(timeout=5000)
                        return
            except self.api.Error:
                continue
        try:
            field.press("Enter")
        except self.api.Error:
            pass

    def tick_remember(self) -> None:
        if not self.cfg.remember:
            return
        try:
            box = self.page.get_by_label(re.compile(r"Angemeldet bleiben|Eingeloggt bleiben|Remember me", re.I))
            for i in range(min(box.count(), 3)):
                el = box.nth(i)
                if el.is_visible() and not el.is_checked():
                    el.check(timeout=3000)
        except self.api.Error:
            pass

    def login(self) -> str:
        if not (self.cfg.user and self.cfg.password):
            log.error("Keine Zugangsdaten in %s – automatische Anmeldung nicht möglich.", CONFIG_FILE.name)
            return "failed"
        if self.login_failed_mtime is not None:
            current = CONFIG_FILE.stat().st_mtime if CONFIG_FILE.exists() else None
            if current == self.login_failed_mtime:
                return "failed"  # erst nach geänderter Konfiguration erneut versuchen
        log.info("Melde mich bei ALDI TALK an …")
        if host_of(self.page.url) not in (LOGIN_HOST, *PORTAL_HOSTS):
            self.load_overview()
        submits = 0
        start = time.monotonic()
        while time.monotonic() - start < 120:
            host = host_of(self.page.url)
            if host in PORTAL_HOSTS:
                st = self.probe(auth=True)
                if st["kind"] in ("signedIn", "ready"):
                    log.info("Erfolgreich angemeldet.")
                    self.login_failed_mtime = None
                    return "ok"
                if st["kind"] in ("verification", "blocked"):
                    return st["kind"]
                if submits == 0 and time.monotonic() - start > 15:
                    self.load_overview()
                    start = time.monotonic() - 5
            elif host == LOGIN_HOST:
                st = self.probe(auth=True)
                if st["kind"] == "verification":
                    result = self.verification()
                    if result != "ok":
                        return result
                    continue
                if st["kind"] == "blocked":
                    return "blocked"
                self.dismiss_consent()
                acted = None
                user_field = self.first_visible(USER_SELECTORS)
                pw_field = self.first_visible(['input[type="password"]', 'input[autocomplete="current-password"]'])
                try:
                    if user_field is not None and not user_field.input_value():
                        user_field.fill(self.cfg.user)
                        acted = user_field
                    if pw_field is not None and not pw_field.input_value():
                        pw_field.fill(self.cfg.password)
                        acted = pw_field
                except self.api.Error:
                    acted = None
                if acted is not None:
                    if submits >= 4:
                        break  # Formular kommt immer wieder: Daten offenbar falsch
                    self.tick_remember()
                    self.submit(acted)
                    submits += 1
                    self.wait(2500)
                    continue
            elif self.page.url not in ("about:blank", ""):
                log.warning("Unerwartete Seite während der Anmeldung: %s", host_of(self.page.url) or "?")
                return "failed"
            self.wait(650)
        self.login_failed_mtime = CONFIG_FILE.stat().st_mtime if CONFIG_FILE.exists() else 0
        log.error("Anmeldung fehlgeschlagen. Bitte Benutzername/Passwort in %s prüfen. "
                  "Um eine Kontosperre zu vermeiden, wird erst nach einer Änderung der Datei "
                  "oder einem Neustart erneut versucht.", CONFIG_FILE.name)
        return "failed"

    def verification(self) -> str:
        """SMS-Code oder Prüfung: nie raten, nur mit dir zusammen."""
        code_field = None
        try:
            loc = self.page.locator('input[autocomplete="one-time-code"]')
            if loc.count() and loc.first.is_visible():
                code_field = loc.first
        except self.api.Error:
            pass
        if code_field is None:
            code_field = self.first_visible(['input[inputmode="numeric"]', 'input[type="tel"]', 'input[type="text"]'])
        interactive = sys.stdin is not None and sys.stdin.isatty()
        if code_field is not None and interactive:
            log.warning("ALDI TALK verlangt einen Bestätigungscode (z. B. per SMS).")
            try:
                code = input("Code eingeben (leer = später): ").strip()
            except (EOFError, KeyboardInterrupt):
                code = ""
            if code:
                try:
                    code_field.fill(code)
                    self.submit(code_field)
                    self.wait(3000)
                    return "ok"
                except self.api.Error:
                    pass
        if self.cfg.visible:
            log.warning("ALDI TALK verlangt eine Prüfung. Bitte im Browserfenster abschließen (max. 5 Minuten) …")
            end = time.monotonic() + 300
            while time.monotonic() < end:
                self.wait(2000)
                if self.probe(auth=True)["kind"] != "verification":
                    return "ok"
        log.warning("ALDI TALK verlangt eine Prüfung (SMS-Code/Captcha). Das Script gibt nichts selbst ein. "
                    "Tipp: einmal mit „sichtbar = ja“ starten oder das Script im Terminal laufen lassen.")
        return "verification"

    # ---- Prüfen und Nachbuchen ------------------------------------------

    def log_volume(self, st: dict) -> None:
        total = st.get("totalMB")
        bonus = st.get("bonusMB") or 0
        text = f"Restvolumen: {volume_label(total)}"
        if bonus:
            text += f" (Inland {volume_label(st.get('primaryMB'))} + Zusatz {volume_label(bonus)})"
        now = time.monotonic()
        rounded = None if total is None else round(total)
        heartbeat = self.cfg.heartbeat * 60
        if rounded != self.last_volume or (heartbeat and now - self.last_volume_log >= heartbeat):
            log.info(text)
            self.last_volume = rounded
            self.last_volume_log = now
        else:
            log.debug(text)
        self.state.record(st)

    def log_reason(self, st: dict) -> None:
        reason = describe(st)
        if (st.get("totalMB") or 0) < 1024 and reason != self.last_reason:
            log.info(reason)
        self.last_reason = reason

    def check_pending(self, st: dict) -> bool:
        """True, wenn eine frühere Buchung noch ungeklärt ist (dann nicht buchen)."""
        pending = self.state.data.get("unbestaetigt")
        if not pending:
            return False
        base = pending.get("basis_mb", 0)
        since = pending.get("seit", 0)
        total = st.get("totalMB")
        if total is not None and total >= base + 768:
            log.info("Frühere Nachbuchung bestätigt. Jetzt %s.", volume_label(total))
            self.state.clear_pending()
            self.pending_logged = False
            return False
        age_min = (time.time() - since) / 60
        if self.cfg.lock_minutes and age_min >= self.cfg.lock_minutes:
            log.warning("Frühere Buchung nach %d Minuten weiterhin unbestätigt – Sperre wird aufgehoben.", age_min)
            self.state.clear_pending()
            self.pending_logged = False
            return False
        if not self.pending_logged:
            log.warning("Eine frühere Buchung ist ungeklärt. Es wird nicht erneut gebucht, bis sie bestätigt ist%s.",
                        f" oder {self.cfg.lock_minutes:g} Minuten vergangen sind" if self.cfg.lock_minutes else "")
            self.pending_logged = True
        return True

    def book(self, st: dict, ceiling: int) -> None:
        """Wie buy() in der App: höchstens ein offener Klick, weiter nur nach bestätigtem Anstieg."""
        confirmed = 0
        rounds = 3 if ceiling else 1
        for i in range(rounds):
            if i > 0:
                self.wait(1500)
                st = self.read_state(ceiling=ceiling, reload=False)
            base = st.get("totalMB")
            if st.get("kind") != "ready" or not st.get("free") or not st.get("eligible") \
                    or not isinstance(base, (int, float)):
                if confirmed and st.get("kind") == "ready":
                    capped = base is None or base + 1024 > FILL_CEILING_MB
                    log.info("%d GB gratis nachgebucht. %s", confirmed,
                             "Ein weiteres GB würde das 3-GB-Limit überschreiten." if capped
                             else "Das Portal bietet kein weiteres passendes Gratis-GB an.")
                return
            log.info("Buche 1 GB gratis nach (Stand vorher: %s) …", volume_label(base))
            self.state.set_pending(base)
            clicked = self.probe(book=True, ceiling=ceiling)
            if clicked.get("kind") != "clicked":
                self.state.clear_pending()  # ausdrücklich kein Klick
                log.info("Nicht gebucht: %s", describe(clicked) if clicked.get("kind") == "notEligible"
                         else clicked.get("kind"))
                return
            point = clicked.get("totalMB") or base
            self.state.set_pending(point)
            verified = None
            for _ in range(18):
                self.wait(500)
                if self.http_error:
                    log.warning("Portal meldet HTTP %s – Buchungsstatus offen.", self.http_error)
                    return
                after = self.probe(ceiling=ceiling)
                if after.get("kind") in ("login", "verification", "blocked"):
                    log.warning("Nach dem Klick: %s – Buchungsstatus offen.", after["kind"])
                    return
                if after.get("kind") == "ready" and (after.get("totalMB") or 0) >= point + 768:
                    verified = after
                    break
            if verified is None:
                log.warning("Buchung ausgelöst, aber noch nicht sicher bestätigt. Kein erneuter Versuch, "
                            "bis ein höherer Datenstand sichtbar ist.")
                return
            self.state.clear_pending()
            self.state.record(verified)
            confirmed += 1
            log.info("✔ %d GB gratis nachgebucht. Inlandsvolumen jetzt: %s.", confirmed,
                     volume_label(verified.get("totalMB")))
            self.last_volume = round(verified.get("totalMB") or 0)
            if not ceiling or (verified.get("totalMB") or 0) + 1024 > FILL_CEILING_MB:
                return

    def cycle(self) -> float:
        """Ein Prüfdurchlauf. Rückgabe: Wartezeit bis zum nächsten Durchlauf (Sekunden)."""
        ceiling = FILL_CEILING_MB if self.cfg.fill_to_three else 0
        st = self.read_state(ceiling=ceiling)
        if st["kind"] in ("login", "verification") or (st["kind"] == "unsupported" and host_of(self.page.url) == LOGIN_HOST):
            result = self.login() if st["kind"] == "login" else self.verification()
            if result == "ok":
                st = self.read_state(ceiling=ceiling)
            elif result == "verification":
                return max(self.cfg.interval, 900)
            elif result == "blocked":
                st = {"kind": "blocked"}
            else:
                return max(self.cfg.interval, 300)
        kind = st["kind"]
        if kind == "ready":
            self.log_volume(st)
            self.log_reason(st)
            if self.check_pending(st):
                return self.cfg.interval
            if self.cfg.auto_book and st.get("eligible") and st.get("free"):
                self.book(st, ceiling)
            elif st.get("eligible") and not self.cfg.auto_book:
                log.info("Gratis-GB verfügbar, automatisches Nachbuchen ist aber ausgeschaltet.")
            return self.cfg.interval
        if kind == "blocked":
            log.warning("Das Portal hat den Zugriff verweigert oder begrenzt%s. Nächster Versuch in 10 Minuten.",
                        f" (HTTP {st['status']})" if st.get("status") else "")
            return max(self.cfg.interval, 600)
        if kind == "login":
            log.warning("Weiterhin nicht angemeldet.")
            return max(self.cfg.interval, 300)
        if kind == "verification":
            return max(self.cfg.interval, 900)
        if kind == "slow":
            log.warning("Das Portal antwortet zu langsam. Es wurde nichts ausgelöst.")
        elif kind == "unsupported":
            log.warning("Die bekannte 25-GB-Inland-Kachel ist nicht eindeutig erkennbar. Es wurde nichts gebucht.")
        else:
            log.warning("Unerwarteter Portalzustand: %s", st)
        return max(self.cfg.interval, 60)


# --------------------------------------------------------------------------
# Start
# --------------------------------------------------------------------------

def setup_logging(cfg: Config) -> None:
    fmt = logging.Formatter("%(asctime)s  %(message)s", "%Y-%m-%d %H:%M:%S")
    log.setLevel(logging.DEBUG if os.environ.get("ALDITALK_DEBUG") else logging.INFO)
    console = logging.StreamHandler(sys.stdout)
    console.setFormatter(fmt)
    log.addHandler(console)
    if cfg.logfile:
        path = Path(cfg.logfile)
        if not path.is_absolute():
            path = APP_DIR / path
        handler = logging.handlers.RotatingFileHandler(path, maxBytes=1_000_000, backupCount=3, encoding="utf-8")
        handler.setFormatter(fmt)
        log.addHandler(handler)


def main() -> None:
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")  # Windows-Konsole
    except (AttributeError, ValueError):
        pass
    if sys.version_info < (3, 8):
        fatal("Python 3.8 oder neuer wird benötigt.")
    if not CONFIG_FILE.exists():
        create_config()
    try:
        cfg = Config(CONFIG_FILE)
    except (configparser.Error, ValueError, OSError) as e:
        fatal(f"{CONFIG_FILE.name} ist fehlerhaft: {e}")
    setup_logging(cfg)
    if not (cfg.user and cfg.password):
        fatal(f"Bitte benutzername und passwort in {CONFIG_FILE} eintragen.")
    api = ensure_playwright()

    log.info("Simplex ALDI TALK %s – Prüfung alle %g Sekunden, automatisch nachbuchen: %s%s. Beenden mit Strg+C.",
             VERSION, cfg.interval, "ja" if cfg.auto_book else "nein",
             ", bis 3 GB auffüllen" if cfg.fill_to_three else "")
    state = State(STATE_FILE)
    portal = Portal(api, cfg, state)
    portal.start()
    failures = 0
    try:
        while True:
            began = time.monotonic()
            try:
                delay = portal.cycle()
                failures = 0
            except api.Error as e:
                failures += 1
                log.warning("Browserfehler: %s", str(e).splitlines()[0][:200])
                delay = max(cfg.interval, 30)
                try:
                    if failures >= 2 or portal.page.is_closed():
                        portal.restart()
                    else:
                        portal.new_page()
                except Exception as e2:  # Browser komplett weg
                    log.warning("Neustart fehlgeschlagen: %s", e2)
                    portal.restart()
            time.sleep(max(1.0, delay - (time.monotonic() - began)))
    except KeyboardInterrupt:
        log.info("Beendet.")
    finally:
        portal.stop()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
