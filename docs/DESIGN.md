# FlowPen — Design Spec v1

iPadOS 17+, SwiftUI. Implement from this doc and `Theme.swift` (section 14). All values in pt.

## 0. Visual direction

- **Calm paper, quiet chrome.** The PDF is the hero. The chrome is warm off-white (dark: deep ink-blue graphite), sits on materials, and steps back.
- **One accent, one magic.** UI accent is **Ink** (a deep indigo-blue). AI gets its own language, the **Flow gradient** (violet → blue → cyan), used *only* for AI surfaces, so "magic" is always easy to spot.
- **Rounded, soft, tactile.** SF Rounded for the brand and numbers, SF Pro for reading. Continuous corners (`.continuous`) everywhere. Soft two-layer shadows, never hard lines.
- **Motion is springy but brief.** Short springs, no bounce on content, a small bounce on tool selection only.

## 1. Color tokens (light / dark)

| Token | Light | Dark | Use |
|---|---|---|---|
| `canvas` | `#EFEDE8` | `#121418` | Editor background behind pages |
| `bg` | `#F7F6F2` | `#0E1013` | Library background |
| `surface` | `#FFFFFF` | `#1A1D23` | Cards, sheets, tiles |
| `surfaceRaised` | `#FFFFFF` | `#22262E` | Popovers, toolbar (under material) |
| `surfaceSunken` | `#ECEAE4` | `#16181D` | Search field, segmented track |
| `stroke` | `#1C1E24` @ 8% | `#FFFFFF` @ 9% | Hairlines (0.5pt) |
| `textPrimary` | `#1C1E24` | `#F2F1EE` | |
| `textSecondary` | `#5E6270` | `#A3A7B3` | |
| `textTertiary` | `#9296A3` | `#6C717E` | Dates, placeholders |
| `accent` (Ink) | `#3B4FD8` | `#7D8CFF` | Buttons, selection, links |
| `accentSoft` | `#3B4FD8` @ 12% | `#7D8CFF` @ 18% | Selected backgrounds |
| `success` | `#2F9E6B` | `#4CC38A` | |
| `warning` | `#D98A1F` | `#F2B04E` | Quota low, offline |
| `danger` | `#D64545` | `#FF6B6B` | Delete, errors |
| `pageShadow` | `#000000` @ 8% | `#000000` @ 45% | PDF page shadow |

**Flow gradient (AI)**: `#8B5CF6` (violet) → `#3B82F6` (blue) → `#22D3EE` (cyan). Same in both modes; in dark add +10% opacity glow. Never use it for non‑AI UI.

**Notebook tile colors (8)** — tile fill is a vertical gradient top→bottom (light / dark adjust only brightness):

| Name | Top | Bottom | Dark top | Dark bottom |
|---|---|---|---|---|
| Ink | `#5A6CF0` | `#3B4FD8` | `#4A5AD0` | `#2F3FB0` |
| Lagoon | `#2CC5C0` | `#149A9B` | `#22A6A2` | `#0F7C7D` |
| Moss | `#7CC36A` | `#4E9A4A` | `#66A657` | `#3D7C3A` |
| Sun | `#FFC94D` | `#F2A516` | `#E0AE3A` | `#C98510` |
| Coral | `#FF8A70` | `#EE5D4A` | `#E0705A` | `#C24A3A` |
| Rose | `#F27BAA` | `#D9518A` | `#D06690` | `#B03F70` |
| Plum | `#A780F0` | `#7E57D6` | `#8D69D6` | `#6646B4` |
| Slate | `#8D95A6` | `#5F6778` | `#737B8C` | `#4A5262` |

Tile glyph: white @ 95%, SF Symbol `.font(.system(size: 34, weight: .semibold))`.

**Pen colors (6)**: Black `#1C1E24` (dark mode renders `#F2F1EE` only if "invert ink" setting; default stays as authored), Ink Blue `#2F54EB`, Red `#E5484D`, Green `#30A46C`, Purple `#8E4EC6`, Orange `#F76B15`.
**Pen widths (3)**: 1.5 / 3 / 5.5 pt (PencilKit `.pen` width).
**Highlighter (5)**, alpha 0.35, PencilKit `.marker`, width 14 / 22 / 32: Yellow `#FFE45C`, Green `#7EF29A`, Blue `#7CC8FF`, Pink `#FF8FC7`, Orange `#FFB35C`.

