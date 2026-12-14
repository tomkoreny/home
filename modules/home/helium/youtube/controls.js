// Also runs as a document-start page script in Search, without extension APIs.
(() => {
  function openShortAsVideo() {
    const id = /^\/shorts\/([\w-]{11})\/?$/.exec(location.pathname)?.[1];
    if (!id) return false;
    const url = new URL(location.href);
    url.pathname = "/watch";
    url.searchParams.set("v", id);
    location.replace(url);
    return true;
  }

  if (openShortAsVideo()) return;
  // YouTube also navigates between videos without loading a new document.
  window.navigation?.addEventListener("currententrychange", openShortAsVideo);

  const style = new CSSStyleSheet();
  style.replaceSync(`
    ytd-reel-shelf-renderer, ytd-reel-item-renderer,
    ytd-rich-shelf-renderer[is-shorts],
    :is(ytd-rich-section-renderer, grid-shelf-view-model):has(
      ytd-rich-shelf-renderer[is-shorts], ytm-shorts-lockup-view-model
    ),
    ytm-shorts-lockup-view-model, ytm-shorts-lockup-view-model-v2,
    :is(yt-lockup-view-model, ytd-rich-item-renderer):has(a[href^="/shorts/"]),
    :is(ytd-video-renderer, ytd-grid-video-renderer, ytd-compact-video-renderer):has(
      a:is(#thumbnail, #video-title)[href^="/shorts/"]
    ),
    :is(ytd-guide-entry-renderer, ytd-mini-guide-entry-renderer):has(
      a[title="Shorts"], a[href^="/shorts"]
    ),
    yt-tab-shape[tab-title="Shorts"], yt-chip-cloud-chip-renderer[data-hide-shorts] {
      display: none !important;
    }

    .yt-speed {
      display: inline-flex;
      align-self: center;
      flex: none;
      height: 40px;
      border-radius: 24px;
      background: rgb(0 0 0 / 42%);
    }
    .yt-speed[data-compact] {
      position: absolute;
      bottom: calc(100% + 16px);
      right: 0;
    }
    .yt-speed button {
      width: 34px;
      padding: 0;
      border: none;
      border-radius: inherit;
      background: transparent;
      color: #fff;
      font: inherit;
      font-size: 20px;
      line-height: 1;
      text-shadow: 0 1px 2px #000;
      cursor: pointer;
    }
    .yt-speed button:nth-child(2) {
      width: 46px;
      font-size: 14px;
      font-weight: 500;
      font-variant-numeric: tabular-nums;
    }
    .yt-speed button:hover { background: rgb(255 255 255 / 18%); }
    .yt-speed button:focus-visible { outline: 2px solid #fff; outline-offset: -2px; }
  `);
  document.adoptedStyleSheets.push(style);

  const group = document.createElement("div");
  group.className = "yt-speed";
  group.setAttribute("role", "group");
  group.setAttribute("aria-label", "Playback speed");
  const resize = new ResizeObserver(([entry]) => {
    group.toggleAttribute("data-compact", entry.contentRect.width < 700);
  });

  function video() {
    return document.querySelector("#movie_player video.html5-main-video");
  }

  function showSpeed(media) {
    reset.textContent = `${Number(media.playbackRate.toFixed(2))}×`;
  }

  function adjust(media, step) {
    media.playbackRate = step === 0 ? 1 : Math.max(0.25, Math.min(4, media.playbackRate + step));
  }

  function button(label, title, step) {
    const control = document.createElement("button");
    control.type = "button";
    control.textContent = label;
    control.title = title;
    control.setAttribute("aria-label", title);
    control.addEventListener("click", (event) => {
      event.stopPropagation();
      const media = video();
      if (media) adjust(media, step);
    });
    group.append(control);
    return control;
  }

  button("−", "Slower (<)", -0.25);
  const reset = button("1×", "Reset playback speed", 0);
  button("+", "Faster (>)", 0.25);
  group.addEventListener("dblclick", (event) => event.stopPropagation());

  function attach() {
    const media = video();
    if (!media) return;
    const bar = document.querySelector("#movie_player .ytp-chrome-controls");
    const time = bar?.querySelector(".ytp-time-display");
    if (!time) return;
    if (time.nextElementSibling !== group) {
      time.after(group);
      resize.disconnect();
      resize.observe(bar);
    }
    showSpeed(media);
  }

  function refresh() {
    if (openShortAsVideo()) return;
    // Search filter chips expose the label only as text, not an href or title.
    for (const chip of document.querySelectorAll("yt-chip-cloud-chip-renderer")) {
      chip.toggleAttribute("data-hide-shorts", chip.textContent.trim() === "Shorts");
    }
    attach();
  }
  document.addEventListener("yt-navigate-finish", refresh);
  document.addEventListener("DOMContentLoaded", refresh);
  window.addEventListener("load", refresh);
  document.addEventListener("loadedmetadata", attach, true);
  document.addEventListener("ratechange", (event) => {
    if (event.target === video()) showSpeed(event.target);
  }, true);

  // Take precedence over YouTube's own < and > shortcuts, which stop at 2×.
  window.addEventListener("keydown", (event) => {
    // WebKit can report the unshifted punctuation even with Shift held.
    const faster = event.key === ">" || (event.shiftKey && event.key === ".");
    const slower = event.key === "<" || (event.shiftKey && event.key === ",");
    if (!faster && !slower) return;
    if (event.ctrlKey || event.metaKey || event.altKey || event.isComposing) return;
    const target = event.composedPath()[0];
    if (target.isContentEditable || target.closest("input, textarea, select, [role=textbox]")) return;
    const media = video();
    if (!media || !media.getClientRects().length) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    adjust(media, faster ? 0.25 : -0.25);
  }, true);
})();
