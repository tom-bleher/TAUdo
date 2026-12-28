// Reads from Moodle what TAUdo needs, in your own signed-in session. Shared by the TAUdo bookmark (built by
// MoodleConnect.swift) and the browser extension.

// 2 and up send recordings, 4 and up confirmed submissions, 7 and up course pages, 8 and up look past two months.
const TAUDO_VERSION = 8;

// Submitted, or (in a group assignment every member must submit) you did and others still have to:
// the group stays a draft that lists who hasn't submitted, and you're not on that list.
function taudoIsSubmitted(html, userId, base) {
  const me = String(userId || "");
  if (/\bsubmissionstatussubmitted\b/.test(html)) return true;
  if (!me || !/\bsubmissionstatusdraft\b/.test(html)) return false;
  const cell = new DOMParser().parseFromString(html, "text/html").querySelector(".submissionstatusdraft");
  const waiting = cell ? [...cell.querySelectorAll('a[href*="/user/view.php"]')]
    .map(a => new URL(a.href, base).searchParams.get("id")) : [];
  return waiting.length > 0 && !waiting.includes(me);
}

// Calls Moodle's AJAX API with your session; one answer per [method, arguments].
// nosessionupdate: these reads needn't touch the session record.
const taudoAjax = (base, sesskey) => async (calls, signal) =>
  (await fetch(base + "/lib/ajax/service.php?nosessionupdate=1&sesskey=" + encodeURIComponent(sesskey), {
    method: "POST", credentials: "include", headers: {"Content-Type": "application/json"}, signal,
    body: JSON.stringify(calls.map((c, i) => ({index: i, methodname: c[0], args: c[1]})))})).json();

