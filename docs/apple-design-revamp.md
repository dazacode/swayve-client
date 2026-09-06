# Apple design: where Swayve stands, and what to change

Written after the macOS runner first ran, in September 2026. It answers three
questions in order: what the design system actually is today, what Apple
currently asks for, and what should change. The middle one needed research
rather than recall — **iOS 27 and macOS 27 "Golden Gate" shipped after this
document's author last had reliable knowledge**, and they revised Liquid Glass
in ways that matter here.

---

## 1. The premise, examined: this is not a messy design system

It is worth being accurate about the starting point, because the answer to
"revamp it" is different if the thing is already good.

`docs/DESIGN_SYSTEM.md` is 781 lines. It has a settled token set, two grounds
with documented contrast ratios, an accent model driven by the record rather
than by a constant, a poster register, and eight rules marked not negotiable.
That is more design governance than most shipping apps have.

More than that — **rule 6 independently derived Apple's own layer model.** It
says nothing this app *draws* may be glass, and gives the layering as:

```text
artwork / content  →  typography  →  controls  →  system chrome
```

Apple's rule for Liquid Glass is the same sentence arrived at from the other
side: the material belongs to the navigation layer floating above content and
is never applied to content itself. The document already notices this and says
so. A codebase that reached Apple's conclusion from its own product logic is
not one that needs its taste corrected.

So this is not a rewrite. What follows are three gaps, and they are gaps of
**coverage and interaction**, not of visual judgement.

---

## 2. The three real gaps

### 2.1 There is no macOS chapter

`DESIGN_SYSTEM.md` has *The desktop frame* — written for Windows and Linux —
and *The iOS shell*, written for the phone. It has nothing for the Mac, because
until this week there was no Mac.

The consequence is visible in the first screenshot ever taken of the running
app: onboarding rendered as a phone layout stretched across a 1600 pt window.
Nothing was wrong with any individual decision. The Mac was simply falling
through to whichever of the two existing answers happened to catch it — the
desktop frame for layout, the Cupertino branch for controls — and nobody had
ever written down what a Mac should do when those two disagree.

**This is the main piece of work**, and §5 proposes the chapter.

### 2.2 The interaction model is touch-only

Surveyed rather than assumed:

| | Finding |
|---|---|
| `features/onboarding/`, `features/setup/` | Zero `Shortcuts`, `SingleActivator`, `FocusNode`, `Actions`, `autofocus` before this week |
| Whole app | Two files define a `SingleActivator`: `desktop_shell.dart` and `sound_tuner_screen.dart` |
| **`AppButton`** | **Not focusable at all** — every primary button in the product is clickable and not Tab-reachable |

That last row is the one that matters most, and it was found by the agent that
piloted the keyboard work on `intro_flow.dart`: the flow now answers Return,
Escape and the arrow keys, and its page indicators are real controls — but Skip
and Next still cannot take focus, because the shared button cannot.

This is not a macOS problem. Windows and Linux gain identically. macOS is only
where it stops being possible to miss, because Full Keyboard Access is a system
setting there and an app whose controls cannot take focus visibly fails to
participate in it.

### 2.3 The documents describe iOS 26, and the world is on 27

`AppPlatform.liquidGlassFrom = 26` is still a correct *floor*. But the reasoning
around it — and `DESIGN_SYSTEM.md`'s material discussion — predates what Apple
shipped at WWDC 2026, which is §3.

---

## 3. What Apple actually asks for now

Researched September 2026; sources at the foot of this document.

Liquid Glass arrived in iOS 26 / macOS 26 Tahoe and was **revised at WWDC 2026**
for iOS 27 / macOS 27 Golden Gate, largely in response to legibility complaints.
What changed:

| Change | What it means here |
|---|---|
| **A user-facing transparency slider** in Appearance settings — centred by default, left for clearer glass, right for frosted | Apps adapt automatically for *system* materials, with no code change. Because rule 6 forbids this app from drawing glass at all, **Swayve is already immune to it by construction.** An app that had built its own glass would now be wrong at both ends of a slider it cannot read |
| **Reduced default transparency**, higher opacity in navigation | Same — ours is system-drawn or not drawn |
| **Sidebars now extend edge-to-edge and sit structurally inside the window**, rather than floating as glass sheets over content | **This validates `DesktopShell`'s existing rule** that the sidebar and top bar sit directly on the canvas with no surface behind them, and what is raised is the content region. Golden Gate moved *toward* the arrangement this app already had |
| **Toolbar treatments standardised** across apps | Nothing to do; we do not fight the toolbar |
| **Menu-item icons used sparingly again** — Tahoe put an icon beside every menu item and Golden Gate reversed it | Directly relevant to the Phase 4 menu bar: **do not put an icon on every item.** Following Tahoe's pattern would now look dated |
| **App icons keep the mandated squircle**, with reduced glass distortion for crisper artwork | §6 |
| **Deeper window shadows, uniform corners** | System-drawn. Do not imitate in content — rule 6 already forbids the shadows |

