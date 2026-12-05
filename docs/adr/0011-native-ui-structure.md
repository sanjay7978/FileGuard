# ADR-0011: Native UI structure, demo data path, and two SwiftUI layout rules

- Status: Accepted (Phase 4)
- Date: 2026-12-05

## Decisions
1. **One main window: `NavigationSplitView` + inspector.** The sidebar holds the implemented screens (Dashboard, Activity, Find a File, Folders) and a separate **"Coming Later"** section (Incidents, Recovery, Developer Sessions) where each item is badged with its roadmap phase. Those screens are honest placeholders that show no data. File details open in a right-hand `.inspector`, so any list can show a file's history without losing its place.
2. **Native controls:** `Table` for Activity and Folders (sortable, resizable, keyboard navigable, context menus), Swift Charts for activity, `ContentUnavailableView` for empty states, a tabbed `Settings` scene, `MenuBarExtra`. SF Symbols only. System semantic colours, so light and dark mode adapt automatically.
3. **View models per screen** (`DashboardModel`, `ActivityModel`, `SearchModel`, `FileDetailModel`) are `@MainActor @Observable`. They hold only state; every query runs in the `FileGuardDatabase` actor. Screens refresh with `.task(id: dataVersion)` plus a debounce (150–600 ms), so event bursts are coalesced into one query and the UI stays responsive.
4. **Demo mode uses the real code path:** an in-memory `FileGuardDatabase` seeded by `DemoData` (never written to disk). Every demo event has `origin = .demo` and a "Demo data" note, and the UI shows a demo banner, DEMO badges and "Demo file — not on this Mac". Folder actions are disabled in demo mode.
5. **Honesty rules in the UI:** "Removed from folder", never "Deleted". The observed time is labelled as such. Reveal in Finder only after checking that the file exists at that path *now*. Recovery guidance never claims a copy exists.
6. **Keyboard:** ⌘1–⌘4 switch screens, ⌘F finds a file, ⌘⇧N adds a folder, ⌘⇧P pauses or resumes, ⌘⌥I toggles details, ⌘⇧F opens Find from the menu bar.

## Layout rules learned the hard way (now in AGENTS.md)
- **No `.fixedSize(horizontal: false, vertical: true)` on text outside a scroll view.** When SwiftUI computes the window's minimum size it proposes a very narrow width; the text then wraps word by word and claims hundreds of points of minimum height. The window couldn't shrink to fit, and the top of both columns ended up under the title bar (measured: 1,083–1,135 pt of content in a 760 pt window). Use `lineLimit` instead.
- **Rows in `Table`/`List` that update live must have a uniform height.** Variable-height rows inserted at the top by live refresh were measured inconsistently by AppKit and overlapped. Activity rows are one line, and search rows are always three lines.

## Consequences
- XCUITest UI tests still need Xcode (ADR-0006). UI behaviour is covered by view-model tests plus a manual, screenshot-based check of the real app (docs/screenshots).
- `--appearance light|dark` is a developer launch flag for screenshots and contrast checks. By default the app follows the system.
