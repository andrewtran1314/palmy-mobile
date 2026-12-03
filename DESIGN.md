# DESIGN.md — palmy-app

Design decisions for this project. Agents: read this before any UI work.
Exact values live in the theme/tokens file — this file holds the reasoning,
constraints, and refusals a human must make.

## Audience and job
- Who this is for:
- What they must understand/do within 10 seconds of landing:
- Questions they ask, in order (each section must answer the next one):

## Direction
- Aesthetic direction (one line):
- References (site/app + what to take from it):
  - e.g. "Linear: tight tracking, thin borders"

## Brand tokens (values defined in theme, listed here for intent)
- Accent: `#______` — used only for primary actions/links
- Neutral base: e.g. "warm gray tinted toward accent"
- Radius family: e.g. 6 / 10 / 14
- Heading font / body font:

## Facts vs. ideas
- Publishable facts (real stats, quotes, claims):
- Ideas needing approval (do NOT publish as fact):
- Missing (leave a designed empty state, do not invent):

## Refusals (the most important section)
- No purple/blue gradients or gradient text
- No Inter/Roboto as the only typeface
- No centered hero + pill badge + 3 identical feature cards
- No logo cloud / invented testimonials or stats
- No glassmorphism, emoji icons, rainbow badges
- Project-specific refusals:

## Checks that can fail
- At 375px the first screen shows: <what must be visible>
- At 1280px the page must include at least one asymmetric section
- Grep for stray hex / `gray-*` / `dark:` in components returns nothing
- Copy unchanged after restyle: `git diff` shows no text edits
