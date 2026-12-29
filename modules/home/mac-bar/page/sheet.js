"use strict";

// What opens from the bar: a panel under its capsule, or the island, which
// grows out of the notch with notifications or the calendar.

// Draws what bar-backends/panels.py describes; its docstring lists the fields.
const panel = (() => {
  let model = {};
  let selected = null; // row id
  let rows = new Map(); // row id -> its element, in display order
  let headings = new Map(); // section title -> its element
  let drawnField = "";
  let shownMonth = ""; // yyyy-mm, of the calendar
  let picked = ""; // yyyy-mm-dd, or none
  let runs = new Map(); // run number -> {rowId, fromField, command}
  let nextRun = 1;

  function button(className, label, text) {
    const node = element("button", className, text);
    node.type = "button";
    node.title = label;
    node.setAttribute("aria-label", label);
    return node;
  }

  const tone = name => `tone-${name ?? "text"}`;

  function setText(id, text, toneName) {
    $(id).textContent = text ?? "";
    $(id).hidden = !text;
    if (toneName) $(id).className = tone(toneName);
  }

  function run(command, { rowId = null, closes = false, fromField = false } = {}) {
    // A second Enter or click while the first is still under way: Notion
    // takes seconds, and would get the task twice.
    const same = JSON.stringify(command);
    if ([...runs.values()].some(run => JSON.stringify(run.command) === same)) return;
    const id = `p${nextRun++}`;
    runs.set(id, { rowId, fromField, command });
    setText("error", "");
    markRunning();
    $("input").focus(); // a button took it; no-op while the form is hidden
    send({ type: "run", id, command });
    if (closes) sheet.close();
  }

  function markRunning() {
    const running = new Set([...runs.values()].map(({ rowId }) => rowId));
    for (const [id, node] of rows) node.classList.toggle("running", running.has(id));
  }

  const runRow = row => row.command && run(row.command, { rowId: row.id, closes: row.closes });

  // What a row is made of, without the texts that change while it is shown.
  // A row of the same shape keeps its element, and `place` moves only what
  // is out of place: a node taken out between press and release loses the
  // click, and a countdown redraws its row every second.
  const shape = row => JSON.stringify({ ...row, title: 0, detail: !!row.detail, meta: !!row.meta, fraction: row.fraction !== undefined });

  function buildRow(row) {
    const node = element("div", "row");
    node.shape = shape(row);
    if (row.check) {
      const check = button(`check ${tone(row.tone)}`, row.check.label);
      check.setAttribute("role", "checkbox");
      check.setAttribute("aria-checked", !!row.check.done);
      check.append(element("span", "", "󰄬"));
      check.onclick = () => run(node.row.check.command, { rowId: row.id });
      node.append(check);
    }
    if (row.icon) node.append(element("span", `icon ${tone(row.tone)}`, row.icon));

    const main = row.command ? button("main", row.label ?? row.title) : element("div", "main");
    if (row.command) main.onclick = () => runRow(node.row);
    main.append(element("div", "title"));
    if (row.meta) main.append(element("div", `meta ${tone(row.tone)}`));
    if (row.fraction !== undefined) {
      const meter = element("div", `meter ${tone(row.tone)}`);
      meter.append(element("i"));
      main.append(meter);
    }
    if (row.detail) main.append(element("div", `detail ${tone(row.detailTone ?? "subdued")}${row.detailLines > 1 ? " tall" : ""}`));
    node.append(main);

    for (const { icon, label, tone: name } of row.buttons ?? []) {
      const extra = button(`glyph ${tone(name ?? "subdued")}`, label, icon);
      const index = node.querySelectorAll(".glyph").length;
      extra.onclick = () => run(node.row.buttons[index].command, { rowId: row.id });
      node.append(extra);
    }
    return node;
  }

  function drawRow(row) {
    let node = rows.get(row.id);
    if (!node || node.shape !== shape(row)) node = buildRow(row);
    node.row = row;
    node.querySelector(".title").textContent = row.title;
    if (row.meta) node.querySelector(".meta").textContent = row.meta;
    if (row.detail) node.querySelector(".detail").textContent = row.detail;
    if (row.fraction !== undefined) node.querySelector(".meter i").style.width = `${100 * row.fraction}%`;
    return node;
  }

  function drawHeading(section, note) {
    let node = headings.get(section.title);
    if (!node) {
      node = element("h2");
      node.append(element("div"), element("span"));
    }
    node.className = tone(section.tone ?? "subdued");
    node.firstChild.textContent = section.title;
    node.lastChild.textContent = note ?? "";
    return node;
  }

  function place(parent, nodes) {
    const kept = new Set(nodes);
    for (const child of [...parent.children]) if (!kept.has(child)) child.remove();
    nodes.forEach((node, index) => {
      if (parent.children[index] !== node) parent.insertBefore(node, parent.children[index] ?? null);
    });
  }

  function drawField(field) {
    const text = JSON.stringify(field ?? null);
    if (text === drawnField) return;
    drawnField = text;
    $("form").hidden = !field;
    $("input").placeholder = field?.placeholder ?? "";
    $("input").setAttribute("aria-label", field?.placeholder ?? "");
    setText("submit", field?.button);
    const presets = field?.presets ?? [];
    $("presets").hidden = !presets.length;
    $("presets").replaceChildren(...presets.map(preset => {
      const node = button("", `${field.button} ${preset}`, preset);
      node.onclick = () => run([...field.command, preset]);
      return node;
    }));
  }

  // Days are handled as yyyy-mm-dd in UTC, away from clock changes.
  const MONTHS = "January February March April May June July August September October November December".split(" ");
  const WEEKDAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
  const dayAt = (day, by) => new Date(Date.parse(`${day}T00:00Z`) + by * 86400000).toISOString().slice(0, 10);
  const weekday = day => (new Date(`${day}T00:00Z`).getUTCDay() + 6) % 7;
  const monthAt = (month, by) => {
    const index = Number(month.slice(0, 4)) * 12 + Number(month.slice(5)) - 1 + by;
    return `${Math.floor(index / 12)}-${String((index % 12) + 1).padStart(2, "0")}`;
  };

  function drawCalendar() {
    const calendar = model.calendar;
    $("calendar").hidden = !calendar;
    if (!calendar) return;
    shownMonth ||= calendar.today.slice(0, 7);
    $("monthName").textContent = `${MONTHS[Number(shownMonth.slice(5)) - 1]} ${shownMonth.slice(0, 4)}`;
    $("earlier").disabled = shownMonth <= calendar.first;
    $("later").disabled = shownMonth >= calendar.last;
    const dated = new Set((model.sections ?? []).map(section => section.date));
    const start = dayAt(`${shownMonth}-01`, -weekday(`${shownMonth}-01`));
    [...$("days").children].forEach((node, index) => {
      const day = dayAt(start, index);
      node.day = day;
      node.textContent = Number(day.slice(8));
      node.classList.toggle("other", day.slice(0, 7) !== shownMonth);
      node.classList.toggle("today", day === calendar.today);
      node.classList.toggle("picked", day === picked);
      node.classList.toggle("marked", dated.has(day));
    });
  }

  // Picks a day, or with "" goes back to today and what comes up.
  function pick(day) {
    const { today, first, last } = model.calendar;
    if (day && (day.slice(0, 7) < first || day.slice(0, 7) > last)) return;
    picked = day;
    shownMonth = (day || today).slice(0, 7);
    $("list").scrollTop = 0;
    draw();
  }

  function turnMonth(by) {
    const month = monthAt(shownMonth, by);
    if (month < model.calendar.first || month > model.calendar.last) return;
    shownMonth = month;
    draw();
  }

  const dayText = day => `${WEEKDAYS[weekday(day)]} ${Number(day.slice(8))} ${MONTHS[Number(day.slice(5, 7)) - 1].slice(0, 3)}`;

  function listed(section) {
    if (!model.calendar) return true;
    if (picked) return section.date === picked;
    return section.date >= model.calendar.today && section.date <= model.calendar.until;
  }

  const fold = text => text.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();

  function matches(row, words) {
    if (!words.length) return !row.hidden || !!picked;
    const text = fold([row.title, row.detail, row.meta, row.keywords].filter(Boolean).join(" "));
    return words.every(word => text.includes(word));
  }

  function draw() {
    $("card").classList.toggle("wide", !!model.wide);
    setText("title", model.title);
    setText("status", model.status, model.tone ?? "subdued");
    $("refresh").hidden = !model.refresh;

    drawCalendar();
    drawWeather();
    drawField(model.input ?? (model.search && { placeholder: model.search }));

    $("lines").hidden = !model.lines?.length;
    $("lines").replaceChildren(...(model.lines ?? []).map(line => element("p", tone(line.tone), line.text)));

    const words = model.search ? fold($("input").value).split(/\s+/).filter(Boolean) : [];
    const drawn = new Map();
    const drawnHeadings = new Map();
    const nodes = [];
    for (const section of (model.sections ?? []).filter(listed)) {
      const visible = section.rows.filter(row => matches(row, words));
      if (!visible.length) continue;
      if (section.title) {
        const heading = drawHeading(section, words.length ? visible.length : section.note);
        drawnHeadings.set(section.title, heading);
        nodes.push(heading);
      }
      for (const row of visible) {
        drawn.set(row.id, drawRow(row));
        nodes.push(drawn.get(row.id));
      }
    }
    rows = drawn;
    headings = drawnHeadings;
    place($("list"), nodes);
    $("list").hidden = !drawn.size;

    setText("empty", drawn.size ? "" : words.length ? "Nothing matches" : picked ? `Nothing on ${dayText(picked)}` : model.empty);
    setText("footer", words.length ? "" : model.footer);
    select(rows.has(selected) ? selected : words.length ? rows.keys().next().value : null);
    markRunning();
  }

  function select(id, scroll = false) {
    rows.get(selected)?.classList.remove("selected");
    selected = id ?? null;
    const node = rows.get(selected);
    node?.classList.add("selected");
    if (scroll) node?.scrollIntoView({ block: "nearest" });
  }

  function step(by) {
    const ids = [...rows.keys()].filter(id => rows.get(id).row.command);
    if (!ids.length) return;
    const at = ids.indexOf(selected);
    select(ids[at < 0 ? (by > 0 ? 0 : ids.length - 1) : (at + by + ids.length) % ids.length], true);
  }

  $("form").onsubmit = event => {
    event.preventDefault();
    const text = $("input").value.trim();
    if (model.input && text) run([...model.input.command, text], { fromField: true });
    else if (selected) runRow(rows.get(selected).row);
  };
  $("input").oninput = () => {
    if (!model.search) return;
    selected = null;
    $("list").scrollTop = 0;
    draw();
  };
  $("refresh").onclick = () => run(model.refresh);
  $("earlier").onclick = () => turnMonth(-1);
  $("later").onclick = () => turnMonth(1);
  $("monthName").onclick = () => pick("");
  $("weekdays").append(...WEEKDAYS.map(name => element("span", "", name.slice(0, 2))));
  for (let index = 0; index < 42; index++) {
    const node = element("button");
    node.type = "button";
    node.onclick = () => pick(node.day === picked ? "" : node.day);
    $("days").append(node);
  }
  // The pointer and the arrow keys move one highlight, not two.
  $("list").onmousemove = () => select(null);

  const DAY_KEYS = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 };
  document.onkeydown = event => {
    const control = event.ctrlKey && !event.metaKey && !event.altKey;
    if (!sheet.opened) return;
    if (event.key === "Escape") sheet.close();
    else if (model.calendar && event.key in DAY_KEYS) pick(dayAt(picked || model.calendar.today, DAY_KEYS[event.key]));
    else if (model.calendar && (event.key === "PageUp" || event.key === "PageDown")) turnMonth(event.key === "PageUp" ? -1 : 1);
    else if (model.calendar && event.key === "Home") pick("");
    else if (event.key === "ArrowDown" || (control && event.key === "n")) step(1);
    else if (event.key === "ArrowUp" || (control && event.key === "p")) step(-1);
    else if (event.key === "Enter" && selected && document.activeElement === document.body) runRow(rows.get(selected).row);
    else return;
    event.preventDefault();
  };
  // Pressing anything but the field leaves the keyboard in it. The list keeps
  // the default because its scroll bar needs it.
  document.onmousedown = event => {
    if (event.target === document.body || event.target === document.documentElement) sheet.close();
    if (event.target !== $("list") && !event.target.closest("#input, #lines, #past")) event.preventDefault();
  };
  document.oncontextmenu = event => event.preventDefault();

  // The link is what Open-Meteo's licence asks for.
  function drawWeather() {
    const text = model.weather?.text;
    $("weather").hidden = !text;
    if (!text) return;
    const credit = button("", "Open-Meteo.com", "Weather data by Open-Meteo.com, CC BY 4.0");
    credit.onclick = () => run(["clock", "open", "https://open-meteo.com/"], { closes: true });
    $("weather").replaceChildren(element("p", "", text), credit);
  }

  return {
    show(shown) {
      model = shown ?? { title: "Loading…" };
      selected = null;
      picked = shownMonth = "";
      runs.clear();
      $("input").value = "";
      setText("error", "");
      draw();
      $("list").scrollTop = 0;
      if (!$("form").hidden) $("input").focus();
      else document.activeElement?.blur();
    },
    update(shown) {
      model = shown;
      const fieldless = $("form").hidden;
      draw();
      // Opened before its contents were first published.
      if (fieldless) $("input").focus();
    },
    finished(id, error) {
      const finished = runs.get(id);
      if (!finished) return; // the panel was opened anew since
      runs.delete(id);
      markRunning();
      setText("error", error);
      // Unless something else has been typed since.
      if (!error && finished.fromField && $("input").value.trim() === finished.command.at(-1)) $("input").value = "";
    },
  };
})();

