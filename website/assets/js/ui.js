// What both pages share: the theme switch and the nav's menu on small screens.

export const reducedMotion = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches;

export function initChrome() {
  const root = document.documentElement;
  const themeButton = document.querySelector(".theme-btn");
  themeButton?.addEventListener("click", () => {
    const next = root.dataset.theme === "dark" ? "light" : "dark";
    const box = themeButton.getBoundingClientRect();
    root.style.setProperty("--tx", `${box.left + box.width / 2}px`);
    root.style.setProperty("--ty", `${box.top + box.height / 2}px`);
    const apply = () => {
      root.dataset.theme = next;
      try { localStorage.setItem("theme", next); } catch { /* private mode */ }
    };
    if (document.startViewTransition && !reducedMotion()) document.startViewTransition(apply);
    else apply();
  });

  const nav = document.querySelector(".nav");
  const menuButton = document.querySelector(".nav-menu-btn");
  const setOpen = (open) => {
    nav.toggleAttribute("data-open", open);
    menuButton.setAttribute("aria-expanded", String(open));
  };
  menuButton?.addEventListener("click", () => setOpen(!nav.hasAttribute("data-open")));
  nav?.querySelector(".nav-links")?.addEventListener("click", (event) => { if (event.target.closest("a")) setOpen(false); });
  document.addEventListener("keydown", (event) => { if (event.key === "Escape" && nav?.hasAttribute("data-open")) { setOpen(false); menuButton.focus(); } });
}