## 2. Typography

| Token | Font | Size / weight | Use |
|---|---|---|---|
| `display` | SF Rounded | 34 bold | Library title "FlowPen"/"Kütüphane" |
| `title` | SF Rounded | 22 semibold | Sheet titles |
| `headline` | SF Pro | 17 semibold | Notebook title in editor, card titles |
| `body` | SF Pro | 17 regular | AI answer body (line spacing 4) |
| `callout` | SF Pro | 15 regular | Lists, settings rows |
| `subhead` | SF Pro | 15 medium | Tile name |
| `footnote` | SF Pro | 13 regular | Dates, metadata |
| `caption` | SF Rounded | 12 semibold | Chips, badges, page pill |
| `mono` | SF Mono | 15 regular | Code / inline formulas fallback |
| `number` | SF Rounded | 15 semibold, `.monospacedDigit()` | Page indicator, quota |

All support Dynamic Type via `relativeTo:`; cap with `.dynamicTypeSize(...DynamicTypeSize.xxxLarge)` on chrome (toolbar, pill, chips).

## 3. Spacing, radii, elevation

- **Spacing scale**: 2, 4, 8, 12, 16, 20, 24, 32, 48. Screen margins: 24 (library), 16 (sheets). Grid gutter 20.
- **Radii** (all `.continuous`): chip 10 / pill full capsule, button 12, field 12, tile 20, card 22, panel 24, sheet 28 (system), toolbar 22, PDF page 4.
- **Touch targets**: min 44×44. Toolbar buttons 44×44 with 36×36 visible highlight.
- **Shadows** (two layers, apply both):
  - `low` (tiles, page pill): `black@6% r2 y1` + `black@6% r10 y4`
  - `mid` (toolbar, chips, popovers): `black@8% r3 y1` + `black@10% r20 y8`
  - `high` (floating AI card, drag state): `black@10% r4 y2` + `black@16% r36 y16`
  - Dark mode: multiply opacity ×2.5 and add a 0.5pt `stroke` border instead of relying on shadow.
- **Materials**: toolbar, page pill, chips → `.regularMaterial`; floating AI card → `.ultraThinMaterial` + `surface@55%` overlay for legibility; side panel → `surface` solid (reading comfort); sheets → system sheet background.

## 4. Motion & haptics

| Token | Value | Use |
|---|---|---|
| `snappy` | `.spring(response: 0.28, dampingFraction: 0.86)` | Tool select, chip appear, toggles |
| `smooth` | `.spring(response: 0.42, dampingFraction: 0.9)` | Panels, sheets, re-dock |
| `bouncy` | `.spring(response: 0.35, dampingFraction: 0.68)` | Active tool icon lift only |
| `fade` | `.easeOut(duration: 0.18)` | Opacity changes |
| `flow` | `.linear(duration: 2.4).repeatForever(autoreverses: false)` | AI gradient phase |
| `breathe` | `.easeInOut(duration: 1.6).repeatForever(autoreverses: true)` | AI thinking glow |

Haptics (`UIImpactFeedbackGenerator` / `.sensoryFeedback` on iOS 17):
- Tool change: `.selection`. Toolbar re-dock snap: `.impact(weight: .medium)`. AI lasso closed: `.impact(flexibility: .soft, intensity: 0.7)`. Answer finished: `.success`. Error / quota: `.warning`. Delete confirm: `.impact(weight: .heavy)`.
- Respect Reduce Motion: replace `flow`/`breathe` with static gradient + 0.6→1 opacity fade; springs → `fade`.

## 5. Library (home)

Layout: `NavigationSplitView` — sidebar (subjects) + detail (grid). Portrait: sidebar collapses (`.automatic`), and a horizontal **filter chip row** appears under the title instead.

