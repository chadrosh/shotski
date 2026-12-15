# The AI example on the site

A real exchange, run once on December 15, 2026 with Claude Code (claude-opus-5-5).

- **What it was given:** `plan.html` in an empty folder, and `bug.png`: a picture of that page marked up in Shotski's editor by `SiteMedia.bug()`. The comment at the top of `plan.html` that explains the bug was taken out first.
- **What was typed:** Can you fix this? It's plan.html.
- **What it changed:** one line, `.offer`. The result is `plan-fixed.html`.
- **What it answered:**

> I fixed it. The yearly-offer banner had absolute positioning (`top: 268px; left: 170px`), which put it right on top of the "Cancel my plan" button. In `plan.html:20` I removed that positioning and added a 16px top margin. The banner now sits below the plan card, so it can't cover the buttons, and it lines up with the card's width.
>
> By my estimate of the layout, everything still fits in the page's fixed 640px height (`overflow: hidden`), but I haven't opened it in a browser to check.

The site quotes the first two sentences. Shotski has no AI in it and no connection to Claude: the picture was handed over the way you'd paste it.
