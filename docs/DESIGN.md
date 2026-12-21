# FlowPen — Design Spec v2 "Study Paper"

iPadOS 17+, SwiftUI. Implement from this doc and `App/Sources/Theme/Theme.swift` (section 14). All values in pt.
**Portrait first.** Every screen is specified for portrait (iPad 11", 834 × 1194) first; landscape notes follow.
Mockups (`docs/mockups/`): `library.png`, `editor-chips.png`, `editor-sheet.png`, `editor-card-dark.png`, `landscape-panel.png`, `app-icon.png` (+ `icon.svg`).

## 0. Visual direction

FlowPen is a sibling of Waypoint (same studio): warm paper, ink-black type, crisp rules, editorial typography, one strong colour. Its own identity is **the study desk**: a textbook page, a fountain-pen nib, and a cobalt ink that only the AI uses.

- **Paper, ink, rules.** Warm paper chrome (`#F5F1E8`), ink-black text and controls (`#1B1915`), and **opaque 1 pt rules** for every border and separator. Sections are separated by lines, not by blur or glow. Major section headers sit under a **2 pt ink rule** (editorial "newspaper" rule).
- **Grounded, not floating.** Solid surfaces only — no `Material`/blur anywhere. Floating chrome (toolbar, chips tray, card, page pill) is a solid surface + 1 pt rule + a calm, short shadow. Tight radii (6–16), not pills and blobs.
- **One colour: Cobalt = AI.** The UI accent is Ink (dark mode: Stone). The only saturated colour in the chrome is **Cobalt `#2F3FD0`**, and it means "AI" — selection outline, AI tools, AI stamp, default chip, AI answer accents. Never used for non‑AI UI. Notebook covers are the only other colour, and they are muted book-cloth tones.
- **No gradients.** Not in the icon, wordmark, tiles, chips, borders or buttons. The single exception: an optional 2-stop shimmer (`ai → aiShimmer`) on the AI lasso stroke **while it is being drawn** (section 8).
- **Editorial typography.** Fraunces 72pt Soft (bundled brand face) for display titles, sheet titles and answer titles; SF Pro for reading and UI; SF Mono, uppercase, tracked, for eyebrows, stamps, tags and numbers.
- **Motion is brief and damped.** Short springs, no bounce on content, minimal lift on tool selection.
- **Dark mode** keeps the quality of v1: neutral graphite (no blue cast), rules at `#323236`, paper-white text, Cobalt lifted to `#5E6CF2` fills / `#8F9BFF` line-work. The PDF page stays paper (dimmed), never inverted.

### AI identity (no gradients)
1. **Colour:** `ai` (Cobalt) solid. Fills use `ai`; thin line-work on dark backgrounds uses `aiLine`; tinted backgrounds use `aiSoft`.
2. **Glyph — "the Nib":** a fountain-pen nib (from the app icon). Custom SF Symbol template `flowpen.nib` (outline + `.fill` variants, exported from `icon.svg`). Used for the AI lasso tool, the AI stamp, margin markers and history. Fallback until the asset exists: `pencil.tip`.
3. **Dashed outline:** AI selections are a 1.5 pt Cobalt dashed outline `[6, 4]`, radius 6, fill `aiSoft`. Human (normal) lasso selections stay ink, dash `[3, 3]`.
4. **AI stamp:** small Cobalt label, radius 3, height 16–18, SF Mono 11 medium uppercase, tracking 0.8, white text, optional filled Nib 11 pt leading. Text: "AI", "SEÇİM / SELECTION". Modifier: `.aiStamp()`.
5. **Model tag:** outlined (1 pt `rule`), radius 4, height 20, SF Mono 11 uppercase `textSecondary` — "SONNET", "OPUS", "HAIKU". Never coloured.

## 1. Color tokens (light / dark)

| Token | Light | Dark | Use |
|---|---|---|---|
| `canvas` | `#EBE6DA` | `#0B0B0C` | Editor background behind pages |
| `bg` | `#F5F1E8` | `#111112` | Library background, top bar, input fields |
| `surface` | `#FFFDF8` | `#1A1A1C` | Cards, sheets, panel, chips |
| `surfaceRaised` | `#FFFDF8` | `#222225` | Toolbar, popovers, tray, floating chrome |
| `surfaceSunken` | `#EDE8DC` | `#151517` | Math blocks, graph blocks, segmented track |
| `rule` (= legacy `stroke`) | `#D6CDBA` | `#323236` | **All** 1 pt borders and separators (opaque) |
| `ruleSoft` | `#E6DFD0` | `#29292C` | Separators inside a group (between answer steps) |
| `ruleStrong` | `#1B1915` | `#EDEAE3` | 2 pt section rules, "Cevap" box outline, selected tab underline |
| `textPrimary` | `#1B1915` | `#EDEAE3` | |
| `textSecondary` | `#57524A` | `#A9A59D` | |
| `textTertiary` | `#8C857A` | `#75716A` | Dates, placeholders, eyebrows |
| `accent` (Ink / Stone) | `#1B1915` | `#8A8478` | Primary buttons, active tool fill, links, `.tint` |
| `onAccent` | `#FFFFFF` | `#FFFFFF` | Text on `accent` |
| `accentSoft` | Ink @ 7% | Paper @ 10% | Pressed / selected backgrounds |
| `ai` (Cobalt) | `#2F3FD0` | `#5E6CF2` | AI fills, AI icons, stamp, default chip |
| `aiLine` | `#2F3FD0` | `#8F9BFF` | AI line-work on dark (outline, graph line, text button) |
| `aiSoft` | Cobalt @ 7% | `#8F9BFF` @ 14% | AI tool group bg, selection fill |
| `onAi` | `#FFFFFF` | `#FFFFFF` | Text on `ai` |
| `aiShimmer` | `#7483FF` | `#C4CBFF` | 2nd stop of the lasso-drawing shimmer only |
| `success` | `#2E7D4F` | `#5FC48A` | |
| `warning` | `#B7761C` | `#E8A94A` | Quota low, offline |
| `danger` | `#C2412D` | `#F07A64` | Delete, errors |
| `pageShadow` | `#3A2E18` @ 10% | black @ 55% | PDF page shadow |
| `pageEdge` | `#CFC6B3` | `#000000` | 1 pt PDF page outline |
| `solutionPaper` | `#FFFEFA` | `#EEEAE1` | Inserted solution space / blank pages |

On the PDF page itself (which is always paper), AI marks always use the **light** Cobalt `#2F3FD0` for contrast, in both modes.

Legacy names `flowViolet`, `flowBlue`, `flowCyan`, `flowColors`, `flowGradient`, `flowAngular` all resolve to solid Cobalt.

**Notebook covers (8)** — flat "book-cloth" fill + darker spine band. No gradient, no highlight.

| Name | Fill | Spine | Dark fill | Dark spine |
|---|---|---|---|---|
| Ink | `#2D3A73` | `#232E5C` | `#35437F` | `#2A3566` |
| Lagoon | `#1E6461` | `#17504D` | `#267370` | `#1D5B59` |
| Moss | `#56683A` | `#45542E` | `#627646` | `#4E5E38` |
| Sun (ochre) | `#C8902C` | `#A87724` | `#C8922E` | `#A67826` |
| Coral (terracotta) | `#B5533A` | `#95432F` | `#BD5D44` | `#9C4B36` |
| Rose | `#A44D6B` | `#873F58` | `#AE5976` | `#90485F` |
| Plum | `#563E73` | `#45315D` | `#634A82` | `#503B69` |
| Slate | `#4A525E` | `#3B424C` | `#57606C` | `#464D57` |

Cover glyph: `TileColor.onFill` (`#F5F1E8`), SF Symbol `.font(.system(size: 34, weight: .light))`.

**Pen colors (6)**: Black `#1B1915` (dark mode renders `#EDEAE3` only if "invert ink" setting; default stays as authored), Navy `#1F3478` (deliberately darker than Cobalt so student ink never reads as AI), Red `#D03B2F`, Green `#2C7A4B`, Purple `#6E3A96`, Orange `#E0661C`.
**Pen widths (3)**: 1.5 / 3 / 5.5 pt (PencilKit `.pen` width).
**Highlighter (5)**, alpha 0.35, PencilKit `.marker`, width 14 / 22 / 32: Yellow `#FFE15A`, Green `#9BE59A`, Blue `#8FCBF5`, Pink `#F7A1C8`, Orange `#FFB866`.

## 2. Typography

**Brand / heading face: Fraunces 72pt Soft SemiBold** (SIL OFL 1.1, bundled as `App/Resources/Fonts/Fraunces72ptSoft-SemiBold.ttf` + `OFL.txt`, registered via `UIAppFonts`; PostScript name `Fraunces72ptSoft-SemiBold`). Why: a "wonky" old-style serif with soft, ink-trap-like terminals — it reads as a printed study book rather than a generic system serif, has strong character at display sizes, holds up at 19 pt, covers Turkish (ı ş ğ İ), and contrasts cleanly with SF Pro. One static file, one weight: headings only, never body text. Use via `Theme.Font.brand(size, relativeTo:)`.

| Token | Font | Size / weight | Use |
|---|---|---|---|
| `largeTitle` | Fraunces | 44, tracking −0.6 | Library title "Kütüphane"/"Library" |
| `display` | Fraunces | 34 | Large titles elsewhere, empty states on large canvases |
| `title` | Fraunces | 22 | Sheet titles, section headers ("Tüm defterler") |
| `serifHeadline` | Fraunces | 19 | Answer title ("Adım adım"), empty-state title |
| `headline` | SF Pro | 17 semibold | Notebook title in editor top bar |
| `body` | SF Pro | 17 regular | AI answer body (line spacing 4) |
| `callout` | SF Pro | 15 regular | Lists, settings rows |
| `subhead` | SF Pro | 15 semibold | Notebook name under cover, button labels |
| `footnote` | SF Pro | 13 regular | Dates, metadata |
| `caption` | SF Pro | 12 semibold | Small badges |
| `chip` | SF Pro | 14 medium | Chips |
| `eyebrow` | SF Mono | 11 medium, UPPERCASE, tracking 0.8 | Eyebrows ("FLOWPEN · PAZARTESİ, 14 ARALIK"), AI stamp, model tag, "CEVAP", graph labels |
| `stepNumber` | SF Mono | 13 semibold | Answer step numerals "01" in `aiLine` |
| `mono` | SF Mono | 15 regular | Code / inline formula fallback |
| `number` | SF Mono | 14 medium | Page indicator "47 / 240", quota, counts |

All support Dynamic Type (Fraunces tokens via `relativeTo:`); cap with `.dynamicTypeSize(...DynamicTypeSize.xxxLarge)` on chrome (toolbar, pill, chips, stamps). Never synthesize bold/italic on Fraunces. Mockups made before this change show New York-style headings; the token sizes are unchanged.

## 3. Spacing, radii, lines, elevation

- **Spacing scale**: 2, 4, 8, 12, 16, 20, 24, 32, 48. Screen margins: 24 (library, portrait and landscape), 16–18 (sheets, panel). Grid gutter 20, row gap 28. Page gap 20.
- **Radii** (all `.continuous`): stamp 3, page 2, cover 6 (spine side 3), chip 8, button 10, field 10, popover 14, card 14, toolbar 14, panel 16, sheet 18 (top corners only).
- **Lines** (`Theme.Line`): every border and separator is **1 pt opaque `rule`** (use `.hairline(radius:)` / `.ruleBelow()`, never `Divider()` at 0.5 pt). Section rule 2 pt `ruleStrong`. AI outline 1.5 pt, dash `[6, 4]`.
- **Touch targets**: min 44×44. Toolbar buttons 44×44 with 36×36 visible highlight.
- **Shadows** (calm; the rule does the separating):
  - `low` (covers, small pills): `#3A2E18@5% r0.5 y1`
  - `mid` (toolbar, chips tray, popovers, page pill): `#3A2E18@6% r0.5 y1` + `#3A2E18@7% r12 y4`
  - `high` (floating AI card, drag state, sheet): `#3A2E18@7% r1 y1` + `#3A2E18@12% r28 y12`
  - Dark mode: black, opacity ×3, and the 1 pt `rule` border is always present.
- **No materials.** Toolbar, page pill, chips tray, floating card → `surfaceRaised`/`surface` solid + 1 pt `rule` (`.floatingChrome()`); side panel and sheet → `surface` solid; top bar → `bg` solid with a 1 pt bottom rule.

## 4. Motion & haptics

| Token | Value | Use |
|---|---|---|
| `snappy` | `.spring(response: 0.28, dampingFraction: 0.88)` | Tool select, chip appear, toggles |
| `smooth` | `.spring(response: 0.42, dampingFraction: 0.92)` | Panels, sheets, re-dock, tray → sheet morph |
| `bouncy` | `.spring(response: 0.32, dampingFraction: 0.78)` | Active tool icon lift only |
| `fade` | `.easeOut(duration: 0.18)` | Opacity changes |
| `flow` | `.linear(duration: 2.4).repeatForever(autoreverses: false)` | Lasso shimmer phase; selection dash march |
| `breathe` | `.easeInOut(duration: 1.6).repeatForever(autoreverses: true)` | AI thinking (outline opacity, dots) |

Haptics (`.sensoryFeedback` on iOS 17):
- Tool change: `.selection`. Toolbar re-dock snap: `.impact(weight: .medium)`. AI lasso closed: `.impact(flexibility: .soft, intensity: 0.7)`. Answer finished: `.success`. Error / quota: `.warning`. Delete confirm: `.impact(weight: .heavy)`. Sheet detent change: `.selection`.
- Respect Reduce Motion: no shimmer, no dash march (static dashes), `breathe` → 0.6→1 opacity fade once; springs → `fade`.

## 5. Library (home) — `library.png`

Layout: `NavigationSplitView` — sidebar (subjects) + detail (grid). **Portrait (primary):** sidebar collapsed (`.automatic`, toggled by `sidebar.left` at top-left), and a horizontal **subject tab row** appears under the search field. **Landscape:** sidebar visible, tab row hidden.

- **Nav row** (48): leading `sidebar.left`; trailing sort menu `arrow.up.arrow.down` (only "Son açılan / Recently opened" for v1) and `ellipsis`. Icons 20–22, `textPrimary`.
- **Header** (margins 24): eyebrow "FLOWPEN · PAZARTESİ, 14 ARALIK" (`eyebrow`, `textTertiary`); below it the title "Kütüphane" / "Library" (New York 44 semibold, tracking −1). Trailing, baseline-aligned: **Import PDF** primary button — radius 10, height 42, `accent` fill, `onAccent` `subhead`, leading `plus` 16 bold, padding h16, no shadow. Label: "PDF İçe Aktar" / "Import PDF".
- **Search**: full width, 20 below header; height 42, radius 10, `surface` fill, 1 pt `rule` border; `magnifyingglass` `textTertiary`; placeholder "Defterlerde ara" / "Search notebooks". (`.searchable` in landscape toolbar; portrait uses this inline field bound to the same query.) Live filters by name.
- **Subject tabs** (portrait): height 44, items spaced 22, `callout` 15; "Tümü / All", "Son açılanlar / Recent", then subjects each with an 8×8 colour square (radius 2) in the subject's cover colour. Selected: `textPrimary` semibold + 2 pt `ruleStrong` underline sitting on the row's 1 pt `rule` baseline. Horizontally scrollable.
- **Sidebar** (landscape, `.listStyle(.sidebar)`, bg `bg`, trailing 1 pt `rule`): "Tüm defterler / All Notebooks" `books.vertical`, "Son açılanlar / Recent" `clock`, then Subjects with 8 pt colour squares; "Yeni konu / New Subject" `plus` row at bottom (`textSecondary`). Selected row: `accentSoft` fill, radius 8, `textPrimary` semibold.
- **Section header**: 28 below tabs, 2 pt `ruleStrong` rule, 10 below: "Tüm defterler" (`title`, New York 22) + count "12 defter" (`number`, `textTertiary`), trailing "Sıralama: **Son açılan**" `footnote`.
- **Grid**: `LazyVGrid(.adaptive(minimum: 170, maximum: 220), spacing: 20)`, row spacing 28 → **4 columns in portrait**, 4 in landscape (detail column). Sorted by lastOpened desc.
- **Notebook cover** (book-cloth):
  - Aspect 3:4, corners 3 (spine side) / 6, flat `fill`, shadow `low`.
  - Spine: 13 pt band in `spine` at the leading edge, with a 1 pt `onFill`@22% line on its trailing edge.
  - Blind-stamp frame: 1 pt `onFill`@30% rectangle inset 10 (leading inset 23), radius 2.
  - Glyph centered (slightly above middle), `onFill`, 34 pt light.
  - Page count bottom-right inside the frame: `eyebrow` "240 S." / "240 PP", `onFill`@75%, sitting above a 1 pt `onFill`@30% rule.
  - Below (spacing 11): name `subhead` `textPrimary` 2 lines; meta row `footnote` `textTertiary`: relative date ("Dün", "2 sa önce" / "Yesterday", "2h ago" via `RelativeDateTimeFormatter`) · `number` 12 "s. 47" (last page). If the notebook has AI questions: trailing filled Nib 13 + count in `ai`.
  - Press: scale 0.97 with `snappy`. Opening: `matchedTransitionSource` zoom (iOS 18: `.navigationTransition(.zoom)`; iOS 17: crossfade + scale 0.96→1).
- **Context menu** (`.contextMenu` with preview = enlarged cover):
  `pencil` Rename/Yeniden adlandır · `paintpalette` Color & Icon/Renk ve simge · `folder` Move to Subject/Konuya taşı · `square.and.arrow.up` Export PDF/PDF dışa aktar · Divider · `trash` Delete/Sil (role `.destructive`, confirm alert).
- **Color & Icon sheet** (`.presentationDetents([.medium])`, title `title`): live preview cover 120 top; 8 colour swatches (36 circles, flat fill, selected = 2 pt `ruleStrong` ring offset 3); icon grid 6 columns, 48 cells, radius 10, 1 pt `rule` border, selected `accentSoft` + 1 pt `ruleStrong`. Icons: `book.closed`, `function`, `atom`, `flask`, `leaf`, `globe.europe.africa`, `text.book.closed`, `character.book.closed`, `brain.head.profile`, `chart.xyaxis.line`, `building.columns`, `music.note`, `paintbrush.pointed`, `laptopcomputer`, `stethoscope`, `scalemass`, `pencil.and.ruler`, `graduationcap`.
- **Empty state**: centered, max width 360. Illustration: three stacked covers (Plum, Ink, Lagoon) rotated −8°, 0°, 8°, 72×96 each, flat with spine. Title `serifHeadline`: "Henüz defter yok" / "No notebooks yet". Body `callout` `textSecondary`: "Bir PDF içe aktar, kalemle çalışmaya başla." / "Import a PDF and start studying with your Pencil." Button: Import PDF (same as header). Also accept drag-and-drop (`.dropDestination(for: URL.self)`) — on hover, grid area shows a 2 pt dashed `accent` outline `[8, 6]`, radius 16.

## 6. Notebook editor — `editor-chips.png`

- **Canvas**: `canvas` colour, pages centered, page width = min(container − 64, 900) (portrait 11": 770). Page gap 20. Page: radius 2, **1 pt `pageEdge` outline**, shadow `pageShadow r18 y6` (light) / none (dark). In dark mode the page renders at 84% brightness (overlay black @ 16%), never inverted. Continuous vertical scroll (PDFView `.singlePageContinuous` + PencilKit overlay per page). Pinch zoom 0.75–4×.
- **Top bar** (52): solid `bg`, 1 pt `rule` bottom border, always visible.
  - Left: `chevron.left` (44 target, `textPrimary`) + title `headline` (tap → inline rename) + subject tag (outlined model-tag style, e.g. "MATEMATİK").
  - Right (44 targets): `magnifyingglass` search, `square.grid.2x2` thumbnails, **AI history** `bubble.left.and.text.bubble.right` in `aiLine` with a 7×7 Cobalt square badge (radius 2, 1.5 pt `bg` ring) when the page has questions, `ellipsis.circle` more. Icons 20 regular, `textSecondary`; pressed → `accentSoft` rounded rect 36, radius 9.
  - More menu: `square.and.arrow.up` Export PDF / PDF dışa aktar · `doc.badge.plus` Insert blank page / Boş sayfa ekle · `gearshape` Settings / Ayarlar.
- **Floating toolbar** (horizontal when docked top — **default in portrait** — vertical when left/right):
  - Container: `.floatingChrome(radius: 14)` (solid `surfaceRaised`, 1 pt `rule`, shadow `mid`), padding 4, item spacing 0. Top dock: centered, 12 below the top bar. Left/right dock: vertically centered, 12 from edge.
  - Order: grabber · `hand.raised` Hand · `pencil.tip` Pen · `highlighter` Highlighter · `eraser` Eraser (stroke mode: `eraser.line.dashed`) · `lasso` Lasso · 1 pt rule · **AI group** [`flowpen.nib` AI lasso · `text.viewfinder` AI page] · 1 pt rule · `arrow.uturn.backward` Undo · `arrow.uturn.forward` Redo.
  - Separators: 1 pt `rule`, 28 long. The **AI group** sits on an `aiSoft` rounded rect (radius 11) and its icons are `aiLine` — the AI tools are visibly their own section.
  - Item 44×44, icon 20. Pen/highlighter: icon `textPrimary` plus a 5 pt current-colour dot under (horizontal) / beside (vertical) the icon, with a 1 pt `surfaceRaised` ring.
  - Active tool: 36×36 **solid `accent` square** (radius 9), icon `onAccent`, `bouncy` lift (offset −1, scale 1.04). **Active AI tool:** same square in solid `ai`, icon `onAi`. No gradient, no glow.
  - Undo/Redo disabled: opacity 0.3.
  - **Re-dock**: long-press 0.3 s on toolbar (or drag its 3×22 grabber, `rule` colour, at the leading end) → lifts (scale 1.02, shadow `high`), follows finger; three ghost dock targets appear (1.5 pt dashed `textTertiary` outlines `[6, 4]`, radius 14 at top/left/right). Release snaps to nearest with `smooth`, haptic medium. Persist in `@AppStorage("toolbarDock")`. Portrait default: top. Landscape default: top (left/right available).
- **Tool options tray** (tap active tool again): popover anchored to tool, arrow edge toward toolbar, `.presentationCompactAdaptation(.popover)`. Content padding 12, bg `surfaceRaised`, radius 14, 1 pt `rule`.
  - Pen: row of 6 colour swatches (30 circles, selected: 2 pt `surfaceRaised` inner ring + 2 pt `ruleStrong` outer ring), 1 pt rule, 3 width options shown as horizontal line samples (40×28 cells, radius 8, selected `accentSoft` + 1 pt `ruleStrong`).
  - Highlighter: 5 swatches (rounded rect 30×18 at 35% alpha), 3 widths.
  - Eraser: segmented "Kısmi / Partial" (`eraser`) | "Çizgi / Stroke" (`eraser.line.dashed`); toggle "Kalemine dön / Return to pen" (auto-return after one erase gesture).
  - Lasso/Hand: no tray.
- **Page indicator pill**: bottom-right, 20 insets. Radius 8, height 30, h-padding 11, `.floatingChrome(radius: 8)`, `number`: "47 / 240" (current `textPrimary`, "/ 240" `textTertiary`). Fades to 40% after 2 s idle, 100% while scrolling. Hidden while the portrait chips tray or answer sheet is up. Tap → morphs (`smooth`, matched geometry) into a 120-wide field with numeric keypad, "Git / Go" return key; invalid → shake (3 × 6 pt, 0.3 s) + warning haptic.
- **Landscape**: identical chrome; the canvas narrows when the side panel is open (section 9).

## 7. Thumbnails sheet

`.sheet` with `.presentationDetents([.large])`, title `title` "Sayfalar" / "Pages", close `xmark` (40 target, 1 pt `rule` square radius 10). `LazyVGrid(.adaptive(minimum: 132), spacing: 16)` (portrait: 5 columns). Thumb: page render, radius 2, 1 pt `pageEdge`, shadow `low`; label `number` 12 `textSecondary` below. Current page: 2 pt `ruleStrong` border + label `textPrimary` semibold. Pages with AI questions show a 16×16 AI stamp (filled Nib 10 on `ai`, radius 3) at the top-right corner. Tap → dismiss + scroll with `smooth`. Pinned search field at top for "page number" jump.

## 8. AI lasso — `editor-chips.png`

- **Drawing**: stroke 2.5, round caps, Cobalt. While the finger/Pencil is down, the stroke may carry the **only gradient in the app**: a 2-stop linear shimmer `Theme.aiShimmerColors` (`ai → aiShimmer → ai`) whose phase slides along the bbox (`flow`). No blur, no glow. Render with `Canvas` + `TimelineView(.animation)`. Reduce Motion: solid `ai`.
- **Closing** (auto-closes on lift): animates (`snappy`, haptic soft) into the selection: bbox-fitted rounded rect (radius 6, outset 10), **1.5 pt dashed `#2F3FD0`, dash `[6, 4]`**, dash phase marching slowly (8 s loop), fill Cobalt @ 4.5%. An **AI stamp** "SEÇİM / SELECTION" with filled Nib sits on the outline's top-left corner (offset −10 vertically, overlapping the dash).
- **Chips — portrait (primary): docked tray.** The tray docks to the bottom of the screen (16 from left/right/bottom), never covering the selection or the student's ink next to it, and within thumb reach. It enters with a 12 pt slide-up + fade (`smooth`), chips stagger 25 ms.
  - Tray: `.floatingChrome(radius: 14)` with shadow `high`. Header row (padding 14/10, 1 pt `rule` below): AI stamp "AI" + `footnote` `textSecondary` "Seçili bölge için ne yapayım?" / "What should I do with this?"; trailing `eyebrow` with the model "SONNET · OTOMATİK".
  - Chips row (padding 14, wrapping, spacing 8).
  - "Sor… / Ask…" is a full-width field at the bottom of the tray (height 42, radius 10, 1 pt `rule`, `bg` fill) with leading `ellipsis.bubble` `aiLine`, `mic.fill`, and a 32 square send button (radius 8, `ai`, `arrow.up` white; 30% when empty).
  - Choosing a chip morphs the tray into the answer sheet (section 9, `smooth`, matched geometry on the container).
- **Chips — landscape:** a compact tray (max width 360, same anatomy) placed 12 beside the selection bbox (prefer right; flip left/below if clipped).
- **Chip**: height 34, radius 8, h-padding 10/12, `surface` fill, 1 pt `rule`, `chip` font `textPrimary`, leading SF Symbol 15 in `aiLine`. Pressed: `accentSoft` fill, scale 0.97. **Default chip** ("Adım adım / Step-by-step"): solid `ai` fill and border, white text and icon.
- Dismiss: tap outside / any tool change → fade out 0.15 s.

| Symbol | TR | EN |
|---|---|---|
| `list.number` | Adım adım | Step-by-step |
| `lightbulb` | İpucu | Hint |
| `checkmark.seal` | Çözümümü kontrol et | Check my work |
| `face.smiling` | Basitçe anlat | Explain simply |
| `arrow.triangle.branch` | Başka yöntem | Another method |
| `square.on.square` | Benzer soru | Similar question |
| `character.bubble` | Çeviri / anlamı | Translate / meaning |
| `text.alignleft` | Özetle | Summarize |
| `ellipsis.bubble` | Sor… | Ask… |

Locale: `Locale.current.language.languageCode == "tr"` → TR, else EN. Ship via String Catalog (`Localizable.xcstrings`).

**AI page button** (`text.viewfinder`): a single 1 pt solid Cobalt scanline sweeps down the visible page (0.6 s, easeInOut) leaving the whole page outlined in the dashed AI outline, then shows the same tray (portrait: docked; landscape: anchored to the toolbar).

## 9. Answer UI

Three presentations share one content view. Mode toggle in the header (`@AppStorage("answerMode")`, switch animates with `smooth`):
- **Portrait:** **bottom sheet** (default) ↔ floating card. Toggle icon: `pip` (to card) / `rectangle.bottomhalf.filled` (to sheet).
- **Landscape:** **side panel** (default) ↔ floating card. Toggle icon: `pip` (to card) / `sidebar.right` (to panel).
- Rotating the device maps sheet ↔ panel automatically; a floating card stays a card in both orientations.

**(a) Bottom sheet — portrait** (`editor-sheet.png`): custom sheet (not the system one, so the canvas stays interactive above it). Detents **medium 45%** (`Theme.Size.sheetDetentMedium`) and **large 85%** (`sheetDetentLarge`); drag on the grabber or header; velocity picks the detent; haptic `.selection`. Bg `surface`, top corners 18, 1 pt `rule` top border, shadow `high` (upward). Grabber 40×5, `rule`, 6 from top. When it opens, the canvas scrolls so the selection sits fully in the visible area above the sheet (12 margin). At large, the area above dims with `canvas` @ 40%. Swipe below medium → dismiss.
**(b) Side panel — landscape** (`landscape-panel.png`): trailing, full height below the top bar, width default 420, drag handle on the leading edge (5×40, `rule`, radius 3) resizes 380–460. Bg `surface`, leading 1 pt `rule`, no shadow. Canvas shifts left (pages re-center) rather than being covered.
**(c) Floating card — both orientations** (`editor-card-dark.png`): width 400, max height 60% of screen, radius 14, `.floatingChrome(radius: 14)` with `surface` fill and shadow `high`. Small grabber (32×4) at top. Draggable by header; releases with `smooth` and clamps to safe area. Default position: below the selection (portrait), beside it (landscape), right-aligned with 16 margin.

**Common structure** (padding 18, separators 1 pt `rule`):
1. **Header** (58, 1 pt `rule` below): crop thumbnail 34×34 radius 6 with 1 pt `rule` and the dashed AI outline inside · two-line title block: line 1 = AI stamp "AI" + `eyebrow` "S. 47 · ÖRNEK 3" (page + region); line 2 = title `serifHeadline` (chip name, e.g. "Adım adım") · spacer · **model tag** (outlined mono, "SONNET"/"OPUS"/"HAIKU") · mode toggle · `xmark` (40 targets, `textSecondary`).
2. **Body**: scroll, `body` font, line spacing 4, paragraph spacing 12, padding h24 (sheet) / h22 (panel) / h18 (card). Math: inline and block LaTeX (native renderer, e.g. SwiftMath via SPM if approved; otherwise the bundled KaTeX WKWebView). **Block math** sits in a `surfaceSunken` block, radius 8, 1 pt `ruleSoft` border, padding 10/14, centered, horizontally scrollable; multi-line derivations use `aligned`.
   - **Steps**: each step is a row — numeral `stepNumber` "01" in `aiLine` (24 wide, top-aligned) + content; steps separated by 1 pt `ruleSoft`, 14 vertical padding. The answer can reference the student's ink ("Senin bulduğun kökler doğru.").
   - **Final answer box**: 1 pt `ruleStrong` outline, radius 8, padding 12/14: `eyebrow` "CEVAP / ANSWER" · 1 pt vertical rule · answer text (`body`, option letter semibold).
   - **Graph block**: radius 8, `surfaceSunken`, 1 pt `rule`; header strip (`eyebrow` "GRAFİK / GRAPH" + the function in inline math, 1 pt `ruleSoft` below); plot height 176 (card) / 220 (sheet, panel). Swift Charts `LineMark` 2.5 pt `aiLine`; gridlines 1 pt `ruleSoft`; axes 1 pt `textTertiary`; axis labels SF Mono 10 `textTertiary`; key points = 9 pt circles `surface` fill + 2 pt `aiLine` stroke, with dashed drop lines to the x-axis and `eyebrow` labels "MAKS (1, 6)".
   - Streaming: text appended per token with `.contentTransition(.opacity)`; trailing caret = 8×8 Cobalt square (radius 2) pulsing (`breathe`). Auto-scroll pinned to bottom unless the user scrolled up (then a "↓ Yeni / ↓ New" button: radius 8, `accent`, `onAccent`). Sheet: content fades into `surface` over the last 40 pt above the footer.
3. **Action row** (after done): 38 squares radius 8 with 1 pt `rule`, icons 18 `textSecondary`: `speaker.wave.2` speak (active: `speaker.wave.2.fill` + `.symbolEffect(.variableColor.iterative)`, border `ruleStrong`), `doc.on.doc` copy (→ `checkmark` for 1.2 s). Trailing: **Stronger solve** — height 38, radius 8, **1 pt solid `aiLine` border**, `bolt` + label "Daha güçlü çöz" / "Stronger solve" in `aiLine` 14 semibold (re-runs with Opus).
4. **Follow-up chips**: 2–3 model-suggested + "Daha basit / Simpler", horizontal scroll, height 32, radius 8, 1 pt `rule`, no icons. In the sheet they live in the pinned footer.
5. **Input** (pinned footer with 1 pt `rule` top border, padding 10/18/16): field height 46, radius 10, 1 pt `rule`, `bg` fill, placeholder "Devam sorusu sor…" / "Ask a follow-up…", trailing `mic.fill` (recording: `danger` pulsing 8 pt dot + live waveform in `textPrimary`) and a 34 send square (radius 8, `ai`, white `arrow.up`; 30% when empty).

**Thinking state** (before first token): three 6×6 Cobalt squares (radius 1.5) doing a gentle sequential rise (offset −3, 0.15 s stagger, `breathe`) beside `footnote` `textSecondary` text rotating every 2.5 s: "Okunuyor… → Düşünülüyor… → Yazılıyor…" / "Reading… → Thinking… → Writing…". The surface's 1 pt border becomes `ai` and breathes 40%→100% opacity (no rotating gradient). The page selection outline's dash marches faster (2.4 s) in sync. No spinners.

## 10. AI history sheet

`.sheet` `.large`, title `title` "Sorular" / "Questions", segmented "Bu sayfa / This page | Tümü / All" (track `surfaceSunken`, selected `surface` + 1 pt `rule`). Plain list on `surface`, rows separated by 1 pt `rule` (inset 16), row height 72: crop thumbnail 56×56 radius 6 with 1 pt `rule` · question/chip name `callout` semibold 1 line + first line of answer `footnote` `textSecondary` · trailing page tag (outlined mono, "S. 12" / "P. 12") + date `footnote` `textTertiary`. Section headers by day: `eyebrow` under a 1 pt `rule`. Tap → dismiss, scroll to page, zoom to region, flash the region with the dashed AI outline (2 pulses, 0.5 s each), reopen answer. Swipe: delete. Empty: filled Nib 40 in `ai` + `serifHeadline` "Henüz soru sormadın." + `callout` `textSecondary` "Sihirli kalemle bir bölgeyi çevrele." / "No questions yet. Circle a region with the AI pen."

## 11. Page-margin AI marker

In the page's nearest side margin, vertically aligned to the region top: 22 circle, solid `#FFFDF8` (page-coloured, both modes), 1 pt `#D6CDBA`, filled Nib 12 in `#2F3FD0`. Never drawn into the PDF/exports. Tap → reopen answer and outline region. Opacity 0.75; 1.0 on pointer/Pencil hover (`.onContinuousHover` / Pencil hover).

## 12. Insert solution space

Long-press on page (finger, 0.5 s) → `.contextMenu`-style menu at point: `rectangle.badge.plus` "Çözüm alanı ekle / Insert solution space", `doc.badge.plus` "Sonrasına boş sayfa / Blank page after", `doc.on.clipboard` Paste.
Visual: inserted below the touched line, the page splits — content below slides down (`smooth`) revealing a block of page width × 300 (resizable via bottom grabber, 120–1200). Block bg `solutionPaper` (stays light like the page), faint dotted grid (dots `#1B1915`@10%, 24 pt pitch), 1 pt dashed `#1B1915`@30% top/bottom edges `[4, 4]` visible only while selected. Corner label `eyebrow` `#8C857A` "ÇÖZÜM ALANI / SOLUTION SPACE" fades after 2 s.

## 13. Settings & states

**Settings sheet** (`.medium`/`.large`, `Form`, `.insetGrouped`, section backgrounds `surface`, separators `rule`; section headers in `eyebrow`):
- AI: **Model** picker (`.menu`): Auto (default, `wand.and.stars`), Haiku "Hızlı / Fast", Sonnet "Dengeli / Balanced", Opus "En güçlü / Most capable". **Varsayılan cevap görünümü / Default answer view**: segmented Panel·Sayfa altı | Kart (portrait: Sheet | Card; landscape: Panel | Card). **Daily quota**: row with `number` "34 / 50", below a 4 pt bar (radius 1, track `surfaceSunken`, fill `accent`; ≥ 80% `warning`; 100% `danger`), caption "Gece yarısı sıfırlanır / Resets at midnight".
- AI permission (own section below AI): state "İzin verildi / Allowed", "İzni geri çek / Withdraw permission" (`danger`), privacy link.
- Kalem / Pencil: toggle "Silgiden sonra kaleme dön / Return to pen after eraser"; toggle "Yalnızca Pencil ile çiz / Draw with Pencil only" (finger scrolls).
- Görünüm: toolbar dock picker (Top/Left/Right).
- About: version.

**States** (all use a shared `StatusBanner`: radius 10, height 36, `.floatingChrome(radius: 10)`, leading 3 pt status-colour bar inside the left edge, icon + `footnote` text + optional text action, top-center 12 below the top bar, slides down `smooth`, auto-hide 4 s unless persistent):
- **Offline**: `wifi.slash` `warning` — "Çevrimdışı — çizim ve notlar çalışır, AI bağlanınca gelir." / "Offline — drawing works; AI returns when you're back." Persistent while offline. AI tools render at 50% opacity; tapping them shakes the banner (3 × 6 pt) + warning haptic.
- **AI permission** (`AIConsentSheet`): system sheet before the first AI request, never before note-taking. AI stamp, `title`, three ruled rows (what, who + no ads, accuracy), privacy link; "Şimdi değil / Not now" (outlined) and "İzin ver / Allow" (`ai` fill) at equal size. "Not now" keeps the circle and any typed or drawn input. The rule itself is enforced in `AIClient.request`; raise `AIConsent.currentVersion` when the text changes in substance.
- **Quota exceeded**: in the answer surface instead of the body: `hourglass` 28 `warning`, title `serifHeadline` "Bugünlük AI hakkın doldu" / "You've used today's AI questions", body with reset time, buttons: "Planları gör / See plans" (primary `accent` button) + "Tamam / OK" (1 pt `rule` outlined). Quota ≥ 90%: 6×6 `warning` square on the AI tool group.
- **Error** (network/server): inline in the answer under a 1 pt `rule`: `exclamationmark.triangle` `danger`, "Bir şeyler ters gitti." / "Something went wrong." + "Tekrar dene / Retry" (`arrow.clockwise`, outlined button) — partial streamed text is kept above, dimmed to 60%.
- **Import failure** (library): alert "Bu PDF açılamadı" / "Couldn't open this PDF" with reason.

**App icon** (`icon.svg` → `AppIcon.appiconset/icon-1024.png`): warm paper `#F3EEE3` field, a single ink-black lasso loop (42/1024 stroke, round caps, open tail) drawn by a Cobalt fountain-pen nib with a paper-coloured slit and breather hole and an ink collar. Flat, two colours plus paper, no gradient, readable at 60 pt.

## 14. Theme.swift

Source of truth: `App/Sources/Theme/Theme.swift` (compiles with the iOS 26 SDK, iPadOS 17 target). Public surface (unchanged names, new values):

- `Color(hex:alpha:)`, `Color(light:dark:)`.
- `Theme.Colors`: `canvas`, `bg`, `surface`, `surfaceRaised`, `surfaceSunken`, `stroke` (= `rule`), `textPrimary/Secondary/Tertiary`, `accent`, `accentSoft`, `success`, `warning`, `danger`, `pageShadow`, `solutionPaper`, `flowViolet/flowBlue/flowCyan` (all = `ai`). **New:** `rule`, `ruleSoft`, `ruleStrong`, `onAccent`, `ai`, `aiLine`, `aiSoft`, `onAi`, `aiShimmer`, `pageEdge`.
- `Theme.flowColors` / `flowGradient` / `flowAngular`: all stops Cobalt → render solid. **New:** `Theme.aiShimmerColors` (the lasso-drawing shimmer only).
- `Theme.TileColor` (cases `ink, lagoon, moss, sun, coral, rose, plum, slate`): `top == bottom == fill`, `gradient` is a flat fill. **New:** `fill`, `spine`, `onFill`.
- `Theme.tileSymbols`, `Theme.Ink.*` (new pen/highlighter values, same shapes), `Theme.Font.*` (serif display/title; **new** `eyebrow`, `serifHeadline`, `stepNumber`), `Theme.Space.*`, `Theme.Radius.*` (tighter; **new** `sheet`, `stamp`), **new** `Theme.Line.*`, `Theme.Size.*` (**new** `sheetDetentMedium` 0.45, `sheetDetentLarge` 0.85), `Theme.Motion.*`.
- `Elevation` + `.elevation(_:)` (calm warm shadows), `.hairline(radius:)` (1 pt opaque `rule`), `.floatingChrome(radius:)` (solid `surfaceRaised` + 1 pt rule + `mid` shadow; no material). **New:** `.ruleBelow(_:)`, `.aiStamp()`.

Implementation notes for call sites: text on `accent` and `ai` fills is white in both modes (`onAccent`/`onAi`), so existing `.white` labels stay legible. Prefer `aiLine` over `ai` for strokes and text on dark surfaces.
