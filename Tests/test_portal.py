"""Tests the JavaScript against a local simulated shadow-DOM portal, without network."""
import os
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
    engine = os.environ.get("TEST_BROWSER", "chromium")
    options = {"executable_path": os.environ["TEST_BROWSER_PATH"]} if "TEST_BROWSER_PATH" in os.environ else {}
    browser=getattr(pw, engine).launch(**options)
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

    login = "https://login.alditalk-kundenbetreuung.de/signin/XUI/"
    callback = "https://www.alditalk-kundenportal.de/logged-in-home-page/"
    unrelated = "https://example.test/portal/auth/uebersicht/"
    context = browser.new_context()
    page = context.new_page()
    def auth_probe(book=False):
        return page.evaluate("(b) => {"+SOURCE+";return JSON.parse(run(b,true));}",book)["kind"]
    def auth_route(route):
        url = route.request.url.split("?", 1)[0]
        if url == URL:
            if any(c["name"] == "sample_session" and c["value"] == "active" for c in context.cookies(URL)):
                return route.fulfill(content_type="text/html", body=HTML)
            return route.fulfill(content_type="text/html", body=f'<script>location.replace("{login}")</script>')
        if url == login:
            page_html = '<form action="'+callback+'"><input autocomplete="username"><input type="password" autocomplete="current-password"><button>Anmelden</button></form>'
            return route.fulfill(content_type="text/html", body=page_html)
        if url == callback and route.request.is_navigation_request():
            return route.fulfill(content_type="text/html", body='<p id="wait">Weiterleitung …</p>')
        if url == unrelated:
            return route.fulfill(content_type="text/html",body=HTML)
        return route.abort()
    context.route("**/*",auth_route)

    for _ in range(2):
        page.goto(URL)
        page.wait_for_url(login)
        assert auth_probe()=="login"                       # fresh and after local logout
        page.locator("button").click()
        page.wait_for_url(lambda url: url.startswith(callback))
        assert auth_probe()=="loading"                     # callback alone never closes login
        assert auth_probe(True)=="wrongPage"                # can't book from callback
        page.locator("#wait").evaluate("(e)=>e.outerHTML='<button>Abmelden</button>'")
        assert auth_probe()=="signedIn"                     # positive signed-in signal
        # Mock the provider-owned cookie in the browser's real cookie jar.
        # WebKit's intercepted response does not reliably process Set-Cookie.
        context.add_cookies([{"name":"sample_session", "value":"active", "url":URL,
                              "httpOnly":True, "secure":True, "sameSite":"Lax"}])
        page.goto(URL)
        page.locator("#remaining").wait_for()
        assert auth_probe()=="ready" and auth_probe(True)=="wrongPage"
        assert page.evaluate("clicks")==0 and "sample_session" not in page.evaluate("document.cookie")
        assert evaluate(True)["kind"]=="clicked" and page.evaluate("clicks")==1
        context.clear_cookies()
    page.goto(login)
    page.locator("form").evaluate("(e)=>e.innerHTML='<input autocomplete=one-time-code><button>Weiter</button>'")
    assert auth_probe()=="verification"                    # never close a challenge
    page.goto(unrelated)
    assert auth_probe()=="wrongPage" and evaluate(True)["kind"]=="wrongPage"
    print("Login fixture: callback, positive auth, HttpOnly cookie, local logout/re-login, SMS and origin guards passed.")

# The provider's actual component pattern: projected text, boxless one-text
# and native controls with empty light-DOM text in their own shadow trees.
PROJECTED = """<!doctype html><meta charset="utf-8">
<one-button>Abmelden</one-button>
<one-heading level="2">Verbrauchsübersicht</one-heading>
<section role="group" aria-label="Element 1 von 2">
 <div role="progressbar" aria-label="2.03125%" style="height:5px"></div>
 <one-heading id="projected-remaining">520 MB</one-heading><one-text>von 25 GB</one-text>
 <one-button>Inland</one-button><one-button id="projected-buy"><one-text>1 GB</one-text></one-button>
</section>
<section role="group" aria-label="Element 2 von 2">
 <one-heading>0 GB</one-heading><one-text>von 1 GB</one-text><one-button>Inland &amp; EU</one-button>
</section>
<one-text id="projected-free">Sobald du weniger als 1 GB übrig hast, kannst du kostenlos ein weiteres GB nachbuchen.</one-text>
<script>
for(const [name,template] of [
 ['one-button','<button role="button"><span><slot></slot></span></button>'],
 ['one-heading','<h3><slot></slot></h3>'],
 ['one-text','<style>:host { display: contents }</style><span><slot></slot></span>']
]){
 customElements.define(name,class extends HTMLElement {
  connectedCallback(){
   this.attachShadow({mode:'open'}).innerHTML=this.getAttribute('level')==='2' ? '<h2><slot></slot></h2>' : template;
  }
 });
}
window.projectedClicks=0;
document.getElementById('projected-buy').shadowRoot.querySelector('button').onclick=()=>window.projectedClicks++;
</script>"""