The through-line: **almost every Golden Gate change is one this design system
either already complies with or is protected from by rule 6.** The single
actionable item is the menu-bar icon convention, which is new work anyway.

---

## 4. Where "native" and "unique" agree — and where they would fight

The worry behind a revamp is usually that following Apple means becoming
generic. That worry is misplaced here, for a reason worth writing down so it
does not get re-litigated.

**Apple's guidelines govern structure and behaviour, not voice.** They say where
navigation lives, what Return does, how a sheet arrives, what the material
layering is, how big a target must be. They do not say what the type should look
like. Apple's own editorial apps — Music, News — are built on enormous
typography and colour-blocked panels, which is precisely the register
`PRODUCT.md` describes as "a record sleeve and a magazine spread".

`DESIGN_SYSTEM.md` already states the division exactly, in the *frame above*
section, and it is the best sentence in the document:

> The title is still set in Geist at the display ramp — **the behaviour is
> Apple's and the voice is the product's**, and that division is the whole of
> what "native" means here. A page that opened with San Francisco Bold would be
> a different product wearing this one's colours.

So the thing that would make Swayve generic is *not* obeying the HIG. It is
copying streaming-app chrome — identical rounded card grids, hero-metric
dashboards, glassmorphism as decoration — which `PRODUCT.md` already lists as
anti-references.

**The rule for the Apple builds, stated once:** take Apple's *behaviour*
wholesale and its *ornament* not at all. Every question of the form "how does
this arrive, dismiss, focus, scroll, respond to a key" is answered by the HIG.
Every question of the form "what does this look like" is answered by
`DESIGN_SYSTEM.md`.

---

## 5. The macOS chapter — proposed

To be written into `DESIGN_SYSTEM.md` beside *The desktop frame* and *The iOS
shell*. The Mac is neither: it takes the desktop frame's **layout** and the iOS
shell's **voice**, and has its own answers where they conflict.

### 5.1 What the Mac inherits unchanged

- `DesktopShell`'s four rules — chrome never moves, every destination stays
  alive, the content is the panel, the sidebar is not a control panel. Golden
  Gate's sidebar change endorses all four.
- The token set, the two grounds, the accent model, poster mode. Unchanged.
- `isCupertino` staying true, so Cupertino icons, controls and Liquid Glass are
  what a Mac draws. This must not be traded for a fourth `UiConventions` value —
  every call site is written "Apple, or else Material", so a Mac that stopped
  saying yes would look *less* like a Mac.

### 5.2 Where the Mac differs, and what it does instead