// Notifications: the bar's own, as macOS keeps those of other programs to
// itself. New ones show for a while; all stay in the history until cleared.
const notes = (() => {
  const SHOWN = 3;
  const KEPT = 50;
  let shown = []; // newest first
  let past = [];
  let waiting = []; // came while a panel was open
  let nextRun = 1;
  let ran = new Set();

  function build(note, { life = false, actions = true } = {}) {
    const node = element("article", `note ${note.tone ?? "accent"}`);
    const inner = element("div");
    const mark = element("span", "mark");
    mark.append(element("i", "g", note.mark ?? note.glyph ?? G.bell));
    const what = element("div", "what");
    what.append(element("small", "", note.app), element("strong", "", note.title));
    if (note.text) what.append(element("p", "", note.text));
    if (actions && note.actions?.length) {
      const row = element("div", "actions");
      for (const action of note.actions) {
        const button = element("button", "", action.label);
        button.type = "button";
        button.onclick = event => {
          event.stopPropagation();
          act(note, action);
        };
        row.append(button);
      }
      what.append(row);
    }
    // Anywhere on it does the first thing it offers.
    what.onclick = mark.onclick = () => act(note, note.actions?.[0]);
    const dismiss = element("button", "dismiss", G.close);
    dismiss.type = "button";
    dismiss.ariaLabel = "Dismiss";
    dismiss.onclick = () => remove(note);
    inner.append(mark, what, dismiss);
    if (life) {
      const left = element("span", "life");
      left.onanimationend = () => leave(note, true);
      inner.append(left);
    }
    node.append(inner);
    return node;
  }

  function act(note, action) {
    if (action?.command) {
      const id = `n${nextRun++}`;
      ran.add(id);
      send({ type: "run", id, command: action.command });
    }
    past = past.filter(other => other !== note);
    leave(note, false);
    if (sheet.opened === "clock") sheet.close();
  }

  function remove(note) {
    past = past.filter(other => other !== note);
    leave(note, false);
    drawPast();
  }

  function leave(note, unread) {
    if (!shown.includes(note)) return;
    shown = shown.filter(other => other !== note);
    if (unread) head.unread++;
    note.node.classList.add("gone");
    setTimeout(() => note.node.remove(), 360);
    if (shown.length) sheet.size();
    else sheet.shrink();
    sheet.tell();
  }

  function show(note) {
    note.node = build(note, { life: !note.stays });
    note.node.classList.add("new");
    $("notes").prepend(note.node);
    shown.unshift(note);
    if (shown.length > SHOWN) leave(shown.at(-1), true);
    sheet.grow("notes");
    requestAnimationFrame(() => requestAnimationFrame(() => note.node.classList.remove("new")));
  }

  function add(note) {
    past = [note, ...past].slice(0, KEPT);
    if (note.sound && !head.silent) send({ type: "sound" });
    if (sheet.opened === "clock") return drawPast();
    if (head.silent && !note.stays) {
      head.unread++;
      return sheet.tell();
    }
    if (sheet.opened) waiting.push(note);
    else show(note);
  }

  function drawPast() {
    $("past").replaceChildren(...(past.length
      ? past.map(note => build(note, { actions: false }))
      : [element("p", "none", "Nothing new. Finished agents, timers and failed jobs show up here.")]));
    $("clear").disabled = !past.length;
    $("silent").ariaPressed = head.silent;
  }

  $("silent").onclick = () => {
    head.silent = !head.silent;
    drawPast();
    sheet.tell();
  };
  $("clear").onclick = () => {
    past = [];
    drawPast();
  };

  return {
    add,
    drawPast,
    // How tall they are once those that come and go have done so.
    get height() { return shown.reduce((sum, note) => sum + note.node.firstElementChild.scrollHeight, 0); },
    // Opening the calendar reads everything.
    read() {
      for (const note of shown) note.node.remove();
      shown = [];
      waiting = [];
      head.unread = 0;
    },
    // A panel takes the window; what is still shown comes back after it.
    suspend() {
      for (const note of shown) note.node.remove();
      waiting = [...shown.reverse(), ...waiting];
      shown = [];
    },
    release() {
      const held = waiting;
      waiting = [];
      held.forEach(show);
    },
    hold(under) { $("notes").classList.toggle("held", under); },
    finished(id, error) {
      if (ran.delete(id) || id.startsWith("s")) {
        if (error) add({ app: "Bar", title: "That did not work", text: error, tone: "alert" });
        return true;
      }
      return false;
    },
  };
})();

