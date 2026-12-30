"use strict";

// What both pages need. ICONS and APP_ICONS come from icons.js, which
// default.nix makes from the Linux bar's icons.

const $ = id => document.getElementById(id);
const send = message => window.webkit?.messageHandlers.bar?.postMessage(message);
addEventListener("error", event => send({ type: "log", text: `${event.message} (${event.filename?.split("/").at(-1)}:${event.lineno})` }));
const glyph = character => `<i class="g">${character}</i>`;
const svg = name => `<span class="svg">${ICONS[name] ?? ""}</span>`;
const still = matchMedia("(prefers-reduced-motion: reduce)");

const G = {
  alert: "\u{f0026}", bell: "\u{f009a}", bellOff: "\u{f009b}", bolt: "\u{f140b}", briefcase: "\uf0b1",
  check: "\u{f012c}", close: "\u{f0156}", timer: "\u{f051b}",
};

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

// Digits that roll to their new value.
function roll(node, text) {
  text = String(text);
  if (node.dataset.value === text) return;
  node.dataset.value = text;
  node.role = "img";
  node.ariaLabel = text;
  const characters = [...text];
  while (node.children.length < characters.length) node.prepend(element("span"));
  while (node.children.length > characters.length) node.firstChild.remove();
  characters.forEach((character, index) => {
    const cell = node.children[index];
    if (/\d/.test(character)) {
      if (cell.className !== "d") {
        cell.className = "d";
        cell.innerHTML = `<span>${[..."0123456789"].map(digit => `<i>${digit}</i>`).join("")}</span>`;
      }
      cell.firstChild.style.transform = `translateY(${-1.2 * character}em)`;
    } else {
      cell.className = "c";
      cell.textContent = character;
    }
  });
}

const dayText = date => new Intl.DateTimeFormat("en-GB", { weekday: "short", day: "numeric", month: "short" }).format(date).replace(",", "");
const timeText = date => new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit" }).format(date);

// "12:40", or "1:05:00" from an hour on, as the Linux bar writes it.
function countdown(milliseconds) {
  const seconds = Math.max(0, Math.ceil(milliseconds / 1000));
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor((seconds % 3600) / 60);
  const two = number => String(number).padStart(2, "0");
  return hours ? `${hours}:${two(minutes)}:${two(seconds % 60)}` : `${minutes}:${two(seconds % 60)}`;
}

// The strip shows the resting date and time; the sheet draws the same head on
// top of it and grows from there, so both use this.
const APPOINTMENT_SOON = 10 * 60000;

const head = {
  next: null,
  unread: 0,
  silent: false,

  // An appointment takes the place of the date from ten minutes before it
  // until five minutes after it has begun.
  announced(now = Date.now()) {
    const next = this.next;
    return next && now >= next.startMs - APPOINTMENT_SOON && now < Math.min(next.endMs, next.startMs + 5 * 60000) ? next : null;
  },

  build(node) {
    node.innerHTML = `<div><span class="date"></span><span class="date when"></span></div><div class="camera"></div><div><span class="time roll"></span><span class="unread" hidden></span></div>`;
  },

  draw(node) {
    const now = new Date();
    const soon = this.announced(now.getTime());
    const [date, when] = node.querySelectorAll(".date");
    const minutes = soon ? Math.ceil((soon.startMs - now) / 60000) : 0;
    date.textContent = soon ? soon.title : dayText(now);
    when.textContent = minutes > 0 ? `in ${minutes} min` : "now";
    when.hidden = !soon;
    date.classList.toggle("soon", !!soon);
    when.classList.toggle("soon", !!soon);
    roll(node.querySelector(".time"), timeText(now));
    const unread = node.querySelector(".unread");
    unread.hidden = !this.unread && !this.silent;
    unread.innerHTML = (this.silent ? glyph(G.bellOff) : "") + (this.unread || "");
  },

  // Both sides of the camera are as wide as the wider one needs, up to `most`.
  width(node, notch, most = 200) {
    const [left, , right] = node.children;
    // The padding on both sides and the gaps, and a little more: scrollWidth is
    // rounded, and half a point too few cuts the date off.
    const needs = side => [...side.children].filter(child => !child.hidden).reduce((sum, child) => sum + child.scrollWidth + 8, 26);
    if (!notch) return needs(left) + needs(right) - 17;
    return notch + 2 * Math.max(100, Math.min(most, Math.max(needs(left), needs(right))));
  },
};

function useScreen({ height, notch, notchHeight }) {
  const root = document.documentElement;
  root.style.setProperty("--bar", `${height}px`);
  root.style.setProperty("--notch", `${notch}px`);
  root.style.setProperty("--head", `${notch ? notchHeight : 30}px`);
  document.body.classList.toggle("no-notch", !notch);
}

// Runs `draw` now and at the start of every minute.
function everyMinute(draw) {
  draw();
  setTimeout(() => everyMinute(draw), 60000 - (Date.now() % 60000) + 20);
}