- **Sidebar** (`.listStyle(.sidebar)`, bg `bg`): "All Notebooks" `books.vertical`, "Recent" `clock`, then Subjects (user folders), each with a 10pt color dot; "New Subject" `plus` row at bottom (`textSecondary`). Selected row: `accentSoft` fill, radius 10.
- **Header**: large title (`display`), right side: sort menu (`arrow.up.arrow.down`, only "Recent" for v1, shown disabled-label), and **Import PDF** primary button: capsule, `accent` fill, white `subhead` text, icon `plus`, height 40, padding h16, shadow `low`. Label: "PDF İçe Aktar" / "Import PDF".
- **Search**: `.searchable(placement: .toolbar)`; field bg `surfaceSunken`, radius 12; placeholder "Defterlerde ara" / "Search notebooks". Live filters by name.
- **Grid**: `LazyVGrid(.adaptive(minimum: 180, maximum: 220), spacing: 20)`, sorted by lastOpened desc.
- **Notebook card** (width ≈ 200):
  - Cover tile: aspect 3:4, radius 20, color gradient fill, SF Symbol centered, subtle top highlight (white@18% linear to clear, top 40%), shadow `low`. Bottom-right inside tile: page count badge — capsule, black@22%, white `caption`, "240 s." / "240 pp".
  - Below (spacing 8): name `subhead` `textPrimary` 2 lines; date `footnote` `textTertiary` relative ("Dün", "2 sa önce" / "Yesterday", "2h ago" via `RelativeDateTimeFormatter`).
  - Press: scale 0.97 with `snappy`. Opening: `matchedTransitionSource`-style zoom (iOS 18: `.navigationTransition(.zoom)`; iOS 17: crossfade + scale 0.96→1).
- **Context menu** (`.contextMenu` with preview = enlarged tile):
  `pencil` Rename/Yeniden adlandır · `paintpalette` Color & Icon/Renk ve simge · `folder` Move to Subject/Konuya taşı · `square.and.arrow.up` Export PDF/PDF dışa aktar · Divider · `trash` Delete/Sil (role `.destructive`, confirm alert).
- **Color & Icon sheet** (`.presentationDetents([.medium])`): live preview tile 120pt top; 8 color swatches (36pt circles, selected = 3pt `accent` ring offset 3); icon grid 6 columns, 48pt cells, radius 12, selected `accentSoft`. Icons: `book.closed`, `function`, `atom`, `flask`, `leaf`, `globe.europe.africa`, `text.book.closed`, `character.book.closed`, `brain.head.profile`, `chart.xyaxis.line`, `building.columns`, `music.note`, `paintbrush.pointed`, `laptopcomputer`, `stethoscope`, `scalemass`, `pencil.and.ruler`, `graduationcap`.
- **Empty state**: centered, max width 360. Illustration: three stacked tiles (Plum, Ink, Lagoon) rotated −8°, 0°, 8°, 72×96 each. Title `title`: "Henüz defter yok" / "No notebooks yet". Body `callout` `textSecondary`: "Bir PDF içe aktar, kalemle çalışmaya başla." / "Import a PDF and start studying with your Pencil." Button: Import PDF (same as header). Also accept drag-and-drop (`.dropDestination(for: URL.self)`) — on hover, grid border dashes 2pt `accent`, radius 24.

## 6. Notebook editor

- **Canvas**: `canvas` color, pages centered, max page width = min(container − 64, 900). Page gap 16. Page: radius 4, shadow `pageShadow r16 y4`. Continuous vertical scroll (PDFView `.singlePageContinuous` + PencilKit overlay per page). Pinch zoom 0.75–4×.
- **Top bar**: no system nav bar; custom 56pt bar overlaid on canvas with `.regularMaterial` that fades in only when scrolled > 8pt (otherwise transparent). Always visible (never auto-hides).
  - Left: `chevron.left` (44 target) + title `headline`, tap title → rename inline.
  - Right (spacing 4): `magnifyingglass` search, `square.grid.2x2` thumbnails, `sparkles.rectangle.stack` AI history, `ellipsis.circle` more. Icons 18pt medium, `textSecondary`; pressed → `accentSoft` circle 36.
  - More menu: `square.and.arrow.up` Export PDF / PDF dışa aktar · `doc.badge.plus` Insert blank page / Boş sayfa ekle · `gearshape` Settings / Ayarlar.
