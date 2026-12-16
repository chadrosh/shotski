// The page works without this file: the clips show a picture, the scrolling demo shows its result, and the library shows one search.
const narrow = matchMedia("(max-width: 720px)"), calm = matchMedia("(prefers-reduced-motion: reduce)");

// Anything that moves plays while it's on screen, unless you paused it or your Mac is set to reduce motion.
function moves(element, button, start, stop, running) {
  let wanted = !calm.matches, visible = false;
  const label = () => {
    button.textContent = running() ? "Pause" : "Play";
    button.setAttribute("aria-label", `${button.textContent} ${button.dataset.what}`);      // there are three of these
  };
  const update = () => { wanted && visible ? start(label) : stop(); label(); };
  button.hidden = false;
  button.addEventListener("click", () => { wanted = !running(); update(); });
  new IntersectionObserver(([e]) => { visible = e.isIntersecting; update(); }, { threshold: 0.25 }).observe(element);
  calm.addEventListener("change", () => { wanted = !calm.matches; update(); });
  return { update, label };
}

for (const clip of document.querySelectorAll(".clip video")) {
  const it = moves(clip, clip.nextElementSibling, label => clip.play().catch(label), () => clip.pause(), () => !clip.paused);
  clip.addEventListener("play", it.label);
  clip.addEventListener("pause", it.label);
  const fit = () => {          // phones get a closer view, also when the window or phone turns
    const name = `/img/${clip.dataset.name}${narrow.matches ? "-narrow" : ""}`;
    clip.poster = `${name}.webp`;
    clip.src = `${name}.mp4`;
    it.update();
  };
  fit();
  narrow.addEventListener("change", fit);
}

const demo = document.querySelector(".demo");
moves(demo, document.getElementById("roll"), () => { demo.classList.add("rolls"); demo.classList.remove("still"); },
  () => demo.classList.add("still"), () => demo.matches(".rolls:not(.still)"));

// Library: each button is a real search of the same 17 sample captures.
const found = {
  wifi: "The cabin’s welcome sheet, from more than a year ago. Plus the router, and the group chat where somebody asked again.",
  cancel: "The marked-up billing page, the terms of service and one very unhelpful email from support.",
  refund: "A ski rental receipt, an email from the box office, and section 15 of the terms, which says no.",
  all: "Everything, newest first: screenshots, a video, a GIF and that whole damn page.",
};
const queries = document.querySelector(".queries"), picture = document.querySelector(".find picture"), caption = document.getElementById("found");
const press = b => { for (const x of queries.querySelectorAll("button")) x.setAttribute("aria-pressed", x === b); };
let shown = queries.querySelector('[aria-pressed="true"]');
queries.addEventListener("click", e => {
  const b = e.target.closest("button");
  if (!b) return;
  press(b);
  // Swap the picture and its caption together once the new one is ready. If it doesn't load, keep the last one.
  const wide = `/img/library-${b.dataset.q}.webp`, small = `/img/library-${b.dataset.q}-narrow.webp`, next = new Image();
  picture.dataset.want = wide;
  next.src = narrow.matches ? small : wide;
  next.decode().then(() => {
    if (picture.dataset.want !== wide) return;
    picture.querySelector("source").srcset = small;
    picture.querySelector("img").src = wide;
    caption.textContent = found[b.dataset.q];
    shown = b;
  }, () => {
    if (picture.dataset.want !== wide) return;
    press(shown);
    caption.textContent = `That one didn’t load, so this is still “${shown.textContent}”. Try it again.`;
  });
});
queries.hidden = false;
