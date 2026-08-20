# Product

## Register

product

## Users

The two people who own the devices this syncs between — a personal, local
library tool, not a multi-user product. Used on a Windows or Linux PC (the
library's source of truth) and on the owner's iPhone and/or Android phone (a
portable, offline-capable copy). No accounts, no cloud, nothing leaves the
LAN.

## Product Purpose

Turn a folder of owned music files into a library that lives on a computer and
follows you onto a phone — synced, tagged, correctable, playable offline, and
never dependent on a streaming catalogue or a network connection past the
initial transfer. Success looks like a personal collection that feels as
considered and browsable as a commercial music app, without any of the
infrastructure a commercial one implies.

## Brand Personality

Editorial, confident, uncluttered. A record sleeve and a magazine spread, not
a dashboard. Three words: **considered, quiet, vivid** — quiet in its chrome
(near-black canvas, minimal furniture, a single hairline instead of a card
border) and vivid where it counts (huge stacked display type, and colour
carried by the music itself — album art, and now full saturated colour panels
inspired by the AI-generated reference — rather than by decorative UI
gradients).

Direct reference: the attached AI-generated mockup (dark sidebar shell, giant
stacked masthead headline "LATE NIGHT.", a colour-blocked feature-release
panel, genre tabs, a red-toned Now Playing phone screen, a purple-toned
Artists phone screen). It's being used as the target for a full visual pass,
not just the Home screen — its type weight, panel colour-blocking, corner
language and layout density should propagate through the whole app.

## Anti-references

- Generic streaming-app chrome: card grids of identical rounded tiles,
  sidebar icons with no editorial voice, a hero-metric dashboard look.
- AI-slop tells: gradient-clip headline text, side-stripe accent borders,
  glassmorphism as decoration, uppercase tracked eyebrows above every
  section, identical card grids.
- Cloud/SaaS visual language of any kind — this product is explicitly not
  cloud software, and shouldn't look like it (no "connected services" chrome,
  no upsell-shaped empty states).

## Design Principles

- Typography is the primary visual effect; colour is the second. Layout
  chrome (cards, borders, shadows) is used only when nothing else will do the
  job.
- Colour is meaningful, not decorative: the one fixed accent means "this is
  the live thing" (play, progress, the active destination); saturated panel
  colour is drawn from or inspired by the music itself (artwork palette),
  never from a generic UI gradient.
- The chrome never moves: navigation and the transport bar stay where they
  are; opening something routes inside the shell, not over it.
- Platform-native behaviour, one shared visual system: Cupertino on iOS,
  Fluent on Windows, Material on Android and Linux — same palette, same type
  scale, same spacing everywhere, different interaction conventions per
  platform.
- Every screen earns its own composition at editorial scale; nothing on a
  page is the same size as anything else "by default" the way a card grid
  would make it.

## Accessibility & Inclusion

- Body text and any placeholder/secondary text must clear WCAG AA (4.5:1);
  the existing token set already documents contrast ratios against the
  near-black canvas and that discipline continues into new saturated panels
  (verify ink-on-panel contrast per panel colour, the way `PosterField`
  already resolves ink for artwork-derived colour).
- Status is never colour-only — every state (synced, offline, failed) pairs
  colour with a word or glyph.
- Respect platform conventions for text scaling, VoiceOver/TalkBack, and
  reduced motion.
