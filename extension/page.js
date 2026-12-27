// A click on the TAUdo bookmark or the extension's button: gathers from Moodle behind a small badge, offers to download the
// files on a course page, and hands everything to `send` (false: it didn't get through).
async function taudoClick({cfg, base, strings, send}) {
  const cid = Number(cfg.courseId || 0);
  // Ask before the slow part, so the question doesn't wait for it.
  const wantDownload = /\/course\/view\.php$/.test(location.pathname) && cid > 1 && confirm(strings.ask);
  // A badge with TAUdo's logo while it works: the three circles light up in turn, and the check circle gets its
  // check when done. In a shadow root, so Moodle's styles can't reach it.
  const ui = (() => {
    const host = document.createElement("div");
    host.style.cssText = "all:initial;position:fixed;top:18px;left:50%;transform:translateX(-50%);z-index:2147483647";
    const root = host.attachShadow({mode: "open"});
    root.innerHTML = `<style>
      .b{display:flex;align-items:center;gap:12px;padding:10px 20px 10px 16px;border-radius:999px;background:#0d2b5c;color:#fff;
        font:500 14px/1.25 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;white-space:nowrap;
        box-shadow:0 12px 32px rgba(13,43,92,.35),0 2px 6px rgba(0,0,0,.18);
        opacity:0;transform:translateY(-14px) scale(.96);transition:opacity .25s,transform .4s cubic-bezier(.2,.9,.3,1.25)}
      .b.in{opacity:1;transform:none}
      svg{height:26px;width:auto;flex:none;overflow:visible}
      .p{fill:#fff;animation:pulse 1.2s ease-in-out infinite}
      .p2{animation-delay:.2s}.p3{animation-delay:.4s}
      @keyframes pulse{0%,100%{opacity:.28}45%{opacity:1}}
      .ck{fill:none;stroke:#0d2b5c;stroke-width:5.2;stroke-linecap:round;stroke-linejoin:round;stroke-dasharray:27;stroke-dashoffset:27}
      .done .p{animation:none;opacity:1}
      .done .ck{stroke-dashoffset:0;transition:stroke-dashoffset .45s .15s ease-out}
      .done .p1{transform-box:fill-box;transform-origin:center;animation:pop .5s ease-out}
      @keyframes pop{40%{transform:scale(1.18)}}
      @media (prefers-reduced-motion:reduce){.p{animation:none;opacity:1}.b{transition:opacity .2s}.done .p1{animation:none}}
    </style>
    <div class="b">
      <svg viewBox="476.8 -88.6 119 41.7" aria-hidden="true"><g transform="scale(1,-1)">
        <ellipse class="p p1" cx="496.1422" cy="67.752" rx="18.3725" ry="17.947"/>
        <path class="ck" d="M487.691 67.034L493.937 60.932L504.961 74.213"/>
        <path class="p p2" transform="translate(553.7148 70.1595)" d="m 0,0 c 0,8.568 -7.136,15.539 -15.908,15.539 -3.446,0 -6.705,-1.053 -9.459,-3.05 -6.724,-1.945 -11.378,-8.003 -11.378,-14.897 0,-6.894 4.655,-12.953 11.379,-14.898 2.753,-1.996 6.012,-3.048 9.458,-3.048 8.772,0 15.908,6.97 15.908,15.537 0,0.797 -0.065,1.605 -0.194,2.408 C -0.065,-1.605 0,-0.796 0,0 m -13.205,-11.258 c -0.836,-0.177 -1.69,-0.266 -2.548,-0.266 -5.617,0 -10.452,3.807 -11.668,9.115 1.216,5.31 6.051,9.117 11.668,9.117 0.858,0 1.712,-0.089 2.548,-0.266 2.648,-2.227 4.156,-5.424 4.156,-8.85 0,-3.426 -1.508,-6.623 -4.156,-8.85"/>
        <g class="p p3"><path transform="translate(589.4198 66.2591)" d="m 0,0 c -2.765,-6.337 -10.378,-9.346 -17.005,-6.723 -6.627,2.624 -9.758,9.887 -6.994,16.224 2.765,6.337 10.378,9.347 17.006,6.723 C -0.367,13.6 2.765,6.337 0,0 m 2.154,-0.853 c 3.255,7.463 -0.445,16.047 -8.249,19.137 -7.805,3.09 -16.803,-0.468 -20.058,-7.93 -3.256,-7.462 0.445,-16.047 8.25,-19.137 7.804,-3.09 16.801,0.468 20.057,7.93"/><path transform="translate(566.9156 56.8448)" d="m 0,0 c -4.358,5.441 -3.262,13.236 2.445,17.412 5.709,4.176 13.867,3.151 18.224,-2.29 C 25.026,9.682 23.931,1.886 18.224,-2.29 12.516,-6.466 4.357,-5.44 0,0 M -1.855,-1.357 C 3.276,-7.764 12.918,-8.976 19.64,-4.058 26.362,0.859 27.655,10.073 22.524,16.479 17.394,22.886 7.751,24.098 1.029,19.18 -5.692,14.263 -6.986,5.05 -1.855,-1.357"/><path transform="translate(569.6835 80.1447)" d="m 0,0 c 7.122,0.896 13.639,-3.889 14.559,-10.689 0.919,-6.799 -4.108,-13.038 -11.23,-13.934 -7.121,-0.896 -13.639,3.89 -14.559,10.689 C -12.149,-7.134 -7.121,-0.896 0,0 m -0.299,2.21 c -8.386,-1.055 -14.329,-8.428 -13.246,-16.435 1.083,-8.008 8.787,-13.664 17.173,-12.608 8.386,1.055 14.328,8.428 13.246,16.436 C 15.791,-2.39 8.088,3.266 -0.299,2.21"/></g>
      </g></svg>
      <span class="t"></span>
    </div>`;
    document.body.appendChild(host);
    const b = root.querySelector(".b"), t = root.querySelector(".t");
    b.dir = strings.dir;
    requestAnimationFrame(() => requestAnimationFrame(() => b.classList.add("in")));
    return {
      say: s => { t.textContent = s; },
      done: s => {
        t.textContent = s; b.classList.add("done");
        setTimeout(() => { b.classList.remove("in"); setTimeout(() => host.remove(), 450); }, 2400);
      },
    };
  })();
  ui.say(strings.gathering);
  const t0 = performance.now(), ajax = taudoAjax(base, cfg.sesskey);
  const {due, ...got} = await taudoGather({base, sesskey: cfg.sesskey, userId: cfg.userId});
  let download = null;
  if (wantDownload) {
    const save = (blob, name) => {
      const a = document.createElement("a");
      a.href = URL.createObjectURL(blob);
      a.download = "TAUdo__" + cid + "__" + name.replace(/[\/\\:]/g, "-");
      document.body.appendChild(a); a.click();
      setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 120000);
    };
    const name = ((document.querySelector(".page-header-headings h1") || document.querySelector("h1") || {}).textContent || document.title).trim();
    const sections = {};
    let count = 0;
    const whole = document.querySelector('[data-downloadcourse], a[href*="/course/downloadcontent.php"]');
    if (whole && cfg.courseContextId) {
      ui.say(strings.files.replace("{n}", 0).replace("{total}", "…"));
      try {
        const fd = new FormData(); fd.append("sesskey", cfg.sesskey);
        const r = await fetch(base + "/course/downloadcontent.php?contextid=" + cfg.courseContextId + "&download=1", {method: "POST", body: fd, credentials: "include"});
        if (r.ok && !/text\/html/.test(r.headers.get("content-type") || "")) { save(await r.blob(), "all__course.zip"); count = 1; }
      } catch (e) {}
    }
    if (!count) {
      const items = [];
      try {
        const [st] = await ajax([["core_courseformat_get_state", {courseid: cid}]]);
        if (st && !st.error) {
          const state = JSON.parse(st.data);
          const secs = {};
          for (const sec of state.section || []) { secs[sec.id] = sec.number; sections[sec.number] = sec.title || ""; }
          for (const cm of state.cm || []) {
            if (!cm.uservisible) continue;
            const n = secs[cm.sectionid] ?? cm.sectionnumber ?? 0;
            if (cm.module === "resource") items.push({u: base + "/mod/resource/view.php?id=" + cm.id + "&redirect=1", s: n});
            if (cm.module === "folder") items.push({u: base + "/mod/folder/download_folder.php?id=" + cm.id, s: n, zip: cm.name});
          }
        }
      } catch (e) {}
      if (!items.length) {
        document.querySelectorAll('li[data-for="cmitem"].modtype_resource, li[data-for="cmitem"].modtype_folder').forEach(li => {
          const sec = li.closest('[data-for="section"]'); const n = sec ? Number(sec.dataset.number || 0) : 0;
          const id = li.dataset.id; if (!id) return;
          if (li.classList.contains("modtype_resource")) items.push({u: base + "/mod/resource/view.php?id=" + id + "&redirect=1", s: n});
          else items.push({u: base + "/mod/folder/download_folder.php?id=" + id, s: n, zip: (li.querySelector("[data-activityname]") || {}).dataset?.activityname || "folder"});
        });
      }
      document.querySelectorAll('[data-for="section"]').forEach(sec => {
        const n = Number(sec.dataset.number || 0);
        if (sections[n] === undefined) sections[n] = ((sec.querySelector(".sectionname") || {}).textContent || "").trim();
      });
      document.querySelectorAll('a[href*="/pluginfile.php/"]').forEach(a => {
        if (!a.href.startsWith(base + "/")) return;
        const sec = a.closest('[data-for="section"]');
        items.push({u: a.href, s: sec ? Number(sec.dataset.number || 0) : 0});
      });
      const seen = new Set(), todo = items.filter(i => !seen.has(i.u) && seen.add(i.u));
      let done = 0, next = 0;
      const worker = async () => {
        while (next < todo.length) {
          const it = todo[next++];
          try {
            const r = await fetch(it.u, {credentials: "include"});
            const ct = r.headers.get("content-type") || "";
            if (r.ok && !/text\/html/.test(ct)) {
              const file = it.zip ? it.zip + ".zip" : decodeURIComponent(new URL(r.url).pathname.split("/").pop() || "file");
              save(await r.blob(), it.s + "__" + file); count++;
            }
          } catch (e) {}
          ui.say(strings.files.replace("{n}", ++done).replace("{total}", todo.length));
        }
      };
      await Promise.all([worker(), worker(), worker()]);
    }
    download = {courseID: cid, name, sections, count};
    got.took.download = Math.round(performance.now() - t0);
  }
  const sent = await send(taudoFit({v: TAUDO_VERSION, base, ...got, download}), due);
  ui.done(sent === false ? strings.failed : download ? strings.sent.replace("{n}", download.count)
    : got.submitted === null ? strings.noCheck : strings.done);
}