- **Floating toolbar** (horizontal when docked top, vertical when left/right):
  - Container: `.regularMaterial`, radius 22, 0.5pt `stroke` border, shadow `mid`, padding 6, item spacing 2. Top dock: centered, 12pt below top bar. Left/right dock: vertically centered, 12pt from edge.
  - Order: `hand.raised` Hand · `pencil.tip` Pen · `highlighter` Highlighter · `eraser` Eraser (stroke mode: `eraser.line.dashed`) · `lasso` Lasso · divider · **AI lasso** `wand.and.sparkles` · **AI page** `sparkles` · divider · `arrow.uturn.backward` Undo · `arrow.uturn.forward` Redo.
  - Item 44×44, icon 20pt. Pen/highlighter icon tinted with current color (`.symbolRenderingMode(.palette)`), plus a 4pt current-color dot under (horizontal) or beside (vertical) the icon.
  - Active tool: 36×36 `accentSoft` rounded-rect (radius 12) behind, icon `accent`, `bouncy` lift (offset −1, scale 1.06). AI tools when active: background is the Flow gradient @ 18% with icon filled by gradient (`.foregroundStyle(Theme.flowGradient)`).
  - Undo/Redo disabled: opacity 0.3.
  - **Re-dock**: long-press 0.3s on toolbar (or drag its 24×4 grabber capsule, `textTertiary`, at leading end) → lifts (scale 1.03, shadow `high`), follows finger; three ghost dock targets appear (dashed 1.5pt `accent`@40% outlines at top/left/right). Release snaps to nearest by `smooth`, haptic medium. Persist in `@AppStorage("toolbarDock")`.
- **Tool options tray** (tap active tool again): popover anchored to tool, arrow edge toward toolbar, `.presentationCompactAdaptation(.popover)`. Content padding 12, bg `surfaceRaised`, radius 18.
  - Pen: row of 6 color swatches (30pt circles, selected: 2pt white inner ring + 2pt color outer ring), divider, 3 width options shown as horizontal line samples (40×28 cells, selected `accentSoft`).
  - Highlighter: 5 swatches (drawn as rounded rect 30×18 at 35% alpha), 3 widths.
  - Eraser: segmented "Kısmi / Partial" (`eraser`) | "Çizgi / Stroke" (`eraser.line.dashed`); toggle "Kalemine dön / Return to pen" (auto-return after one erase gesture).
  - Lasso/Hand: no tray.
- **Page indicator pill**: bottom-right, 20pt insets. Capsule, `.regularMaterial`, shadow `low`, height 32, h-padding 12, `number` font: "12 / 240" (current `textPrimary`, "/ 240" `textTertiary`). Fades to 40% opacity after 2s idle, 100% while scrolling. Tap → morphs (`smooth`, matched geometry) into a 120pt-wide field with numeric keypad, "Git / Go" return key; invalid → shake (3 × 6pt, 0.3s) + warning haptic.

## 7. Thumbnails sheet

`.sheet` with `.presentationDetents([.large])`, title `title` "Sayfalar" / "Pages", close `xmark` (circle button 30, `surfaceSunken`). `LazyVGrid(.adaptive(minimum: 132), spacing: 16)`. Thumb: page render, radius 6, shadow `low`; label `caption` `textSecondary` below. Current page: 2.5pt `accent` border + label `accent`. Pages with AI questions show an 8pt Flow-gradient dot top-right. Tap → dismiss + scroll with `smooth`. Pinned search field at top for "page number" jump.

## 8. AI lasso

- **Drawing**: stroke width 3, round caps, filled with an angular-feeling *linear* Flow gradient along the path whose phase animates (`flow`, gradient start/end points move along the bounding box). Overlay a 6pt-wide copy at 25% opacity with `.blur(radius: 6)` for shimmer. Render with `Canvas` + `TimelineView(.animation)`.
- **Closing** (path auto-closes on lift): animate to a selection outline: 2pt Flow gradient stroke, dash `[6, 4]` with dash phase animating slowly (8s loop), outer glow (`.shadow(color: #8B5CF6@35%, radius: 12)`), fill inside `#3B82F6` @ 6%. Transition: `snappy`, haptic soft.
- **Chips** appear 12pt beside the selection bbox (prefer right; flip left/below if clipped), staggered fade+scale 0.9→1, 25ms apart, `snappy`. Layout: wrapping flow, max width 320, spacing 8.
  - Chip: capsule, height 32, h-padding 12, `.regularMaterial`, 0.5pt `stroke`, shadow `mid`, `caption` font (13 medium SF Rounded acceptable), leading SF Symbol 13pt in gradient. Pressed: scale 0.96, fill `accentSoft`.
  - First chip ("Step-by-step") is the default: Flow gradient fill, white text.
  - "Ask…" chip expands in place into a field (width 300, height 40, radius 20) with `mic.fill` button and `arrow.up.circle.fill` send (gradient).
  - Dismiss: tap outside / any tool change → fade out 0.15s.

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

