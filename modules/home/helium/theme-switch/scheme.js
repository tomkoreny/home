const dark = matchMedia("(prefers-color-scheme: dark)");
let told;

// This page is never shown, and Chromium tells only pages that are about a
// change. Asking makes it look.
function look() {
  const mode = dark.matches ? "dark" : "light";
  if (mode === told) return;
  told = mode;
  chrome.runtime.sendMessage({ mode });
}
look();
setInterval(look, 2000);
