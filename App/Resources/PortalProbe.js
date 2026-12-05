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