**AI page button** (`sparkles`): briefly sweeps a Flow-gradient scanline down the visible page (0.6s, easeInOut, 20% opacity), then shows the same chips anchored to toolbar.

## 9. Answer UI

Mode toggle button in answer header: `sidebar.right` ↔ `rectangle.on.rectangle` (`@AppStorage("answerMode")`). Switch animates with `smooth`.

**(a) Side panel**: trailing, full height below top bar, width default 420, drag handle on leading edge (4×40 capsule, `textTertiary`) resizes 380–460. Bg `surface`, leading 0.5pt `stroke`, shadow `mid`. Canvas shifts left (pages re-center) rather than being covered.
**(b) Floating card**: width 400, max height 60% of screen, radius 24, `.ultraThinMaterial` + `surface`@55%, 0.5pt `stroke`, shadow `high`. Draggable by header; releases with `smooth` and clamps to safe area. Default position: next to selection.

**Common structure** (padding 16, spacing 12):
1. **Header** (height 44): crop thumbnail 32×32 radius 8 · title `headline` truncated (chip name, e.g. "Adım adım") · **model badge**: capsule h20, `caption`, text `accent`, bg `accentSoft`, e.g. "Sonnet" (Opus badge uses Flow gradient text) · spacer · mode toggle · `xmark`.
2. **Body**: scroll, `body` font, line spacing 4, paragraph spacing 12. Math: inline and block LaTeX rendered (native renderer, e.g. SwiftMath via SPM if approved; otherwise a KaTeX WKWebView block); block math centered, horizontally scrollable, 8pt vertical margin. Step lists: numbered with 22pt circular step badges (`accentSoft` bg, `accent` `caption` number).
   - **Graph block**: card radius 16, bg `surfaceSunken`, height 220, Swift Charts `LineMark`, line 2.5pt `accent`, axes `textTertiary`, gridlines `stroke`. Caption below `footnote`.
   - Streaming: text appended per token with `.contentTransition(.opacity)`; trailing caret = 8×8 Flow-gradient circle pulsing (`breathe`). Auto-scroll pinned to bottom unless user scrolled up (then show "↓ Yeni / ↓ New" capsule).
3. **Action row** (after done, icons 17pt in 36 circles, `textSecondary`): `speaker.wave.2` speak (active: `speaker.wave.2.fill` + animated `.symbolEffect(.variableColor.iterative)`), `doc.on.doc` copy (→ `checkmark` for 1.2s), `bolt.circle` **Stronger solve** (text button, capsule, 1pt Flow-gradient border, label "Daha güçlü çöz" / "Stronger solve" — re-runs with Opus).
4. **Follow-up chips**: 2–3 model-suggested + "Daha basit / Simpler", horizontal scroll, same chip style.
5. **Input**: field height 44, radius 22, bg `surfaceSunken`, placeholder "Devam sorusu sor…" / "Ask a follow-up…", trailing `mic.fill` (recording: red pulsing dot + live waveform) and `arrow.up.circle.fill` (gradient, disabled 30%).

**Thinking state** (before first token): three 8pt dots in Flow colors doing a gentle sequential rise (offset −4, 0.15s stagger, `breathe`) beside text `footnote` `textSecondary` rotating every 2.5s: "Okunuyor… → Düşünülüyor… → Yazılıyor…" / "Reading… → Thinking… → Writing…". The card border shows a slow rotating Flow gradient (`AngularGradient`, 3s/turn, 1.5pt). The page selection outline breathes in sync. No spinners.

## 10. AI history sheet

`.sheet` `.large`, title "Sorular" / "Questions", segmented "Bu sayfa / This page | Tümü / All". List rows (`.insetGrouped`, row height 72): crop thumbnail 56×56 radius 10 (shadow `low`) · question/chip name `callout` 1 line + first line of answer `footnote` `textSecondary` · trailing page badge capsule `caption` "s. 12" / "p. 12" + date `footnote` `textTertiary`. Tap → dismiss, scroll to page, zoom to region, flash the region with Flow outline (2 pulses, 0.5s each), reopen answer. Swipe: delete. Empty: `sparkles` 40pt gradient + "Henüz soru sormadın. Sihirli kalemle bir bölgeyi çevrele." / "No questions yet. Circle a region with the AI pen."

