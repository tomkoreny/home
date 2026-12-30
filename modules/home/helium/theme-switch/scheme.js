const scheme = matchMedia("(prefers-color-scheme: dark)");
let told;

// This page is never shown, and Chromium tells only pages that are about a
// change. Asking makes it look.
function look() {
  const dark = scheme.matches;
  if (dark === told) return;
  told = dark;
  chrome.runtime.sendMessage({ dark });
}
look();
setInterval(look, 2000);