| Question | iPhone | **Mac** |
|---|---|---|
| Primary navigation | Tab bar (native `UITabBarController`) | The sidebar. `DesktopShell` already |
| Going back | Edge swipe | ⌘[ and a toolbar chevron. No swipe |
| A menu | Action sheet from the bottom | Context menu at the pointer; the menu bar for app-wide commands |
| A confirmation | Action sheet / alert over the screen | **Sheet attached to the window's title bar**, descending from it |
| Titles | Large title that collapses | Window title and toolbar; the display ramp moves into the page |
| Text size | Dynamic Type | Fixed, plus system zoom |
| Focus | Not a concept | **Tab traverses everything; the focused control shows a ring** |
| Reaching a control | Thumb, 44 pt | Pointer, hover state, and a keyboard route to the same action |

The seam for all of this is `AppPlatform.isMacDevice` — added this week, in the
shape of the existing `isWindowsDevice`, narrow on purpose. It answers "is
iPhone *behaviour* wrong here", never "should this look like Apple".

### 5.3 The Mac surfaces that have no counterpart anywhere else

1. **The menu bar.** A Mac app without one reads as a port. `PlatformMenuBar`
   drives `NSMenu` from Dart with no Swift. Swayve → About / Settings ⌘, /
   Quit ⌘Q; Playback → Play-Pause, Next ⌘→, Previous ⌘←, shuffle, repeat;
   View → the nine destinations; Window; Help. **Icons on menu items sparingly
   or not at all** — see §3.
2. **Media keys and Control Centre.** `MPRemoteCommandCenter` and
   `MPNowPlayingInfoCenter` give F7/F8/F9, AirPods gestures and the Now Playing
   tile. This is the single highest-value native surface on the Mac for a music
   player, and it is the same framework the iOS bridge already uses.
3. **The title bar.** `titlebarAppearsTransparent` + `fullSizeContentView`, so
   the sidebar runs to the top of the window as Music.app's does — with an inset
   clearing the traffic lights. Golden Gate's edge-to-edge sidebars make this
   the current idiom rather than a flourish.
4. **The window itself.** Opens at 1360×840, matching Windows and Linux;
   minimum 900×600, which is `_expandedFrom`; frame restored across launches.
   Done.

### 5.4 The keyboard house rule

Not macOS-only — Windows and Linux gain the same — but macOS is where it is
enforced by the OS. Applied once, everywhere:

1. Return activates the primary action; Escape dismisses or cancels.
2. Tab traverses, and the focused control **shows** it. **This needs
   `AppButton` to become focusable, which is the single largest item in this
   document.**
3. Arrow keys move within a set — pages, rows, segmented controls, EQ bands.
4. An indicator that maps to a destination is a control, not decoration.
5. Everything clickable has a hover state and a pointer cursor.
6. Content keeps a maximum measure. `Layout.maxContentWidth` already exists and
   is already applied inside the shell; the pre-shell flows (onboarding, setup)
   render outside it and need wrapping.

---

## 6. The app icon, settled

The macOS runner currently ships Flutter's default blue logo. Working out the
right replacement turned up a genuine subtlety, and the answer is **not** the
one it first looked like.

`assets/brand/icon-master.svg` is full-bleed: an opaque `#4D6BFF` rect across
the whole 1024 canvas, no rounding, no alpha. `BRAND.md` explains why — the iOS
PNGs deliberately carry no alpha, because the App Store rejects icons that do,
and the squircle is the OS's job.

Both halves of that are true on iOS and false on **older** macOS, where nothing
masks and the developer bakes the shape in. So the first conclusion was that the
Mac needs a squircle-clipped, alpha-padded variant.

That is right only for the fallback. On macOS 26 and 27 — everything this app
targets in practice — **the system mandates the rounded-rectangle shape**, and
Icon Composer is how you feed it. And the decisive detail:

```json
"supported-platforms" : { "circles": ["watchOS"], "squares": "shared" }
```

`ios/Runner/AppIcon.icon` already declares **shared** artwork for every
square-icon platform, macOS included. **The Mac icon is already designed.** It
has the two layer groups, the light / dark / tinted specialisations, and it
will pick up Golden Gate's crisper, less-distorted glass with no change at all.

So:

| Target | Answer |
|---|---|
| macOS 26 / 27 | Add the existing `AppIcon.icon` to the macOS Runner target with `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS`, exactly as iOS does. Xcode generates the legacy `.icns` from it automatically |
| macOS 14 / 15 fallback PNGs | `tool/make_icons_macos.sh` is the right machinery, but these — unlike iOS's — **need the squircle baked in and alpha padding**, because nothing masks them |
| `assets/brand/icon-master.svg` | Unchanged. No brand redesign is required by any of this |

---

## 7. What should change on iOS as well

Little, and that is the finding. The iOS shell is the most carefully specified
part of the system: a real `UITabBarController`, the mini player as a
`UITabAccessory`, a four-state chrome policy driven by route classification
rather than by each screen remembering. Two items only:

1. **Re-read the material floor against 27.** `liquidGlassFrom = 26` is right.
   The surrounding prose should note the transparency slider and that the app is
   immune to it by rule 6 — that is a fact worth recording before somebody
   "helpfully" adds a glass card.
2. **The keyboard rule reaches iPad and hardware keyboards.** §5.4 is written as
   a Mac concern, but an iPad with a Magic Keyboard wants the same Return and
   Escape. Free once `AppButton` is focusable.

---

## 8. What must not change

Listed because a revamp is where good decisions get thrown out with bad ones.

- **The eight non-negotiable rules.** Especially rule 6. Golden Gate makes it
  more right, not less.
- **Geist at the display ramp.** San Francisco would make this a different
  product wearing these colours.
- **Poster mode.** Art direction by the record is the product's whole idea, and
  it is the thing no streaming client does.
- **The accent rationed to five things**, read from `context.music`.
- **`isCupertino` answering true on macOS.**
- **The anti-references.** Card grids, dashboard chrome, glassmorphism as
  decoration, uppercase tracked eyebrows.

---

## Sources

- [Liquid Glass — Wikipedia](https://en.wikipedia.org/wiki/Liquid_Glass)
- [macOS 27 Golden Gate: The MacStories Public Beta Preview](https://www.macstories.net/stories/macos-27-golden-gate-the-macstories-public-beta-preview/)
- [Apple Should Eliminate the App Icon "Squircle Jail" — Daring Fireball](https://daringfireball.net/2026/07/eliminate_app_icon_squircle_jail)
- [Get to know the new design system — WWDC25](https://developer.apple.com/videos/play/wwdc2025/356/)
- [Liquid Glass: Redefining design through Hierarchy, Harmony and Consistency](https://www.createwithswift.com/liquid-glass-redefining-design-through-hierarchy-harmony-and-consistency/)
- [Updating App Icons for iOS and macOS 26](https://praeclarum.org/2025/09/12/app-icons.html)
- [iOS 27 — Wikipedia](https://en.wikipedia.org/wiki/IOS_27)