## 11. Page-margin AI marker

In page's nearest side margin, vertically aligned to region top: 22pt circle, `.regularMaterial`, 0.5pt stroke, `sparkle` 11pt in Flow gradient. Never drawn into the PDF/exports. Tap → reopen answer and outline region. Always shown at opacity 0.7; 1.0 on pointer/Pencil hover (`.onContinuousHover` / Pencil hover).

## 12. Insert solution space

Long-press on page (finger, 0.5s) → `.contextMenu`-style menu at point: `rectangle.badge.plus` "Çözüm alanı ekle / Insert solution space", `doc.badge.plus` "Sonrasına boş sayfa / Blank page after", `doc.on.clipboard` Paste.
Visual: inserted below the touched line, the page splits — content below slides down (`smooth`) revealing a block of the page width × 300 (resizable via bottom grabber, 120–1200). Block bg: paper white (`#FFFFFF`, dark `#F5F4F0` — stays light like the page), faint dotted grid (dots `#1C1E24`@10%, 24pt pitch), 1pt dashed top/bottom edges `accent`@35% visible only while selected. Corner label `caption` `textTertiary` "Çözüm alanı / Solution space" fades after 2s.

## 13. Settings & states

**Settings sheet** (`.medium`/`.large`, `Form`, `.insetGrouped`):
- AI: **Model** picker (`.menu`): Auto (default, `wand.and.stars`), Haiku "Hızlı / Fast", Sonnet "Dengeli / Balanced", Opus "En güçlü / Most capable". **Varsayılan cevap görünümü / Default answer view**: segmented Panel | Kart/Card. **Daily quota**: row with `number` "34 / 50", below a 6pt capsule progress bar (fill `accent`; ≥ 80% `warning`; 100% `danger`), caption "Gece yarısı sıfırlanır / Resets at midnight".
- Kalem / Pencil: toggle "Silgiden sonra kaleme dön / Return to pen after eraser"; toggle "Yalnızca Pencil ile çiz / Draw with Pencil only" (finger scrolls).
- Görünüm: toolbar dock picker (Top/Left/Right).
- About: version.

**States** (all use a shared `StatusBanner`: capsule, height 36, `.regularMaterial`, icon + `footnote` text + optional action, top-center below top bar, slides down `smooth`, auto-hide 4s unless persistent):
- **Offline**: `wifi.slash` `warning` — "Çevrimdışı — çizim ve notlar çalışır, AI bağlanınca gelir." / "Offline — drawing works; AI returns when you're back." Persistent while offline. AI tools render at 50% opacity; tapping them shakes the banner (3 × 6pt) + warning haptic.
- **Quota exceeded**: in answer surface instead of body: `hourglass` 28pt `warning`, title "Bugünlük AI hakkın doldu" / "You've used today's AI questions", body with reset time, buttons: "Planları gör / See plans" (accent capsule) + "Tamam / OK" (plain). Quota ≥ 90%: small `warning` dot on the AI tool icons.
- **Error** (network/server): inline in answer, `exclamationmark.triangle` `danger`, "Bir şeyler ters gitti." / "Something went wrong." + "Tekrar dene / Retry" (`arrow.clockwise`) — partial streamed text is kept above, dimmed to 60%.
- **Import failure** (library): alert "Bu PDF açılamadı" / "Couldn't open this PDF" with reason.

## 14. Theme.swift

