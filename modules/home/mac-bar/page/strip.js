"use strict";

// The bar itself. mac-bar.m calls `bar`; what it is told is in state, by
// widget. Nodes are made once and changed in place, so that a change moves.
const bar = (() => {
  const state = {};
  let screen = { width: 1728, height: 38, notch: 185, notchHeight: 32 };
  let nextRun = 1;

  /* ---- What moves on its own ----
     A CSS animation without an end would draw at the display's own rate, 120
     times a second here; this goes 20 times, and only while an agent is there.
     On battery 10: measured on 30 December 2026, these dots were most of the
     bar's 10% of a processor core. */
  let pulse = 0;
  let pace = 0;
  function breathe() {
    const there = !still.matches && !!document.querySelector(".dot:is(.works, .calls)");
    const wanted = !there ? 0 : state.battery && !state.battery.charging ? 100 : 50;
    if (wanted === pace) return;
    clearInterval(pulse);
    pace = wanted;
    if (pace) pulse = setInterval(step, pace);
  }
  function step() {
    const time = performance.now() / 1000;
    document.querySelectorAll(".dot.works").forEach((dot, index) => {
      const breath = (1 - Math.cos(2 * Math.PI * (time / 2.6 + index * 0.17))) / 2;
      dot.style.transform = `scale(${1 - 0.36 * breath})`;
      dot.style.opacity = 1 - 0.42 * breath;
    });
    const call = (time / 2) % 1;
    for (const dot of document.querySelectorAll(".dot.calls")) {
      dot.style.setProperty("--reach", 1 + 1.3 * call);
      dot.style.setProperty("--fade", 1 - call);
    }
  }

  /* ---- Glass ----
     Reported while anything that changes a capsule's place is moving. */
  let reporting = false;
  let sent = "";
  function reportGlass() {
    const single = document.body.classList.contains("single");
    const nodes = single ? [] : [...document.querySelectorAll(".glass, .no-notch #island:not(.grown)")];
    const rects = nodes.map(node => {
      const { x, y, width, height } = node.getBoundingClientRect();
      return { x, y, width, height, radius: Math.min(15, width / 2) };
    }).filter(rect => rect.width > 2);
    const text = JSON.stringify(rects);
    if (text === sent) return;
    sent = text;
    send({ type: "glass", rects });
  }
  function moved() {
    fit();
    glide();
    if (reporting) return;
    reporting = true;
    const until = performance.now() + 800;
    const frame = () => {
      reportGlass();
      reporting = performance.now() < until && document.getAnimations().length > 0;
      if (reporting) return void requestAnimationFrame(frame);
      reportGlass();
      // What was closing took room until now.
      const tight = document.body.classList.contains("tight");
      fit();
      if (tight !== document.body.classList.contains("tight")) moved();
    };
    requestAnimationFrame(frame);
  }

  // With several warnings at once their words would run into the middle.
  function fit() {
    const right = $("right");
    const room = (screen.width - parseFloat($("island").style.width || 0)) / 2 - 14;
    document.body.classList.remove("tight");
    for (const node of document.querySelectorAll(".warning")) node.style.width = "";
    document.body.classList.toggle("tight", right.scrollWidth > room);
    // An appointment's name gives way after that.
    const most = screen.width / 2 - right.scrollWidth - 14 - screen.notch / 2;
    $("island").style.width = `${head.width($("head"), screen.notch, Math.min(200, most))}px`;
    // An automatic width does not animate.
    for (const node of document.querySelectorAll(".warning:not(.off)")) node.style.width = `${node.offsetWidth}px`;
  }

  /* ---- Left: workspaces with the logos of their programs ---- */
  const images = new Map(); // bundle id -> data URL, for programs without an outline icon
  const asked = new Set();
  function logo(app) {
    if (APP_ICONS[app.id]) return ICONS[APP_ICONS[app.id]];
    if (images.has(app.id)) return `<img src="${images.get(app.id)}" alt="">`;
    if (!asked.has(app.id)) {
      asked.add(app.id);
      send({ type: "icons", ids: [app.id] });
    }
    return "<img alt=\"\">";
  }

  function drawSpaces() {
    const { spaces = [], single = false } = state.spaces ?? {};
    document.body.classList.toggle("single", single);
    const kept = new Set(spaces.map(space => space.id));
    for (const node of [...$("spaces").querySelectorAll(".space")]) if (!kept.has(node.dataset.id)) node.remove();
    for (const [index, space] of spaces.entries()) {
      let node = $("spaces").querySelector(`.space[data-id="${CSS.escape(space.id)}"]`);
      if (!node) {
        node = element("button", "space");
        node.type = "button";
        node.dataset.id = space.id;
        node.ariaLabel = `Workspace ${space.id}`;
        node.append(element("span", "n", space.id), element("span", "logos"));
        node.onclick = () => send({ type: "run", id: `s${nextRun++}`, command: ["spaces", "go", space.id] });
      }
      // The glide is the first child.
      if ($("spaces").children[index + 1] !== node) $("spaces").insertBefore(node, $("spaces").children[index + 1] ?? null);
      node.classList.toggle("on", space.visible);
      drawLogos(node.querySelector(".logos"), space);
    }
    moved();
  }

  function drawLogos(logos, space) {
    const wanted = new Set(space.apps.map(app => app.id));
    for (const slot of logos.querySelectorAll(".slot:not(.gone)")) {
      if (wanted.has(slot.dataset.app)) continue;
      slot.classList.add("gone");
      setTimeout(() => slot.remove(), 350);
    }
    for (const app of space.apps) {
      let slot = logos.querySelector(`.slot[data-app="${CSS.escape(app.id)}"]:not(.gone)`);
      if (!slot) {
        slot = element("span", "slot new");
        slot.dataset.app = app.id;
        slot.title = app.name;
        slot.innerHTML = logo(app);
        logos.append(slot);
        requestAnimationFrame(() => requestAnimationFrame(() => slot.classList.remove("new")));
      }
      slot.classList.toggle("focus", space.focused && app.focused);
      slot.classList.toggle("unread", app.unread);
    }
  }

  function glide() {
    const on = $("spaces").querySelector(".space.on");
    const mark = $("spaces").querySelector(".glide");
    mark.hidden = !on;
    if (!on) return;
    mark.style.left = `${on.offsetLeft}px`;
    mark.style.width = `${on.offsetWidth}px`;
  }
  new ResizeObserver(moved).observe($("spaces"));

  /* ---- Right: capsules. Each .hit is a click target with its own panel. ---- */
  const hit = (name, label, html, extra = "") => `<button type="button" class="hit ${extra}" data-widget="${name}" aria-label="${label}">${html}</button>`;
  const capsule = (hue, html, extra = "") => `<div class="cap glass ${hue} ${extra}">${html}</div>`;
  const swap = (shape, digits) => `<span class="swap"><span class="shape"><span>${shape}</span></span><span class="digits"><span>${digits}</span></span></span>`;
  const warning = name => capsule("", hit(name, name, `${glyph(G.alert)}<span class="word"></span>`), "warning off");
  $("right").innerHTML = [
    warning("homelab"),
    warning("backup"),
    warning("upgrade"),
    capsule("blue",
      hit("herdr", "Agents", `<i class="g pi">π</i>${swap(`<span class="dots"></span>`, `<span class="roll" id="working"></span><b class="pill" id="blocked"></b>`)}`)
      + hit("timers", "Timers", `<svg class="ring" viewBox="0 0 16 16" width="16" height="16"><circle cx="8" cy="8" r="6"/><circle cx="8" cy="8" r="6" pathLength="100"/></svg><span class="roll" id="left"></span>`)),
    capsule("mauve", hit("ai", "AI limits", "")),
    capsule("green",
      hit("todos", "Tasks", `${glyph(G.check)}<span class="roll" id="today"></span><b class="pill" id="overdue"></b>`)
      + hit("work", "Work tasks", `${glyph(G.briefcase)}<span class="roll" id="work"></span>`)),
    capsule("plain", hit("battery", "Battery", `<svg class="battery" viewBox="0 0 22 12" width="22" height="12"><rect x=".75" y=".75" width="18" height="10.5" rx="3" fill="none" stroke="currentColor" stroke-width="1.2" opacity=".55"/><path d="M20.7 4v4" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" opacity=".55"/><rect class="charge" x="2.6" y="2.6" width="14.3" height="6.8" rx="1.4" fill="currentColor"/><path class="bolt" d="M10.6 1.2 6.4 6.6h3L8.6 10.8l4.4-5.4H9.9z" fill="currentColor" stroke-width="1.1" stroke-linejoin="round" paint-order="stroke"/></svg>${swap("", `<span class="percent"><span class="roll" id="charge"></span>%</span>`)}`, "lone")),
  ].join("");
  const button = name => document.querySelector(`.hit[data-widget="${name}"]`);
  const pill = (node, count) => {
    node.classList.toggle("shown", count > 0);
    if (count > 0) node.textContent = count;
  };
  // A capsule goes with the last of its items.
  const showButton = (name, shown) => {
    button(name).hidden = !shown;
    const home = button(name).parentElement;
    home.hidden = [...home.children].every(child => child.hidden);
  };

  const DOTS = 7; // more stop being countable; the number says the rest
  let celebration = 0;
  function drawAgents() {
    const { working = 0, blocked = 0 } = state.herdr ?? {};
    const dots = document.querySelector(".dots");
    const shown = Math.min(DOTS, working + blocked);
    const kinds = Array.from({ length: shown }, (_, index) => index < blocked ? "calls" : "works");
    if (!shown && !celebration) kinds.push("none");
    const text = kinds.join() + (working + blocked - shown);
    if (dots.dataset.kinds !== text) {
      dots.dataset.kinds = text;
      for (const node of dots.querySelectorAll(".dot:not(.done), .more")) node.remove();
      dots.prepend(...kinds.map(kind => element("span", `dot ${kind}`)));
      if (working + blocked > shown) dots.append(element("span", "more", `+${working + blocked - shown}`));
    }
    button("herdr").style.opacity = state.herdr ? "" : 0.5;
    roll($("working"), working);
    pill($("blocked"), blocked);
    breathe();
  }
  function celebrate() {
    const dots = document.querySelector(".dots");
    clearTimeout(celebration);
    let done = dots.querySelector(".done");
    if (!done) {
      done = element("span", "dot done");
      dots.append(done);
      requestAnimationFrame(() => requestAnimationFrame(() => done.classList.add("shown")));
    }
    celebration = setTimeout(() => {
      celebration = 0;
      done.classList.remove("shown");
      setTimeout(() => { done.remove(); drawAgents(); moved(); }, 340);
    }, 1600);
    drawAgents();
  }

  let ticking = 0;
  function drawTimers() {
    const now = Date.now();
    const running = (state.timers?.timers ?? []).map(timer => ({ ...timer, left: timer.paused ? timer.remainingMs : timer.deadlineMs - now }));
    const next = running.filter(timer => !timer.paused).sort((a, b) => a.left - b.left)[0] ?? running[0];
    showButton("timers", !!next);
    clearTimeout(ticking);
    if (!next) return;
    button("timers").title = next.name;
    roll($("left"), countdown(next.left));
    button("timers").querySelector("circle + circle").style.strokeDasharray = `${100 * Math.max(0, Math.min(1, next.left / next.durationMs))} 100`;
    if (!next.paused) ticking = setTimeout(drawTimers, next.left > 0 ? next.left % 1000 + 5 : 1000);
  }

  const LOGOS = { "openai-codex": "openai", anthropic: "anthropic" };
  function drawLimits() {
    const { accounts = [], stale = false } = state.ai ?? {};
    showButton("ai", accounts.length > 0);
    const home = button("ai");
    const shape = accounts.map(account => `${account.provider}:${account.limits.length}`).join();
    if (home.dataset.shape !== shape) {
      home.dataset.shape = shape;
      home.innerHTML = accounts.map(account => `<span class="account">${svg(LOGOS[account.provider])}${swap(
        `<span class="bars">${account.limits.map(() => `<span class="gauge"><span></span><i></i></span>`).join("")}</span>`,
        account.limits.map(() => `<span class="percent"><span class="roll"></span>%</span>`).join(""))}</span>`).join("");
    }
    accounts.forEach((account, index) => {
      const node = home.children[index];
      node.classList.toggle("stale", stale);
      account.limits.forEach((limit, at) => {
        const time = 100 * Math.max(0, Math.min(1, (limit.resetsAt - Date.now()) / limit.spanMs));
        const gauge = node.querySelectorAll(".gauge")[at];
        const percent = node.querySelectorAll(".percent")[at];
        gauge.classList.toggle("alert", limit.left <= 10);
        gauge.classList.toggle("warn", limit.left > 10 && limit.left < time);
        gauge.firstElementChild.style.width = `${limit.left}%`;
        gauge.lastElementChild.style.left = `${time}%`;
        gauge.lastElementChild.hidden = !limit.resetsAt;
        percent.classList.toggle("alert", limit.left <= 10);
        roll(percent.firstElementChild, Math.round(limit.left));
      });
    });
  }

  function drawTasks() {
    showButton("todos", !!state.todos);
    if (state.todos) {
      roll($("today"), state.todos.today);
      pill($("overdue"), state.todos.overdue);
      button("todos").style.opacity = state.todos.stale ? 0.55 : "";
    }
    showButton("work", !!state.work);
    if (state.work) {
      roll($("work"), state.work.count);
      button("work").style.opacity = state.work.stale ? 0.55 : "";
    }
  }

  function drawBattery() {
    showButton("battery", !!state.battery);
    if (!state.battery) return;
    const { percent, charging } = state.battery;
    const node = button("battery");
    // The colours of macOS, where yellow means Low Power Mode.
    node.querySelector(".battery").classList.toggle("saving", !!screen?.lowPower);
    node.querySelector(".battery").classList.toggle("low", percent <= 15 && !charging);
    node.querySelector(".charge").style.width = `${14.3 * percent / 100}px`;
    node.querySelector(".bolt").style.display = charging ? "" : "none";
    roll($("charge"), percent);
    breathe();
  }

  function drawWarning(name) {
    const shown = !!state[name];
    if (shown) button(name).querySelector(".word").textContent = state[name].text;
    button(name).parentElement.classList.toggle("off", !shown);
  }

  /* ---- Middle ---- */
  head.build($("head"));
  function drawHead() {
    head.draw($("head"));
    $("island").style.width = `${head.width($("head"), screen.notch)}px`; // what fit starts from
    moved();
  }

  const DRAW = {
    spaces: drawSpaces, herdr: drawAgents, timers: drawTimers, ai: drawLimits, todos: drawTasks, work: drawTasks, battery: drawBattery,
    clock() { head.next = state.clock?.next ?? null; drawHead(); },
    homelab: () => drawWarning("homelab"), backup: () => drawWarning("backup"), upgrade: () => drawWarning("upgrade"),
  };

  /* ---- Pointer ----
     A click opens the panel under the right edge of its capsule. */
  $("right").onclick = event => {
    const node = event.target.closest(".hit");
    if (node) open(node.dataset.widget);
  };
  // How far the capsule's right edge is from the display's; an item hidden
  // while it has nothing to count still opens from its key.
  function right(name) {
    const edge = button(name)?.parentElement.getBoundingClientRect().right;
    return edge ? screen.width - edge : 8;
  }
  const open = name => send({ type: "open", widget: name, right: right(name) });
  $("island").onclick = () => {
    const link = head.announced()?.link;
    if (link) send({ type: "run", id: `s${nextRun++}`, command: ["clock", "open", link] });
    else send({ type: "open", widget: "clock", right: 0 });
  };
  document.oncontextmenu = event => {
    event.preventDefault();
    if (event.target.closest("#island")) send({ type: "open", widget: "clock", right: 0 });
  };

  everyMinute(() => { drawHead(); drawLimits(); });
  document.fonts.ready.then(() => { drawHead(); moved(); });
  for (const name of Object.keys(DRAW)) DRAW[name]();

  return {
    receive(line) {
      const message = JSON.parse(line);
      if (message.notify?.tone === "good" && message.notify.mark === "π") celebrate();
      if (!message.widget || !(message.widget in DRAW)) return;
      state[message.widget] = message.bar;
      DRAW[message.widget]();
      moved();
    },
    // Sent again after the Mac wakes, when the clock and the countdown are behind.
    screen(measures) {
      screen = measures;
      useScreen(measures);
      drawHead();
      drawTimers();
      drawLimits();
      drawBattery();
    },
    hover(x, y) {
      const under = x === null ? null : document.elementFromPoint(x, y)?.closest(".hit, .space");
      for (const node of document.querySelectorAll(".hover")) if (node !== under) node.classList.remove("hover");
      under?.classList.add("hover");
    },
    right,
    opened(name) {
      for (const node of document.querySelectorAll(".hit")) node.classList.toggle("num", node.dataset.widget === name);
      moved();
    },
    icon(id, url) {
      images.set(id, url);
      for (const image of document.querySelectorAll(`.slot[data-app="${CSS.escape(id)}"] img`)) image.src = url;
    },
    told({ unread, silent, grown }) {
      head.unread = unread;
      head.silent = silent;
      $("island").classList.toggle("grown", grown);
      drawHead();
    },
  };
})();

send({ type: "ready" });