async function taudoGather({base, sesskey, userId}) {
  // Milliseconds each part took, sent along so slow syncs can be traced.
  const t0 = performance.now(), took = {};
  const timed = (k, p) => p.then(v => { took[k] = Math.round(performance.now() - t0); return v; });
  const ajax = taudoAjax(base, sesskey);
  // What this browser's last check found, kept in Moodle's site storage, so it isn't asked again: the event IDs confirmed
  // as submitted, and the courses without a Panopto block with when that was (looked at again after a week).
  let seen = {};
  try { seen = JSON.parse(localStorage.getItem("taudo.seen")) || {}; } catch (e) {}
  if (!userId || seen.user !== userId) seen = {user: userId, submitted: [], noPanopto: {}};
  const known = new Set(seen.submitted), noPanopto = {...seen.noPanopto}, WEEK = 7 * 86400000;
  const courses = {};
  // Moodle runs one request per session at a time (session lock). Panopto's block lets go of the lock before asking
  // Panopto, so it starts first and its waiting overlaps the rest.
  // Each course's recordings come from its Panopto block (newer versions answer with data, older ones with the
  // block's HTML); a course without the block just errors. Whatever hasn't answered within the time limit waits
  // for the next click (TAUdo keeps each course's last list).
  const recordings = {};
  let hasPanopto = false;
  const panoptoCourse = async c => {
    const ctl = new AbortController(); const t = setTimeout(() => ctl.abort(), 8000);
    try {
      const [x] = await ajax([["block_panopto_get_content", {courseid: c.id}]], ctl.signal);
      if (x && x.error) noPanopto[c.id] = Date.now();
      if (!x || x.error || x.data == null) return;
      hasPanopto = true;
      let items = [];
      if (typeof x.data === "string") {
        const doc = new DOMParser().parseFromString(x.data, "text/html");
        items = [...doc.querySelectorAll('a[href*="Viewer.aspx"]')].map(a => [a.textContent.trim(), a.href]);
      } else {
        items = [...(x.data.recordings || []), ...(x.data.morerecordings || [])].map(s => [String(s.name || "").trim(), s.viewerurl]);
      }
      items = items.filter(i => i[0] && /^https:\/\//.test(i[1] || ""));
      if (items.length) recordings[c.shortname] = items;
    } catch (e) {} finally { clearTimeout(t); }
  };
  // Each course page's items, so a cube or deadline opens its own page (e.g. where you submit).
  // Moodle stops a batch at its first error (a course whose format lacks this call): go on after it.
  const pages = {};
  const coursePages = async list => {
    const ctl = new AbortController(); const t = setTimeout(() => ctl.abort(), 10000);
    try {
      let rest = list;
      while (rest.length) {
        const res = await ajax(rest.map(c => ["core_courseformat_get_state", {courseid: c.id}]), ctl.signal);
        res.forEach((r, i) => {
          if (!r || r.error) return;
          const items = [];
          for (const cm of JSON.parse(r.data).cm || []) {
            if (!cm.uservisible || !cm.url) continue;
            const name = (new DOMParser().parseFromString(String(cm.name || ""), "text/html").documentElement.textContent || "").trim();
            const id = Number(cm.id);
            if (name && id > 0) items.push({id, module: cm.module, name});
          }
          pages[rest[i].shortname] = {id: rest[i].id, items: items.slice(0, 300)};
        });
        const bad = res.findIndex(r => !r || r.error);
        if (bad < 0) break;
        rest = rest.slice(bad + 1);
      }
    } catch (e) {} finally { clearTimeout(t); }
  };
  // The courses with events in Moodle's calendar (the ones TAUdo can track): only their pages are read, so archive
  // and training courses don't slow the click. null when the calendar didn't load: then every course's.
  let calendarCourses;
  const calendarCourseIDs = new Promise(ok => { calendarCourses = ok; });
  const panopto = async () => {
    try {
      const [en] = await ajax([["core_course_get_enrolled_courses_by_timeline_classification", {classification: "inprogress", limit: 0, offset: 0, sort: "fullname"}]]);
      const list = en && !en.error && en.data && en.data.courses ? en.data.courses : [];
      list.forEach(c => { if (c.shortname) courses[c.shortname] = c.fullname || c.shortname; });
      const todo = list.filter(c => c.id && c.shortname && !(Date.now() - noPanopto[c.id] < WEEK)).slice(0, 20);
      const pagesFor = async () => {
        const ids = await calendarCourseIDs;
        return coursePages(list.filter(c => c.id && c.shortname && (!ids || ids.has(c.id))));
      };
      await Promise.all([Promise.race([Promise.all(todo.map(panoptoCourse)), new Promise(ok => setTimeout(ok, 10000))]),
                         timed("pages", pagesFor())]);
    } catch (e) {}
  };
  // Which assignments are submitted. An assignment leaves Moodle's to-do list once it's submitted, but also once its
  // completion condition is met (e.g. "view"), so each one that left the list is confirmed on its own page.
  // The to-do list query is one of the few that doesn't hold the session lock. Couldn't check: null.
  // Moodle's calendar also gives each event's activity page, which TAUdo opens from a deadline or cube.
  let submitted = null;
  // `due`: each assignment deadline's activity id, the id its page has in the address bar.
  const links = {}, due = {};
  const submissions = async () => {
    try {
      const LIMIT = 50, DAY = 86400, nowS = Math.floor(Date.now() / 1000);
      // Deadlines from two weeks before the last complete check on this browser (kept in Moodle's site storage,
      // so a long gap between clicks is covered), or from three months ago on the first click, to two months ahead.
      const last = Number(localStorage.getItem("taudo.checked")) || 0;
      const since = Math.max(nowS - 120 * DAY, Math.min(nowS - 14 * DAY, last ? last - 14 * DAY : nowS - 90 * DAY));
      const months = [], d = new Date(since * 1000), end = new Date(Date.now() + 60 * 86400000);
      // Midnight on the 1st, so a daylight saving change can't push the last month past `end`.
      d.setDate(1); d.setHours(0, 0, 0, 0);
      while (d <= end) { months.push([d.getFullYear(), d.getMonth() + 1]); d.setMonth(d.getMonth() + 1); }
      const monthViews = list => ajax(list.map(([y, m]) => ["core_calendar_get_calendar_monthly_view", {year: y, month: m, courseid: 1, day: 1}]));
      // Months past those that the calendar export has events in: a deadline can be far ahead (even by a typo in its year).
      const laterViews = async () => {
        try {
          const url = await link;
          if (!url) return [];
          const ics = await (await fetch(url, {credentials: "include"})).text(), later = new Map();
          for (const [, y, m, day, h, min] of ics.matchAll(/^DTSTART[^:\r\n]*:(\d{4})(\d\d)(\d\d)(?:T(\d\d)(\d\d))?/gm)) {
            const at = new Date(Date.UTC(y, m - 1, day, h || 0, min || 0));
            if (at >= d) later.set(at.getFullYear() * 12 + at.getMonth(), [at.getFullYear(), at.getMonth() + 1]);
          }
          return later.size ? await monthViews([...later.values()].slice(0, 12)) : [];
        } catch (e) { return []; }
      };
      // The to-do list, page by page (older overdue items can fill a page); stops after a few pages.
      const todoList = async () => {
        const evs = [];
        for (let page = 0; page < 6; page++) {
          const args = {timesortfrom: since, limitnum: LIMIT};
          if (evs.length) args.aftereventid = evs[evs.length - 1].id;
          const [r] = await ajax([["core_calendar_get_action_events_by_timesort", args]]);
          if (!r || r.error || !r.data) return null;
          const got = r.data.events || [];
          evs.push(...got);
          if (got.length < LIMIT) return {evs, full: false};
        }
        return {evs, full: true};
      };
      const [pending, views, later] = await Promise.all([todoList(), monthViews(months), laterViews()]);
      const events = [];
      for (const v of [...views, ...later]) {
        if (!v || v.error) continue;
        for (const w of v.data.weeks || []) for (const day of w.days || []) for (const e of day.events || []) {
          if (e.url) links[e.id] = e.url;
          if (e.url && e.modulename === "assign" && e.eventtype === "due") due[e.id] = Number(new URL(e.url).searchParams.get("id"));
          events.push(e);
        }
      }
      if (views.some(v => v && !v.error)) calendarCourses(new Set(events.map(e => (e.course && e.course.id) || e.courseid).filter(Boolean)));
      // Moodle stops a batch at its first error: a missing month only means fewer deadlines to check.
      if (!pending || !views.some(v => v && !v.error)) return;
      const pendingIDs = new Set(pending.evs.map(e => e.id));
      // A cut-off list may have dropped some of the deadlines due at its last moment: check only before it.
      const until = pending.full ? Math.max(...pending.evs.map(e => e.timesort || e.timestart)) : Infinity;
      const check = new Map();
      for (const e of events) {
        if (e.modulename === "assign" && e.eventtype === "due" && e.url && e.timestart >= since && e.timestart < until
            && !pendingIDs.has(e.id)) check.set(e.id, e.url);
      }
      const found = [...check.keys()].filter(id => known.has(id)), todo = [...check].filter(([id]) => !known.has(id));
      let failed = false;
      const worker = async () => {
        while (todo.length) {
          const [id, url] = todo.pop();
          try {
            const r = await fetch(url, {credentials: "include"});
            const html = await r.text();
            if (taudoIsSubmitted(html, userId, base)) found.push(id);
            // An error or login page says nothing about the submission.
            else if (!r.ok || !/\bsubmissionstatustable\b/.test(html)) failed = true;
          } catch (e) { failed = true; }
        }
      };
      await Promise.all([worker(), worker(), worker()]);
      submitted = found;
      // Next time, start from here (or from where a cut-off list ended), unless a month or a page didn't load.
      if (!failed && views.length === months.length && views.every(v => v && !v.error))
        localStorage.setItem("taudo.checked", String(Math.min(nowS, until)));
    } catch (e) {} finally { calendarCourses(null); }
  };
  // The calendar link. Moodle's export form needs only the session key and its form marker, so post it directly;
  // fall back to reading the form first if that didn't give a link.
  const exportLink = async () => {
    const find = html => { const m = html.match(/https?:\/\/[^"'<>\s]+calendar\/export_execute\.php\?[^"'<>\s]+/i); return m ? m[0].replace(/&amp;/g, "&") : null; };
    const post = async fields => {
      const fd = new URLSearchParams(fields);
      fd.set("events[exportevents]", "all"); fd.set("generateurl", "1");
      if (!fd.has("period[timeperiod]")) fd.set("period[timeperiod]", "recentupcoming");
      return find(await (await fetch(base + "/calendar/export.php", {method: "POST", credentials: "include",
        headers: {"Content-Type": "application/x-www-form-urlencoded"}, body: fd.toString()})).text());
    };
    try {
      const direct = await post({sesskey, _qf__core_calendar_export_form: "1", "period[timeperiod]": "custom"});
      if (direct) return direct;
      const doc = new DOMParser().parseFromString(await (await fetch(base + "/calendar/export.php", {credentials: "include"})).text(), "text/html");
      const form = doc.querySelector('form[action*="export.php"]') || doc.querySelector("form.mform");
      if (!form) return null;
      const fields = {};
      form.querySelectorAll('input[type="hidden"]').forEach(el => { if (el.name) fields[el.name] = el.value; });
      fields["period[timeperiod]"] = form.querySelector('input[name="period[timeperiod]"][value="custom"]') ? "custom" : "recentupcoming";
      return await post(fields);
    } catch (e) { return null; }
  };
  const link = timed("link", exportLink());
  const [, , exportURL] = await Promise.all([timed("panopto", panopto()), timed("submissions", submissions()), link]);
  // When no course answered, the errors may be Panopto's or Moodle's: they say nothing about the courses.
  try {
    localStorage.setItem("taudo.seen", JSON.stringify({user: userId, submitted: submitted || seen.submitted, noPanopto: hasPanopto ? noPanopto : seen.noPanopto}));
  } catch (e) {}
  return {exportURL, submitted, links, due, courses, pages, recordings, took};
}

// TAUdo takes up to 200 kB: past that, leave out the longest recording lists, then the biggest course pages
// (TAUdo keeps each course's last ones).
function taudoFit(payload) {
  const {recordings, pages} = payload;
  const big = Object.keys(recordings).sort((a, b) => recordings[b].length - recordings[a].length);
  while (big.length && new Blob([JSON.stringify(payload)]).size > 190000) delete recordings[big.shift()];
  const bigPages = Object.keys(pages).sort((a, b) => pages[b].items.length - pages[a].items.length);
  while (bigPages.length && new Blob([JSON.stringify(payload)]).size > 190000) delete pages[bigPages.shift()];
  return payload;
}
