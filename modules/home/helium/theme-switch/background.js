// Chromium themes have one set of colours and cannot follow the system. The
// launcher loads two of them (see ../default.nix), of which this keeps one on.
const themes = { dark: "Tom OLED Black", light: "Tom White" };

async function apply(mode) {
  const installed = await chrome.management.getAll();
  const find = (name) => installed.find((extension) => extension.name === name);
  const wanted = find(themes[mode]);
  const other = find(themes[mode === "dark" ? "light" : "dark"]);
  if (!wanted || !other || (wanted.enabled && !other.enabled)) return;
  await chrome.management.setEnabled(other.id, false);
  // Turning a theme on is what applies it, and after a cold start both are on.
  if (wanted.enabled) await chrome.management.setEnabled(wanted.id, false);
  await chrome.management.setEnabled(wanted.id, true);
}

// Only a page can ask for the system's mode.
async function watch() {
  if (await chrome.offscreen.hasDocument()) return;
  await chrome.offscreen.createDocument({
    url: "scheme.html",
    reasons: ["MATCH_MEDIA"],
    justification: "Follow the system's dark or light mode.",
  });
}

let applying = Promise.resolve();
chrome.runtime.onMessage.addListener(({ mode }) => {
  applying = applying.then(() => apply(mode)).catch(console.error);
});
chrome.runtime.onStartup.addListener(watch);
chrome.runtime.onInstalled.addListener(watch);
