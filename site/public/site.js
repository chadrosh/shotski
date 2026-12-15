// The page works without this file: the clip shows its picture and a link to play it, and both pictures show their first state.
const narrow = matchMedia("(max-width: 720px)");

// The editor clip: plays while it's on screen, unless you paused it or your Mac is set to reduce motion.
const clip = document.getElementById("clip"), play = document.getElementById("play");
let wanted = !matchMedia("(prefers-reduced-motion: reduce)").matches;
play.hidden = false;
const label = () => { play.textContent = clip.paused ? "Play" : "Pause"; };
clip.addEventListener("play", label);
clip.addEventListener("pause", label);
label();
play.addEventListener("click", () => { wanted = clip.paused; wanted ? clip.play() : clip.pause(); });
let visible = false;
function fit() {          // phones get a closer view, also when the window or phone turns
  const name = narrow.matches ? "/img/editor-narrow" : "/img/editor";
  clip.poster = `${name}.webp`;
  clip.src = `${name}.mp4`;
  if (visible && wanted) clip.play().catch(label);
}
fit();
narrow.addEventListener("change", fit);
new IntersectionObserver(([e]) => {
  visible = e.isIntersecting;
  if (!e.isIntersecting) clip.pause();
  else if (wanted) clip.play().catch(label);
}, { threshold: 0.25 }).observe(clip);

// Swaps a picture once the new one is ready, so it never blinks.
function swap(picture, name, alt) {
  const img = picture.querySelector("img"), source = picture.querySelector("source");
  const wide = `/img/${name}.webp`, small = `/img/${name}-narrow.webp`, next = new Image();
  picture.dataset.want = name;
  next.src = narrow.matches ? small : wide;
  const show = () => { if (picture.dataset.want === name) { source.srcset = small; img.src = wide; img.alt = alt; } };
  next.decode().then(show, show);
}
function choose(group, button) {
  for (const b of group.querySelectorAll("button")) b.setAttribute("aria-pressed", b === button);
}

// Capture: the same keys as the app, while the list has the keyboard focus.
const modes = document.querySelector(".modes");
const setMode = b => {
  choose(modes, b);
  swap(document.querySelector(".capture picture"), `capture-${b.dataset.mode}`,
    `Shotski ready to capture. ${b.querySelector("strong").textContent} is chosen, and part of a trail map is selected.`);
};
modes.addEventListener("click", e => { const b = e.target.closest("button"); if (b) setMode(b); });
modes.addEventListener("keydown", e => {
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  const b = modes.querySelector(`[data-mode="${CSS.escape(e.key.toLowerCase())}"]`);
  if (b) { b.focus(); setMode(b); }
});

// Library: each button is a real search of the same 15 sample captures.
const found = {
  wifi: "“wifi” finds a group chat, a router page and the welcome sheet from the cabin.",
  refund: "“refund” finds an email from a box office and a ski rental receipt.",
  econnrefused: "“econnrefused” finds one Terminal window, from a bad morning in November.",
  all: "With nothing typed, you see everything: screenshots, videos and GIFs, newest first.",
};
const queries = document.querySelector(".queries");
queries.addEventListener("click", e => {
  const b = e.target.closest("button");
  if (!b) return;
  choose(queries, b);
  swap(document.querySelector(".find picture"), `library-${b.dataset.q}`, "");  // the caption says what was found
  document.getElementById("found").textContent = found[b.dataset.q];
});
