// On your signed-in Moodle pages: tells TAUdo at once when the page shows an assignment you've submitted, and checks
// everything about once an hour while you use Moodle.
(() => {
  const page = window.wrappedJSObject.M && window.wrappedJSObject.M.cfg;
  if (!page || !page.sesskey || !document.querySelector('a[href*="/login/logout.php"]')) return;
  const base = location.origin, MINUTE = 60000;
  // Earlier years' Moodles live on the same site, under /<year>.
  if (String(page.wwwroot) !== base) return;
  const cfg = {sesskey: String(page.sesskey), userId: Number(page.userId), courseId: Number(page.courseId), courseContextId: Number(page.courseContextId)};
  const send = message => browser.runtime.sendMessage(message);

  // user: whose Moodle this is about. known: event IDs TAUdo has as submitted. due: event ID → its assignment's page ID.
  // next: when to check everything again.
  const load = async () => {
    const s = await browser.storage.local.get({user: 0, known: [], due: {}, next: 0});
    return s.user === cfg.userId ? s : {user: cfg.userId, known: [], due: {}, next: 0};
  };
  const remember = async (got, due) => {
    const s = await load();
    // Couldn't check: try again soon.
    if (!got.submitted) return browser.storage.local.set({...s, next: Date.now() + 10 * MINUTE});
    return browser.storage.local.set({...s, known: got.submitted, due, next: Date.now() + 60 * MINUTE});
  };

  // The assignment this page shows as submitted.
  const submittedHere = location.pathname === "/mod/assign/view.php" && taudoIsSubmitted(document.documentElement.outerHTML, cfg.userId, base)
    ? Number(new URLSearchParams(location.search).get("id")) : 0;

  const check = async () => {
    let s = await load(), next = s.next;
    if (submittedHere) {
      const ids = Object.keys(s.due).filter(id => s.due[id] === submittedHere).map(Number), fresh = ids.filter(id => !s.known.includes(id));
      if (fresh.length && await send({v: TAUDO_VERSION, base, auto: true, partial: true, submitted: fresh})) {
        s = {...s, known: [...s.known, ...fresh]};
        await browser.storage.local.set(s);
      }
      // Posted since the last check: look again, but not on every visit to an assignment that has no due date.
      if (!ids.length) next -= 50 * MINUTE;
    }
    if (Date.now() < next) return;
    // Moodle handles one request of yours at a time: don't slow you down while you're clicking through.
    await new Promise(ok => setTimeout(ok, 3000));
    // One tab at a time. If this page closes before it's done, another checks a minute later.
    if ((await load()).next !== s.next) return;
    const claim = until => browser.storage.local.set({...s, next: until});
    await claim(Date.now() + MINUTE);
    if (!await send({ping: true})) return claim(s.next);
    const {due, ...got} = await taudoGather({base, sesskey: cfg.sesskey, userId: cfg.userId, known: new Set(s.known)});
    if (await send(taudoFit({v: TAUDO_VERSION, base, auto: true, ...got}))) await remember(got, due);
    else await claim(Date.now() + 10 * MINUTE);
  };
  check();

  const strings = {dir: browser.i18n.getMessage("@@bidi_dir")};
  for (const k of ["ask", "gathering", "done", "noCheck", "files", "sent", "failed"]) strings[k] = browser.i18n.getMessage(k);
  browser.runtime.onMessage.addListener(message => {
    if (message !== "click") return;
    taudoClick({cfg, base, strings, send: async (payload, due) => {
      const ok = await send({...payload, auto: false});
      if (ok) await remember(payload, due);
      return ok;
    }});
  });
})();
