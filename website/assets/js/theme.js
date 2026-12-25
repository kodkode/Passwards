// Runs before the page is drawn, so the right theme is there from the start.
(function () {
  var saved = null;
  try { saved = localStorage.getItem("theme"); } catch (error) { /* private mode */ }
  var dark = window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches;
  var root = document.documentElement;
  root.dataset.theme = saved === "dark" || saved === "light" ? saved : dark ? "dark" : "light";
  root.classList.add("js");
})();