```swift
import SwiftUI
import UIKit

// MARK: - Helpers

extension Color {
    /// Hex like 0x3B4FD8, optional alpha.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    /// Dynamic light/dark color.
    init(light: Color, dark: Color) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }
}

// MARK: - Theme

enum Theme {

    // MARK: Colors
    enum Colors {
        static let canvas        = Color(light: Color(hex: 0xEFEDE8), dark: Color(hex: 0x121418))
        static let bg            = Color(light: Color(hex: 0xF7F6F2), dark: Color(hex: 0x0E1013))
        static let surface       = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0x1A1D23))
        static let surfaceRaised = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0x22262E))
        static let surfaceSunken = Color(light: Color(hex: 0xECEAE4), dark: Color(hex: 0x16181D))
        static let stroke        = Color(light: Color(hex: 0x1C1E24, alpha: 0.08), dark: Color(hex: 0xFFFFFF, alpha: 0.09))

        static let textPrimary   = Color(light: Color(hex: 0x1C1E24), dark: Color(hex: 0xF2F1EE))
        static let textSecondary = Color(light: Color(hex: 0x5E6270), dark: Color(hex: 0xA3A7B3))
        static let textTertiary  = Color(light: Color(hex: 0x9296A3), dark: Color(hex: 0x6C717E))

        static let accent        = Color(light: Color(hex: 0x3B4FD8), dark: Color(hex: 0x7D8CFF))
        static let accentSoft    = Color(light: Color(hex: 0x3B4FD8, alpha: 0.12), dark: Color(hex: 0x7D8CFF, alpha: 0.18))
        static let success       = Color(light: Color(hex: 0x2F9E6B), dark: Color(hex: 0x4CC38A))
        static let warning       = Color(light: Color(hex: 0xD98A1F), dark: Color(hex: 0xF2B04E))
        static let danger        = Color(light: Color(hex: 0xD64545), dark: Color(hex: 0xFF6B6B))
        static let pageShadow    = Color(light: Color.black.opacity(0.08), dark: Color.black.opacity(0.45))
        static let solutionPaper = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0xF5F4F0))

        // AI Flow
        static let flowViolet = Color(hex: 0x8B5CF6)
        static let flowBlue   = Color(hex: 0x3B82F6)
        static let flowCyan   = Color(hex: 0x22D3EE)
    }

    static let flowColors: [Color] = [Colors.flowViolet, Colors.flowBlue, Colors.flowCyan]
    static let flowGradient = LinearGradient(colors: flowColors,
                                             startPoint: .topLeading, endPoint: .bottomTrailing)
    static let flowAngular = AngularGradient(colors: flowColors + [Colors.flowViolet], center: .center)

    // MARK: Notebook tile colors
    enum TileColor: String, CaseIterable, Identifiable, Codable {
        case ink, lagoon, moss, sun, coral, rose, plum, slate
        var id: String { rawValue }

        private var hexes: (top: UInt32, bottom: UInt32, darkTop: UInt32, darkBottom: UInt32) {
            switch self {
            case .ink:    return (0x5A6CF0, 0x3B4FD8, 0x4A5AD0, 0x2F3FB0)
            case .lagoon: return (0x2CC5C0, 0x149A9B, 0x22A6A2, 0x0F7C7D)
            case .moss:   return (0x7CC36A, 0x4E9A4A, 0x66A657, 0x3D7C3A)
            case .sun:    return (0xFFC94D, 0xF2A516, 0xE0AE3A, 0xC98510)
            case .coral:  return (0xFF8A70, 0xEE5D4A, 0xE0705A, 0xC24A3A)
            case .rose:   return (0xF27BAA, 0xD9518A, 0xD06690, 0xB03F70)
            case .plum:   return (0xA780F0, 0x7E57D6, 0x8D69D6, 0x6646B4)
            case .slate:  return (0x8D95A6, 0x5F6778, 0x737B8C, 0x4A5262)
            }
        }
        var top: Color    { Color(light: Color(hex: hexes.top), dark: Color(hex: hexes.darkTop)) }
        var bottom: Color { Color(light: Color(hex: hexes.bottom), dark: Color(hex: hexes.darkBottom)) }
        var gradient: LinearGradient {
            LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        }
    }

    static let tileSymbols: [String] = [
        "book.closed", "function", "atom", "flask", "leaf", "globe.europe.africa",
        "text.book.closed", "character.book.closed", "brain.head.profile", "chart.xyaxis.line",
        "building.columns", "music.note", "paintbrush.pointed", "laptopcomputer",
        "stethoscope", "scalemass", "pencil.and.ruler", "graduationcap"
    ]

    // MARK: Ink
    enum Ink {
        static let pens: [UIColor] = ([0x1C1E24, 0x2F54EB, 0xE5484D, 0x30A46C, 0x8E4EC6, 0xF76B15] as [UInt32])
            .map { UIColor(Color(hex: $0)) }
        static let penWidths: [CGFloat] = [1.5, 3, 5.5]
        static let highlighterAlpha: CGFloat = 0.35
        static let highlighters: [UIColor] = ([0xFFE45C, 0x7EF29A, 0x7CC8FF, 0xFF8FC7, 0xFFB35C] as [UInt32])
            .map { UIColor(Color(hex: $0)) }
        static let highlighterWidths: [CGFloat] = [14, 22, 32]
    }

    // MARK: Typography
    enum Font {
        static let display  = SwiftUI.Font.system(size: 34, weight: .bold, design: .rounded)
        static let title    = SwiftUI.Font.system(size: 22, weight: .semibold, design: .rounded)
        static let headline = SwiftUI.Font.system(.headline)
        static let body     = SwiftUI.Font.system(.body)
        static let callout  = SwiftUI.Font.system(.callout)
        static let subhead  = SwiftUI.Font.system(.subheadline, weight: .medium)
        static let footnote = SwiftUI.Font.system(.footnote)
        static let caption  = SwiftUI.Font.system(size: 12, weight: .semibold, design: .rounded)
        static let chip     = SwiftUI.Font.system(size: 13, weight: .medium, design: .rounded)
        static let mono     = SwiftUI.Font.system(.callout, design: .monospaced)
        static let number   = SwiftUI.Font.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit()
    }

    // MARK: Spacing
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
        static let huge: CGFloat = 48
        static let screenMargin: CGFloat = 24
        static let gridGutter: CGFloat = 20
        static let pageGap: CGFloat = 16
    }

    // MARK: Radii
    enum Radius {
        static let page: CGFloat = 4
        static let chip: CGFloat = 10
        static let button: CGFloat = 12
        static let field: CGFloat = 12
        static let popover: CGFloat = 18
        static let tile: CGFloat = 20
        static let card: CGFloat = 22
        static let toolbar: CGFloat = 22
        static let panel: CGFloat = 24
    }

    // MARK: Sizes
    enum Size {
        static let hitTarget: CGFloat = 44
        static let toolHighlight: CGFloat = 36
        static let chipHeight: CGFloat = 32
        static let pagePillHeight: CGFloat = 32
        static let topBarHeight: CGFloat = 56
        static let panelWidthDefault: CGFloat = 420
        static let panelWidthRange: ClosedRange<CGFloat> = 380...460
        static let floatingCardWidth: CGFloat = 400
        static let marginMarker: CGFloat = 22
    }

    // MARK: Motion
    enum Motion {
        static let snappy  = Animation.spring(response: 0.28, dampingFraction: 0.86)
        static let smooth  = Animation.spring(response: 0.42, dampingFraction: 0.9)
        static let bouncy  = Animation.spring(response: 0.35, dampingFraction: 0.68)
        static let fade    = Animation.easeOut(duration: 0.18)
        static let flow    = Animation.linear(duration: 2.4).repeatForever(autoreverses: false)
        static let breathe = Animation.easeInOut(duration: 1.6).repeatForever(autoreverses: true)
        static let chipStagger: Double = 0.025
    }
}

// MARK: - Shadows

enum Elevation { case low, mid, high }

private struct ElevationModifier: ViewModifier {
    let level: Elevation
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let k: Double = scheme == .dark ? 2.5 : 1
        let (a1, r1, y1, a2, r2, y2): (Double, CGFloat, CGFloat, Double, CGFloat, CGFloat) = {
            switch level {
            case .low:  return (0.06, 2, 1, 0.06, 10, 4)
            case .mid:  return (0.08, 3, 1, 0.10, 20, 8)
            case .high: return (0.10, 4, 2, 0.16, 36, 16)
            }
        }()
        return content
            .shadow(color: .black.opacity(min(a1 * k, 1)), radius: r1, x: 0, y: y1)
            .shadow(color: .black.opacity(min(a2 * k, 1)), radius: r2, x: 0, y: y2)
    }
}

extension View {
    func elevation(_ level: Elevation) -> some View {
        modifier(ElevationModifier(level: level))
    }

    /// Hairline border matching a continuous rounded rect.
    func hairline(radius: CGFloat) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.Colors.stroke, lineWidth: 0.5)
        )
    }

    /// Standard floating chrome: material + hairline + mid shadow.
    func floatingChrome(radius: CGFloat = Theme.Radius.toolbar) -> some View {
        background(.regularMaterial,
                   in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .hairline(radius: radius)
            .elevation(.mid)
    }
}
```