with sync_playwright() as pw:
    engine = os.environ.get("TEST_BROWSER", "chromium")
    options = {"executable_path": os.environ["TEST_BROWSER_PATH"]} if "TEST_BROWSER_PATH" in os.environ else {}
    browser=getattr(pw, engine).launch(**options)
    page=browser.new_page(viewport={"width":390, "height":760})
    page.route("**/*",lambda route:route.fulfill(content_type="text/html",body=PROJECTED) if route.request.url in [URL,callback] else route.abort())
    def evaluate_projected(book=False, auth=False):
        return page.evaluate("([b,a])=>{"+SOURCE+";return JSON.parse(run(b,a));}",[book,auth])
    page.goto(callback)
    assert evaluate_projected(auth=True)["kind"]=="signedIn"
    assert evaluate_projected(book=True)["kind"]=="wrongPage"
    page.goto(URL)
    initial = evaluate_projected(auth=True)
    assert (initial["kind"], initial["label"], initial["eligible"])==("ready","520 MB",True), initial
    assert page.evaluate("projectedClicks")==0
    page.locator("#projected-free").evaluate("(e)=>e.setAttribute('aria-hidden','true')")
    assert evaluate_projected(book=True)["kind"]=="notEligible" and page.evaluate("projectedClicks")==0
    page.locator("#projected-free").evaluate("(e)=>e.removeAttribute('aria-hidden')")
    page.locator("#projected-buy").evaluate("(e)=>e.setAttribute('disabled','')")
    assert evaluate_projected(book=True)["kind"]=="notEligible" and page.evaluate("projectedClicks")==0
    page.locator("#projected-buy").evaluate("(e)=>e.removeAttribute('disabled')")
    assert evaluate_projected(book=True)["kind"]=="clicked" and page.evaluate("projectedClicks")==1
    print("Projected mobile labels: login, volume, hidden price, disabled control, one verified free click passed.")

# The previously missed case on the actual portal: one active 1 GB action
# and a closed provider dialog in the same consumption panel.
LIVE_LAYOUT = """<!doctype html><meta charset="utf-8">
<one-panel id="usage-panel">
 <one-heading level="2">Verbrauchsübersicht</one-heading>
 <one-stack role="group" aria-label="Element 1 von 3">
  <one-usage-meter variant="gauge">
   <div role="progressbar" aria-label="0%" style="height:5px"></div>
   <one-heading id="usage-remaining">0 GB</one-heading><one-text>von 25 GB</one-text>
   <one-button>Inland</one-button>
   <one-button variant="solid" slot="action" id="usage-topup"><one-text>1 GB</one-text></one-button>
  </one-usage-meter>
 </one-stack>
 <one-stack role="group" aria-label="Element 2 von 3">
  <one-usage-meter variant="gauge">
   <one-heading id="usage-bonus">0 GB</one-heading><one-text>von 1 GB</one-text>
   <one-button>Inland &amp; EU</one-button>
  </one-usage-meter>
 </one-stack>
 <one-stack role="group" aria-label="Element 3 von 3">
  <one-usage-meter variant="gauge">
   <one-heading>15 GB</one-heading><one-text>von 15 GB</one-text><one-button>Roaming EU</one-button>
  </one-usage-meter>
 </one-stack>
 <one-modal id="usage-info" variant="default" data-title="Unendlich nachbuchen">
  <one-text id="usage-free">Sobald du weniger als 1 GB übrig hast, kannst du kostenlos ein weiteres GB nachbuchen. Ganz ohne weitere Kosten und so oft du willst.</one-text>
 </one-modal>
</one-panel>
<one-panel id="other-panel"></one-panel>
<script>
for(const [name,template] of [
 ['one-panel','<div><slot></slot></div>'],
 ['one-stack','<div><slot></slot></div>'],
 ['one-button','<button role="button"><span><slot></slot></span></button>'],
 ['one-heading','<h3><slot></slot></h3>'],
 ['one-text','<style>:host {display:contents}</style><span><slot></slot></span>'],
 ['one-usage-meter','<div><slot></slot><div><slot name="action"></slot></div></div>'],
 ['one-modal','<div hidden><div role="dialog" aria-labelledby="modal-title-17"><h2 id="modal-title-17"></h2><slot></slot></div></div>']
]){
 customElements.define(name,class extends HTMLElement {
  connectedCallback(){
   if(!this.shadowRoot)this.attachShadow({mode:'open'}).innerHTML=this.getAttribute('level')==='2' ? '<h2><slot></slot></h2>' : template;
   if(name==='one-modal') this.shadowRoot.querySelector('h2').textContent=this.dataset.title||'';
  }
 });
}
window.usageClicks=0;
document.getElementById('usage-topup').shadowRoot.querySelector('button').onclick=()=>window.usageClicks++;
</script>"""

