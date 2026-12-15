# FlowPen v2 plan (owner-approved 2026-12-15)

Source proposals: docs/proposals/{library,ai,editor}/PROPOSAL.md (+ PNG mockups). Implement them EXCEPT the items
listed under "Out of scope". Quality bar: no crashes, no lag, no data loss; every feature smooth on device.

## Out of scope (owner said no)
- AI "Çalışma / Study" page: no "Takıldıklarım/Mistakes" list, no spaced-repetition review cards, no mini quiz.
  (AI threads are still saved and shown in History as today.)
- Hiding the library sidebar in portrait: keep the sidebar OPEN by default (owner asked earlier), collapsible.
- iCloud sync (later). "Export all / backup to Files" is in scope.

## Owner additions
- Editor top bar: offer BOTH styles as a setting — "Floating" (current bubbles) and "Bar" (single solid bar from
  the editor proposal). Default: Bar.
- PDF dark mode: option to render white PDF pages dark (invert page content only, ink unaffected), plus the
  "dim warm paper" option. Must not hurt performance (GPU compositing, no per-page CPU re-rendering).
- Share/import from other apps: when a PDF arrives (share sheet "Open in FlowPen" / Files), ask where to save:
  pick a subject (ders) or "Other / Diğer" (default notebooks). No share extension target needed.
- NEW "Pocket" (hafıza / çıkartmalar): a small collection of reference images to glance at while studying
  (periodic table, formula sheet…). Save from Photos/Files, from a lasso selection on a page, or from a PDF page
  region. Open a quick drawer from the editor, tap a sticker to float it on screen (draggable, resizable,
  translucent option, pin), close it, reopen later. Global across notebooks. Never inserted into the notebook.

## Ownership (one owner per file; ask the integrator before touching others)
| Area | Owner | Files |
|---|---|---|
| Library + share import + settings + onboarding | Library agent | App/Sources/Library/**, FlowPenApp.swift, Library.xcstrings, UITests/LibraryTests.swift, Core/LibraryStore.swift (additive API only) |
| AI flow | AI agent | App/Sources/AI/**, App/Resources/Web/**, AI.xcstrings, UITests/AITests.swift, worker/src/index.js (integrator deploys) |
| Editor phase A (chrome, panels, navigation, pages, dark modes, gestures, landscape) | Editor agent | App/Sources/Editor/** except InkEngine tool internals, Editor.xcstrings, UITests/EditorTests.swift |
| Editor phase B (ink tools, lasso actions, solution space, alignment) | Editor agent, AFTER phase A | App/Sources/Editor/**, InkCore/** |
| Pocket (stickers) | Pocket agent | App/Sources/Pocket/**, App/Sources/Core/PocketStore.swift, App/Resources/Pocket.xcstrings, UITests/PocketTests.swift |
| Core models/contracts | integrator | App/Sources/Core/** (additive changes by owners as noted) |

## Pocket ↔ Editor contract
- Core/PocketStore.swift (Pocket agent): `@MainActor final class PocketStore: ObservableObject { static let shared;
  func add(image: UIImage, title: String?) -> PocketItem; ... }`.
- App/Sources/Pocket (Pocket agent): `struct PocketLayer: View { init(isDrawerOpen: Binding<Bool>) }` — a full-size
  overlay the editor places on top of the canvas (passes touches through where empty); hosts the drawer and the
  floating stickers.
- Editor (phase B): a toolbar/bar button toggles the drawer; the lasso action strip gets "Save to Pocket"
  (renders the selection region of page + ink to an image and calls PocketStore.shared.add).

## Process
Agents: parse-check with ~/.local/swift/usr/bin/swiftc -parse; no git; reply with summary + risks. Integrator
commits, runs CI (UI tests on simulator), dispatches fixes, then an independent reviewer pass, then TestFlight.
