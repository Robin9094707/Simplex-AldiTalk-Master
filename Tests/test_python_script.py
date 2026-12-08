"""Tests the standalone Python script against a simulated portal, without network.

Checks: identical probe as the app, automatic multi-step login with the
configured account, one free booking below 1 GB with confirmation, no second
booking above 1 GB, and the lock after an unconfirmed booking.
"""
import importlib.util
import os
import re
import sys
import tempfile
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("simplex_alditalk", ROOT / "Python/simplex_alditalk.py")
script = importlib.util.module_from_spec(spec)
spec.loader.exec_module(script)
assert script.PROBE_JS.strip() == (ROOT / "App/Resources/PortalProbe.js").read_text().strip(), \
    "Python/simplex_alditalk.py must embed App/Resources/PortalProbe.js unchanged"

sys.path.insert(0, str(ROOT / "Tests"))
import playwright.sync_api as api  # noqa: E402
import logging  # noqa: E402
logging.basicConfig(level=logging.INFO, format="  log: %(message)s")

URL = script.START
LOGIN = "https://login.alditalk-kundenbetreuung.de/signin/XUI/"
CALLBACK = "https://www.alditalk-kundenportal.de/logged-in-home-page/"

# Same live layout as in test_portal.py, plus a logout control.
OVERVIEW = """<!doctype html><meta charset="utf-8">
<one-button>Abmelden</one-button>
<one-panel id="usage-panel">
 <one-heading level="2">Verbrauchsübersicht</one-heading>
 <one-stack role="group" aria-label="Element 1 von 2">
  <one-usage-meter variant="gauge">
   <div role="progressbar" aria-label="__PCT__%" style="height:5px"></div>
   <one-heading id="usage-remaining">__LABEL__</one-heading><one-text>von 25 GB</one-text>
   <one-button>Inland</one-button>
   <one-button variant="solid" slot="action" id="usage-topup"><one-text>1 GB</one-text></one-button>
  </one-usage-meter>
 </one-stack>
 <one-stack role="group" aria-label="Element 2 von 2">
  <one-usage-meter variant="gauge">
   <one-heading>0 GB</one-heading><one-text>von 1 GB</one-text><one-button>Inland &amp; EU</one-button>
  </one-usage-meter>
 </one-stack>
 <one-modal variant="default" data-title="Unendlich nachbuchen">
  <one-text>Sobald du weniger als 1 GB übrig hast, kannst du kostenlos ein weiteres GB nachbuchen. Ganz ohne weitere Kosten und so oft du willst.</one-text>
 </one-modal>
</one-panel>
<script>
for(const [name,template] of [
 ['one-panel','<div><slot></slot></div>'],
 ['one-stack','<div><slot></slot></div>'],
 ['one-button','<button role="button"><span><slot></slot></span></button>'],
 ['one-heading','<h3><slot></slot></h3>'],
 ['one-text','<style>:host {display:contents}</style><span><slot></slot></span>'],
 ['one-usage-meter','<div><slot></slot><div><slot name="action"></slot></div></div>'],
 ['one-modal','<div hidden><div role="dialog" aria-labelledby="t"><h2 id="t"></h2><slot></slot></div></div>']
]){
 customElements.define(name,class extends HTMLElement {
  connectedCallback(){
   if(!this.shadowRoot)this.attachShadow({mode:'open'}).innerHTML=this.getAttribute('level')==='2' ? '<h2><slot></slot></h2>' : template;
   if(name==='one-modal') this.shadowRoot.querySelector('h2').textContent=this.dataset.title||'';
  }
 });
}
document.getElementById('usage-topup').shadowRoot.querySelector('button').onclick=async()=>{
  await fetch('/book', {method:'POST'});
  if (!__SILENT__) setTimeout(()=>{
    document.getElementById('usage-remaining').textContent='1,2 GB';
    document.querySelector('[role=progressbar]').setAttribute('aria-label','4.8%');
  }, 800);
};
</script>"""