with sync_playwright() as pw:
    engine = os.environ.get("TEST_BROWSER", "chromium")
    options = {"executable_path": os.environ["TEST_BROWSER_PATH"]} if "TEST_BROWSER_PATH" in os.environ else {}
    browser=getattr(pw, engine).launch(**options)
    page=browser.new_page(viewport={"width":390, "height":760})
    page.route("**/*",lambda route:route.fulfill(content_type="text/html",body=LIVE_LAYOUT) if route.request.url==URL else route.abort())
    def evaluate_usage(book=False):
        return page.evaluate("(b)=>{"+SOURCE+";return JSON.parse(run(b));}",book)
    page.goto(URL)
    initial=evaluate_usage()
    assert initial["label"]=="0 GB" and initial["buttonDetected"] and initial["eligible"], initial
    assert page.evaluate("usageClicks")==0
    assert evaluate_usage(True)["kind"]=="clicked" and page.evaluate("usageClicks")==1
    for change in (
        """document.querySelector('#other-panel').append(document.querySelector('#usage-info'))""",
        """document.querySelector('#usage-info').shadowRoot.querySelector('h2').textContent='Anderes Angebot'""",
        """document.querySelector('#usage-free').textContent+=' Preis: 2,99 €'""",
        """document.querySelector('#usage-topup').setAttribute('disabled','')""",
        """document.querySelector('#usage-topup').parentElement.append(document.querySelector('#usage-topup').cloneNode(true))""",
        """document.querySelector('#usage-bonus').textContent='1 GB'""",
        """document.querySelector('#usage-topup').setAttribute('slot','other')""",
    ):
        page.goto(URL)
        page.evaluate(change)
        blocked=evaluate_usage(True)
        assert blocked["kind"]=="notEligible" and page.evaluate("usageClicks")==0, (change,blocked)
    print("0 GB portal parity: tagged action + closed free dialog matched; unrelated, paid, ambiguous and ineligible variants rejected.")

# Foreground fill mode: a provider-confirmed result is read before each next
# step. A plain 1 GB button above threshold never runs, even if enabled.
with sync_playwright() as pw:
    engine = os.environ.get("TEST_BROWSER", "chromium")
    options = {"executable_path": os.environ["TEST_BROWSER_PATH"]} if "TEST_BROWSER_PATH" in os.environ else {}
    browser=getattr(pw, engine).launch(**options)
    page=browser.new_page(viewport={"width":390, "height":760})
    page.route("**/*",lambda route:route.fulfill(content_type="text/html",body=LIVE_LAYOUT) if route.request.url==URL else route.abort())
    def evaluate_fill(book=False):
        return page.evaluate("(b)=>{"+SOURCE+";return JSON.parse(run(b,false,3072));}",book)
    def set_amount(mb):
        page.evaluate("""mb=>{
          const h=document.querySelector('#usage-remaining');
          h.textContent=mb===0?'0 GB':(mb%1024===0 ? (mb/1024)+' GB':mb+' MB');
          document.querySelector('[role=progressbar]').setAttribute('aria-label',(mb/256)+'%');
        }""",mb)
    def set_offer(label):
        page.locator("#usage-topup").locator("one-text").evaluate("(e,s)=>e.textContent=s",label)

    page.goto(URL)
    set_amount(1250)
    assert evaluate_fill(True)["kind"]=="notEligible" and page.evaluate("usageClicks")==0
    set_offer("1 GB kostenlos nachbuchen")
    assert evaluate_fill()["eligible"] and page.evaluate("usageClicks")==0
    assert evaluate_fill(True)["kind"]=="clicked" and page.evaluate("usageClicks")==1
    set_amount(2274)
    assert evaluate_fill(True)["kind"]=="notEligible" and page.evaluate("usageClicks")==1

    page.goto(URL)
    assert evaluate_fill(True)["kind"]=="clicked"
    set_amount(1024)
    assert evaluate_fill(True)["kind"]=="notEligible" and page.evaluate("usageClicks")==1
    set_offer("1 GB gratis nachbuchen")
    assert evaluate_fill(True)["kind"]=="clicked"
    set_amount(2048)
    assert evaluate_fill(True)["kind"]=="clicked"
    set_amount(3072)
    assert evaluate_fill(True)["kind"]=="notEligible" and page.evaluate("usageClicks")==3
    assert evaluate_fill()["totalMB"]==3072

    page.goto(URL)
    set_amount(1024)
    set_offer("1 GB kostenlos nachbuchen")
    page.locator("#usage-topup").evaluate("(e)=>e.setAttribute('aria-disabled','true')")
    assert evaluate_fill(True)["kind"]=="notEligible" and page.evaluate("usageClicks")==0
    page.locator("#usage-topup").evaluate("(e)=>e.removeAttribute('aria-disabled')")
    page.locator("#usage-topup").evaluate("(e)=>e.insertAdjacentText('beforeend',' 2,99 €')")
    assert evaluate_fill(True)["kind"]=="notEligible" and page.evaluate("usageClicks")==0
    print("Fill up to 3 GB: explicit offers only above threshold, exact cap, disabled and paid offers rejected.")
    page.goto(URL)
    set_amount(1600)
    set_offer("1 GB kostenlos nachbuchen")
    page.locator("#usage-bonus").evaluate("(e)=>e.textContent='500 MB'")
    assert evaluate_fill()["totalMB"]==2100
    assert evaluate_fill(True)["kind"]=="notEligible" and page.evaluate("usageClicks")==0
