// Apply the saved/system theme before first paint (no flash). A file, not an inline script,
// so the Content-Security-Policy can stay strict (script-src 'self').
try {
  const t = localStorage.getItem("mp-theme") || "system";
  const dark = t === "dark" || (t === "system" && matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.classList.toggle("dark", dark);
} catch {}
