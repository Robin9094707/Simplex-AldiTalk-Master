"""Tests the JavaScript against a local simulated shadow-DOM portal, without network."""
from pathlib import Path
from playwright.sync_api import sync_playwright
SOURCE = (Path(__file__).resolve().parents[1] / "App/Resources/PortalProbe.js").read_text()
URL = "https://www.alditalk-kundenportal.de/portal/auth/uebersicht/"
HTML = '''<!doctype html><meta charset="utf-8"><h2>Verbrauchsübersicht</h2>
<simplex-fixture></simplex-fixture>
<script>
customElements.define("simplex-fixture",class extends HTMLElement {
  connectedCallback(){
    this.attachShadow({mode:"open"}).innerHTML = `
      <section role="group" aria-label="Element 1 von 3">
        <div role="progressbar" aria-label="2.0340042114257812%" aria-valuenow="2.034" style="height:5px"></div>
        <h3 id="remaining">520 MB</h3><span>von 25 GB</span>
        <button>Inland</button><button id="topup">1 GB</button>
      </section>
      <section role="group" aria-label="Element 2 von 3"><h3 id="bonus">0 GB</h3><span>von 1 GB</span><button>Inland &amp; EU</button></section>
      <section role="group" aria-label="Element 3 von 3"><h3>15,3 GB</h3><span>von 15,3 GB</span><button>Roaming EU</button></section>
      <p id="free">Sobald du weniger als 1 GB übrig hast, kannst du kostenlos ein weiteres GB nachbuchen.</p>
      <p id="sms" hidden>Bitte gib den SMS-Code ein.</p>`;
    this.shadowRoot.getElementById("topup").onclick=()=>{
      window.clicks++;
      this.shadowRoot.getElementById("remaining").innerText="1,5 GB";
      this.shadowRoot.querySelector('[role=progressbar]').setAttribute('aria-label','6.034004211425781%');
    }
  }
});
window.clicks=0;
</script>'''
with sync_playwright() as pw:
    browser=pw.chromium.launch()
    page=browser.new_page()
    page.route("**/*", lambda route: route.fulfill(status=200,content_type="text/html",body=HTML) if route.request.url == URL else route.abort())
    def evaluate(book=False):
        return page.evaluate("(b) => {"+SOURCE+";return JSON.parse(run(b));}",book)
    page.goto(URL)
    initial=evaluate()
    assert initial["kind"]=="ready" and initial["label"]=="520 MB" and initial["eligible"],initial
    assert page.evaluate("clicks")==0 and 520<initial["primaryMB"]<521
    assert evaluate(True)["kind"]=="clicked"
    assert evaluate()["label"]=="1,5 GB"
    assert evaluate(True)["kind"]=="notEligible" and page.evaluate("clicks")==1
    page.goto(URL)
    page.locator("#free").evaluate("(e)=>e.remove()")
    assert evaluate(True)["kind"]=="notEligible" and page.evaluate("clicks")==0
    page.goto(URL)
    page.locator("#sms").evaluate("(e)=>e.hidden=false")
    assert evaluate(True)["kind"]=="verification" and page.evaluate("clicks")==0
    page.goto(URL)
    page.locator("#bonus").evaluate("(e)=>e.textContent='900 MB'")
    assert evaluate(True)["kind"]=="notEligible" and page.evaluate("clicks")==0
    page.goto(URL)
    page.locator("#remaining").evaluate("(e)=>e.textContent='1 GB'")
    page.locator("[role=progressbar]").evaluate("(e)=>e.setAttribute('aria-label','4%')")
    assert evaluate(True)["kind"]=="notEligible" and page.evaluate("clicks")==0
    print("Portal fixture: read-only, one booking, confirmation, threshold, SMS and price guard passed.")
