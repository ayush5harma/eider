# Design audit, 2026-11-28

A pass over the iOS app (Apps/EiderMobile) and the Mac app (Sources/EiderApp)
against Apple's Liquid Glass guidance ("Applying Liquid Glass to custom views",
the Landmarks sample) and the look of Feather's README screenshots (plain list
rows, squircle icons with a version line, section headers that count, an iPad
sidebar). Feather's code is GPL and none of it was read or copied.

How it was looked at: iOS screens in an iPhone 18 Pro and an iPad Pro 11-inch
(M5) simulator on iOS 27.0, light and dark, with the AltStore source
(`https://cdn.altstore.io/file/altstore/apps.json`) through the debug
ScreenshotDriver; the Mac through `Scripts/app-smoke.sh` (light and dark).

The rules applied: glass only on chrome that stays put (tab bar, toolbars,
sheets, the floating add bar); never on list rows or inside a scroll view;
grouped glass in a `GlassEffectContainer`; `.glass` / `.glassProminent` for
actions with a `.buttonBorderShape`; unenclosed SF Symbols inside glass; a
pre-26 fallback for every glass call.

Already right before this pass (kept): the system `TabView` with
`.sidebarAdaptable` and a search-role Browse tab; `.tabBarMinimizeBehavior`;
the add bar as `safeAreaBar` with a `GlassEffectContainer`; `ToolbarSpacer`
between Refresh and the import menu; row buttons bordered, never glass; flat
`Pill`s in rows; `ContentUnavailableView` for Browse, Updates and Certificates;
the Mac's App Store-style page, `NavigationSplitView` sidebar and flat cards.

## Gaps and fixes

| Screen | Gap | Fix |
| --- | --- | --- |
| iOS Updates tab | Badge stayed at 1 after Update All emptied the list (owner's iPhone) | Count read in `RootView.body` from the list's own array; update recomputations generation-checked so an older one cannot land last |
| iOS Sources | Raw entry counts (18,883) where the Mac shows merged apps (4,904) | Count `source.apps` (merged), formatted, as the Mac does |
| iOS + Mac Browse search | "iSH" listed Fishing and other names holding "ish" above iSH | `BrowseIndex` ranks: exact name, name prefix, word prefix, bundle id component, name substring, other fields; stable within a rank |
| iOS Library / app page | An app deleted from the Home Screen still showed Installed; iOS cannot list installed apps | "Remove from List" swipe and context menu, a footer saying why, "Installed with Eider" on the app page and Remove in its menu |
| iOS app page | Get was `.glassProminent` inside the scroll view | Filled capsule (`.borderedProminent`), the App Store's in-page button |
| iOS app page | No Information block (the Mac page has one); bundle id nowhere | Information section (source, developer, bundle id, size, category, compatibility, versions), stacked at large Dynamic Type via `ViewThatFits`; menu to copy the bundle id and download link |
| iOS app page (iPad) | Text ran edge to edge on iPad | Readable width (720 pt) |
| iOS Updates | Disabled glass "Update All" on an empty page read as broken; pull to refresh cannot reach a non-scrolling empty state | Update All only when there are updates; Check Now in the empty state; count header |
| iOS Library | Empty state was two grey text rows; no counts | Full `ContentUnavailableView` with Browse Apps (glass prominent) and Import IPA (glass); counted headers; IPA rows say "Install" instead of a bare glyph |
| iOS Browse | Inset-grouped cards; no count; empty list while the index builds; no empty state for sources with no apps; duplicate names across sources indistinguishable | Plain App Store-style rows under an "N Apps" header; Loading Apps...; No Apps state; source name on the row when several sources are added |
| iOS Sources | Section titled "Sources" under the "Sources" title; "No sources yet." as a row; add bar across a whole iPad | Count header; empty state; add bar at a readable width |
| iOS sheets (Settings, import summary) | "Done" as a confirmation action with nothing to confirm | System close button (`Button(role: .close)`) on 26, Done before it. Settings sections untouched (another branch adds a row there) |
| iOS + Mac icons | White or transparent icons lost their edge on white rows (AltStore's) | App Store hairline (0.5 pt, 10% primary) on every app icon, flat so it is free in a list |
| iOS tabs | Symbols differed from the Mac sidebar for the same sections | `square.grid.2x2` for Library and `arrow.down.app` for Updates, as on the Mac |
| Mac sidebar | Badges read only inside the List row closure, the shape that went stale on iOS | Counts read in `RootView.body` |
| Mac Browse | Empty-state "Go to Sources" had no style | Primary action style |

## Not changed, and why

- The add bar's Paste control stays a system `PasteButton`: it pastes without
  the "Allow Paste" prompt, but it cannot take a glass button style, so on 26
  it draws as a tinted rounded rectangle beside the glass field.
- The iPad sidebar shows the five sections only; a per-source group in the
  sidebar (as Feather has) would need a TabSection per source and selection
  plumbing for Browse's filter. Left for its own change.
- The Install sheet, signing options and Settings rows belong to other
  branches working at the same time.
- Mac snapshots draw offscreen (`cacheDisplay`), which does not render Liquid
  Glass: glass buttons appear as plain bordered ones in the PNGs. The code
  paths are the same `primaryActionStyle()` / `secondaryActionStyle()` as
  before; check them in the running app.