STEP1 = f'<form action="{LOGIN}"><input name="step" type="hidden" value="2"><input autocomplete="username" name="u"><button type="submit">Weiter</button></form>'
STEP2 = f'''<form action="{CALLBACK}"><input type="hidden" name="u" value="__U__">
<input type="password" name="p"><label><input type="checkbox" name="keep">Angemeldet bleiben</label>
<button type="submit">Anmelden</button></form>'''


def run(silent=False):
    world = {"mb": 200, "bookings": 0, "logins": [], "session": False}
    tmp = Path(tempfile.mkdtemp())
    script.CONFIG_FILE = tmp / "alditalk_config.ini"
    script.CONFIG_FILE.write_text(script.CONFIG_TEMPLATE.format(user="015112345678", password="geheim%#;1"),
                                  encoding="utf-8")
    cfg = script.Config(script.CONFIG_FILE)
    assert cfg.password == "geheim%#;1" and cfg.interval == 60 and cfg.auto_book and not cfg.fill_to_three
    state = script.State(tmp / "status.json")
    portal = script.Portal(api, cfg, state)

    def page_html():
        mb = world["mb"]
        label = f"{mb} MB" if mb < 1024 else f"{mb/1024:.1f} GB".replace(".", ",")
        return (OVERVIEW.replace("__LABEL__", label).replace("__PCT__", str(mb / 25600 * 100))
                .replace("__SILENT__", "true" if silent else "false"))

    def route(r):
        url = r.request.url
        base = url.split("?", 1)[0]
        q = parse_qs(urlsplit(url).query)
        if base == URL:
            if not world["session"]:
                return r.fulfill(content_type="text/html", body=f'<script>location.replace("{LOGIN}")</script>')
            return r.fulfill(content_type="text/html", body=page_html())
        if base == "https://www.alditalk-kundenportal.de/book":
            world["bookings"] += 1
            if not silent:
                world["mb"] += 1024
            return r.fulfill(status=204, body="")
        if base == LOGIN:
            if q.get("step") == ["2"]:
                return r.fulfill(content_type="text/html", body=STEP2.replace("__U__", q["u"][0]))
            return r.fulfill(content_type="text/html", body=STEP1)
        if base == CALLBACK:
            world["logins"].append((q.get("u"), q.get("p"), q.get("keep")))
            world["session"] = q.get("u") == ["015112345678"] and q.get("p") == ["geheim%#;1"]
            return r.fulfill(content_type="text/html", body='<one-button>Abmelden</one-button><button>Abmelden</button>')
        return r.abort()

    with api.sync_playwright() as pw:
        options = {"executable_path": os.environ["TEST_BROWSER_PATH"]} if "TEST_BROWSER_PATH" in os.environ else {}
        browser = pw.chromium.launch(**options)
        portal.pw, portal.ctx = pw, browser.new_context(viewport={"width": 430, "height": 932})
        portal.ctx.route("**/*", route)
        portal.new_page()
        delay = portal.cycle()
        first = dict(world, delay=delay, pending=state.pending)
        if not silent:
            # Next check: 1,2 GB, no further booking.
            assert portal.cycle() == 60 and world["bookings"] == 1
        else:
            # Next check: still locked, no second click while unconfirmed.
            portal.cycle()
            assert world["bookings"] == 1 and state.pending
            state.data["unbestaetigt"]["seit"] -= 31 * 60
            portal.cycle()  # lock released after 30 min, portal still offers it
            assert world["bookings"] == 2
        browser.close()
    return first, world


ok, _ = run()
assert ok["logins"] == [(["015112345678"], ["geheim%#;1"], ["on"])], ok["logins"]
assert ok["bookings"] == 1 and ok["mb"] == 1224 and not ok["pending"] and ok["delay"] == 60, ok
print("Python script: multi-step login, remember-me, one confirmed free booking, no rebooking above 1 GB passed.")

first, locked = run(silent=True)
assert first["bookings"] == 1 and first["pending"] and locked["bookings"] == 2
print("Python script: unconfirmed booking locks further clicks until the configured timeout passed.")