// The one window behind both. The window itself is only placed; what moves,
// moves inside it, so it is as large as the larger of before and after.
const sheet = (() => {
  const MARGIN = 28; // for the shadow; look at #card in sheet.html
  const MOTION = 560;
  const WIDTH = { notes: 430, clock: 800 };
  const models = {};
  let screen = { width: 1728, height: 38, notch: 185, notchHeight: 32, maxHeight: 700 };
  let opened = null; // the panel, "clock" being the calendar in the island
  let island = null; // "notes" or "clock" while it is grown
  let edge = 8;
  let placed = null;
  let settling = 0;

  const top = () => screen.notch ? 0 : (screen.height - 30) / 2;
  const headHeight = () => screen.notch ? screen.notchHeight : 30;

  function place(wanted, keyboard) {
    clearTimeout(settling);
    const same = placed && placed.x === wanted.x && placed.y === wanted.y && placed.width === wanted.width;
    const now = same && placed.height > wanted.height ? placed : wanted;
    put(now, keyboard);
    if (now !== wanted) settling = setTimeout(() => put(wanted, keyboard), MOTION);
  }
  function put(frame, keyboard) {
    const text = JSON.stringify({ ...frame, keyboard });
    if (placed?.text === text) return;
    placed = { ...frame, text };
    send({ type: "place", ...frame, keyboard });
  }

  function hide() {
    clearTimeout(settling);
    placed = null;
    $("island").hidden = $("card").hidden = true;
    send({ type: "hide" });
  }

  /* ---- A panel under its capsule ---- */
  function placeCard() {
    if (!opened || opened === "clock") return;
    const card = $("card");
    const width = card.offsetWidth;
    const right = Math.max(8, Math.min(edge, screen.width - width - 8));
    place({ x: screen.width - right - width - MARGIN, y: screen.height, width: width + 2 * MARGIN, height: card.offsetHeight + 5 + MARGIN }, true);
  }
  new ResizeObserver(placeCard).observe($("card"));

  function openCard(name) {
    const card = $("card");
    document.body.append(card);
    card.classList.remove("plain");
    card.hidden = false;
    card.style.maxHeight = `${Math.min(640, screen.maxHeight - 5)}px`;
    panel.show(models[name]);
    placeCard();
    if (!still.matches) {
      card.getAnimations().forEach(animation => animation.cancel());
      card.animate([{ clipPath: "inset(0 -28px 100% -28px round 18px)", translate: "0 -10px" }, { clipPath: "inset(0 -28px -28px -28px round 18px)", translate: "0 0" }],
        { duration: 320, easing: "cubic-bezier(.2,.9,.25,1)" });
    }
  }

  // The feed sends no line every second, so running timers count down here.
  let timers = [];
  let ticking = 0;
  function countDown() {
    clearTimeout(ticking);
    if (opened !== "timers" || !models.timers) return;
    const running = timers.filter(timer => !timer.paused);
    const rows = models.timers.sections.flatMap(section => section.rows);
    for (const { id, deadlineMs } of running) {
      const row = rows.find(row => row.id === id);
      if (row) row.detail = countdown(deadlineMs - Date.now());
    }
    panel.update(models.timers);
    const left = running.length ? running[0].deadlineMs - Date.now() : 0;
    if (running.length) ticking = setTimeout(countDown, left > 0 ? left % 1000 + 5 : 1000);
  }

  /* ---- The island ---- */
  function measure() {
    const width = Math.max(WIDTH[island], head.width($("head"), screen.notch));
    return { width, height: headHeight() + (island === "notes" ? notes.height : $("body").offsetHeight) };
  }
  function placeIsland({ width, height }) {
    place({ x: (screen.width - width) / 2 - MARGIN, y: 0, width: width + 2 * MARGIN, height: top() + height + MARGIN }, island === "clock");
  }
  function size() {
    if (!island) return;
    const wanted = measure();
    $("island").style.width = `${wanted.width}px`;
    $("island").style.height = `${wanted.height}px`;
    placeIsland(wanted);
  }
  new ResizeObserver(() => island === "clock" && $("island").classList.contains("grown") && size()).observe($("body"));

  function rest() {
    $("island").classList.remove("grown");
    $("island").style.width = `${head.width($("head"), screen.notch)}px`;
    $("island").style.height = `${headHeight()}px`;
  }

  function grow(kind) {
    const node = $("island");
    clearTimeout(shrinking);
    const from = island;
    island = kind;
    $("notes").hidden = kind !== "notes";
    $("centre").hidden = kind !== "clock";
    $("body").style.width = `${WIDTH[kind]}px`;
    node.hidden = false;
    if (from === kind) return size();
    if (!from) {
      // Starts as exactly what the strip shows there.
      node.style.transition = "none";
      head.draw($("head"));
      rest();
      node.getBoundingClientRect();
      node.style.transition = "";
      tell();
    }
    requestAnimationFrame(() => requestAnimationFrame(() => {
      if (island !== kind) return;
      node.classList.add("grown");
      size();
    }));
    // The window has to be there before anything can move in it.
    placeIsland(measure());
  }

  let shrinking = 0;
  function shrink() {
    if (!island) return;
    island = null;
    rest();
    clearTimeout(shrinking);
    shrinking = setTimeout(() => {
      if (!opened) hide();
      else $("island").hidden = true;
      tell();
    }, still.matches ? 0 : MOTION);
  }

  function tell() {
    head.draw($("head"));
    send({ type: "tell", unread: head.unread, silent: head.silent, grown: !!island || !$("island").hidden });
  }

  function open(name, right) {
    if (island === "notes") {
      // The window has to move, so the island does not wait to shrink.
      island = null;
      rest();
      $("island").hidden = true;
      placed = null;
    }
    opened = name;
    edge = right;
    notes.hold(false);
    if (name !== "clock") {
      notes.suspend();
      if (island) { island = null; rest(); $("island").hidden = true; }
      openCard(name);
      countDown();
      return tell();
    }
    notes.read();
    const card = $("card");
    card.classList.add("plain");
    card.hidden = false;
    card.style.maxHeight = `${Math.min(520, screen.maxHeight - 20)}px`;
    $("history").style.maxHeight = card.style.maxHeight;
    $("home").append(card);
    panel.show(models.clock);
    notes.drawPast();
    grow("clock");
  }

  function close() {
    if (!opened) return;
    const was = opened;
    opened = null;
    document.activeElement?.blur();
    send({ type: "closed" });
    if (was === "clock") shrink();
    else hide();
    notes.release();
    tell();
  }

  head.build($("head"));
  $("head").onclick = () => opened === "clock" ? close() : send({ type: "open", widget: "clock", right: 0 });
  everyMinute(() => head.draw($("head")));

  return {
    get opened() { return opened; },
    open, close, grow, shrink, size, tell,
    receive(message) {
      if (message.panel) models[message.widget] = message.panel;
      if (message.widget === "clock") {
        head.next = message.bar?.next ?? null;
        head.draw($("head"));
      }
      if (message.widget === "timers") {
        timers = message.bar?.timers ?? [];
        countDown();
      } else if (message.panel && message.widget === opened) {
        panel.update(message.panel);
      }
    },
    screen(measures) {
      screen = measures;
      useScreen(measures);
      head.draw($("head"));
      size();
      placeCard();
    },
  };
})();

const bar = {
  receive(line) {
    const message = JSON.parse(line);
    if (message.notify) notes.add(message.notify);
    else if (message.run !== undefined) notes.finished(message.run, message.error) || panel.finished(message.run, message.error);
    else sheet.receive(message);
  },
  screen: measures => sheet.screen(measures),
  open: (name, right) => sheet.open(name, right),
  close: () => sheet.close(),
  hover: (x, y) => notes.hold(x !== null && !!document.elementFromPoint(x, y)?.closest("#island")),
};

send({ type: "ready" });
// macOS may have ended the page before this one with the island still grown.
sheet.tell();
