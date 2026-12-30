// A Chromium theme has one set of colours and cannot follow the system. This
// one is for dark mode; in light mode Helium is white without a theme. (There
// cannot be a second theme for that: of two, Chromium deletes the one not on.)
const theme = "Tom OLED Black"; // ../default.nix

async function apply(dark) {
  const installed = await chrome.management.getAll();
  const black = installed.find(({ name }) => name === theme);
  if (black && black.enabled !== dark) await chrome.management.setEnabled(black.id, dark);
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
chrome.runtime.onMessage.addListener(({ dark }) => {
  applying = applying.then(() => apply(dark)).catch(console.error);
});
chrome.runtime.onStartup.addListener(watch);
chrome.runtime.onInstalled.addListener(watch);
