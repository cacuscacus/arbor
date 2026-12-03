# Changelog

All notable changes to Arbor are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

This file is the **source of truth** for release history. The macOS app loads it
from the GitHub repository (Help → Release History). Maintainers update this file
in the same commit as each version bump — see [docs/RELEASES.md](docs/RELEASES.md).

## [Unreleased]

## [1.17.1] — 2026-12-02

### Fixed

- **Tab drag-reorder & drop-folder-on-tab-bar**: `.onTapGesture` on tab pills was swallowing mouse-down and blocking SwiftUI `.onDrag`; pills now use the sidebar `Button` + `.onDrag` pattern with an in-process `cacus.arbor.tab-id` payload, and the whole floating tab island accepts folder drops (not only the `+` control)

### Added

- **Copy Folder Path** in the empty-space listing context menu (right-click the folder background, not an icon) — copies the current folder’s path

## [1.17.0] — 2026-12-02

### Added

- **Tab Polish (`TabOrderHelpers`, floating tab strip)**:
  - **Drag-to-reorder tabs** inside the Finder-style floating pill island (drop a tab onto another to insert before it, or onto `+` to send it to the end)
  - **Open in New Tab** from folder context menus in the browser listing and sidebar (Favorites, Volumes, SSH locations), plus **⌘-click / ⌘-Return / ⌘-double-click** on a folder
  - **Drop a folder onto the tab bar** (or the single-tab `+`) to open it as a new tab — local directories and Arbor remote folder refs
  - **Duplicate Tab** from the tab pill context menu (clones pane roots / split layout and selects the copy)
- **Unit tests (`TabOrderHelpersTests`)**: 10 new XCTest cases covering reorder math, no-op self-drops, and tab-bar drop routing (136 Swift tests + 21 Rust tests total)

## [1.16.0] — 2026-12-02

### Added

- **Collapsible Preview / Inspector Sidebar (`⌘⇧P`) (`InspectorSidebarView`, `InspectorPreviewClassifier`)**:
  - Native macOS trailing inspector panel toggled from **View → Show/Hide Inspector (`⌘⇧P`)** or the `sidebar.right` toolbar button (persists across launches and resizes smoothly from 240–420 pt)
  - **Rich, debounced inline previews** (80 ms debounce + automatic task cancellation so arrow-key scrubbing stays 60 fps):
    - **Images**: fast `CGImageSource` scaled thumbnails (no full-bitmap decode) + pixel dimensions (`W × H px`)
    - **PDFs**: crisp page-1 `PDFKit` render + total page count
    - **Source Code, Markdown & Plain Text**: language pill + scrollable bounded monospaced snippet (reads only the first 16 KB off-MainActor with binary NUL-byte rejection and UTF-8 boundary safety)
    - **Folders & Packages**: crisp icon / Quick Look thumbnail + async recursive folder size (`FolderSizeCalculator`) with exact-byte tooltips
  - **Four context-aware modes**: single-item preview + metadata + Git status pill + quick actions (`Preview`, `Diff HEAD`, `Copy Path`), multi-selection summary (file/folder breakdown, combined async size, `Quick Diff` for 2 local files, `Copy Paths`), current-folder overview when nothing is selected (item count, folder size, Git branch/status, SSH host badge, `Open Terminal`), and safe capability-gated remote SSH inspection
- **Unit tests (`InspectorPreviewClassifierTests`)**: 3 new Swift test suites covering file classification, CRLF & multi-byte UTF-8 bounded snippet extraction, binary rejection, and metadata formatting (126 Swift tests + 21 Rust tests total)

## [1.15.0] — 2026-12-02

### Added

- **Cross-location Local ↔ SSH & SSH ↔ SSH Transfers (Phase 6c)**:
  - **Streaming SFTP uploads & downloads (`arbor-sftp-helper` v2 protocol)**: new `upload_file` and `download_file` RPCs stream files directly between disk and SFTP in 128 KB chunks (no base64 buffering), preserve POSIX file permissions, and remove partial local files on error
  - **Full recursive file & folder transfers (`FileTransferService`)**: supports **Local → SSH** upload, **SSH → Local** download, **SSH → SSH** copy/move (same-host duplicate and cross-host relay via an isolated `0700` staging directory), live progress in the floating **Transfer Progress HUD** (`Uploading…` / `Downloading…` / `Copying Remotely…`) with Cancel support, collision-safe unique naming, and **safe cross-location Move** (copy → verify destination & byte size → delete source; source stays intact on mismatch or cancellation)
  - **Cross-location Drag-and-Drop & Clipboard (`FileDragPayload`, `FolderDropDelegate`, `IconCollectionView`, `SidebarView`)**: custom `cacus.arbor.item-ref` drag UTType lets you drag remote items across split panes, breadcrumbs, and sidebar favorites, and drag local/Finder files directly onto any SSH pane or SSH sidebar location; cross-location drags default to **Copy** (green `+` badge) and only Move when holding `⌘` (or using `⌘X`/`⌘V` / `⌘⌥V`)
- **Embedded & External Remote SSH Terminal (Phase 6d)**:
  - **In-window SSH terminal (`TerminalPaneView`, `ExecutionContext`, `SSHCommandBuilder`)**: toggling the embedded terminal (`⌘J`) while focused on an SSH pane spawns `/usr/bin/ssh -tt` (preserving `StrictHostKeyChecking=yes`, OpenSSH aliases, `IdentityFile` + `IdentitiesOnly=yes`, custom ports, and ssh-agent) directly in the remote folder with a clear host badge pill in the header
  - **Follow Folder per host**: navigating folders within the same SSH connection sends POSIX-quoted `cd -- '<path>'` to the live remote shell; switching between Local ↔ SSH or across different SSH hosts cleanly switches the PTY session without leaking commands across hosts
  - **Open SSH Terminal Here**: right-click an SSH folder, empty space, SSH sidebar location, or remote favorite to launch `Terminal.app` straight into that remote host and directory
- **Unit tests (`SSHTransferAndTerminalTests`, `arbor-sftp-helper`)**: 5 new Swift tests + 1 new Rust test covering transfer route classification, cross-location drag policy, `ArborDragItemRecord` drag codec, and POSIX-safe SSH command & `cd` generation (123 Swift tests + 21 Rust tests total)

## [1.14.0] — 2026-12-02

### Added

- **Ambient Git status & branch pill (`GitStatusParser`, `GitStatusService`, `BreadcrumbBar`)**: automatically detects Git repositories via an in-process `.git` ancestor walk (zero subprocesses outside repos) and runs non-locking `git status --porcelain=v2 --branch -z --ignored=matching` asynchronously off the MainActor:
  - **Branch pill** in the breadcrumb bar showing the active branch (or detached `@shortSHA`), subtle orange dirty indicator, `↑ahead`/`↓behind` counters, status summary tooltip, click-to-copy branch name, and context menu (`Copy Branch Name`, `Refresh Git Status`)
  - **List & Icon view badges**: crisp monospaced file badges (`M`, `A`, `U`, `D`, `R`, `!`), rolled-up folder status dots (prioritizing conflicts → modified → deleted → renamed → added → untracked without marking folders dirty for ignored files), and subtle dimming for `.gitignore`d entries
- **Diff working tree against `HEAD` (`QuickDiffService`, `QuickDiffView`)**: select any single modified, renamed, deleted, or conflicted tracked file and press **`⌘D`** (or right-click → **Diff against HEAD…**) to compare it directly against `HEAD` (`git show HEAD:<path>`) in Arbor's side-by-side / unified diff viewer
- **Word-level inline diff highlighting (`WordDiffEngine`)**: changed lines in both **Quick Diff** (two-file compare) and **Diff against `HEAD`** now highlight the exact added/removed tokens inline in both Side-by-Side and Unified modes, with an automatic token-count guard so minified lines stay fast
- **Open in IDE submenu (`IDEApplicationCatalog`)**: dynamically discovers installed macOS editors and IDEs (Cursor, Visual Studio Code, Zed, Xcode, Windsurf, IntelliJ IDEA, WebStorm, PyCharm, GoLand, Sublime Text, Nova) with native app icons in both item and empty-space context menus
- **Unit tests (`GitStatusParserTests`)**: 6 new tests covering porcelain v2 `-z` parsing, NUL-separated renames with spaces, detached HEAD, folder rollup priorities, `HEAD` diff eligibility, and `WordDiffEngine` token highlighting + oversized-line guards (118 Swift tests total)

## [1.13.0] — 2026-11-25

### Added

- **Structured Search Query Language (`SearchQueryParser`)**: combine free text with structured filters across both **Name** and **Content** search (and filter-only queries with zero free text!):
  - **`ext:`** — extension matching with comma OR lists and negation (`ext:swift`, `ext:ts,tsx`, `-ext:lock`)
  - **`kind:`** — semantic file categories with English & Spanish aliases and negation (`kind:folder`, `kind:image`, `kind:pdf`, `kind:document`, `kind:code`, `kind:video`, `kind:audio`, `kind:archive`, `kind:app`, `-kind:folder`)
  - **`size>` / `size<` / `size:`** — SI & binary units plus inclusive ranges (`size>10mb`, `size<=500kb`, `size:100kb..5mb`, `size>=1mib`)
  - **`modified:` / `mod:`** — relative keywords (`today`, `yesterday`, `week`, `month`, `year`), durations (`24h`, `7d`, `2w`, `6m`, `modified>30d`), ISO dates (`modified>2026-01-01`, `modified:2026-11`), and date ranges (`modified:2026-01-01..2026-06-30`)
  - **Quoted literals**: wrap tokens in quotes (e.g. `"size>10mb"`) to search for them verbatim inside code or filenames
- **Native backend pushdown + authoritative filtering (`SearchService`)**: compiles structured filters directly into native `fd` flags (`--extension`, `--type`, `--size`, `--changed-within`/`--changed-before`), `rg --glob` extension filters, and Spotlight `mdfind` predicates (`kMDItemFSSize`, `kMDItemFSContentChangeDate`, `kMDItemContentTypeTree`), while enforcing authoritative post-filtering across all concentric rings (including opt-in MLX `.expanded` hits, which now expand only the free-text portion)
- **Interactive Filter Chips & Quick Filter Menu (`SearchBarView`)**: recognized filters render as removable capsule pills below the search bar (clicking `×` removes only that token), accompanied by a compact Quick Filter menu (`Kind`, `Extension`, `Size`, `Modified`) for one-click query building
- **Pure unit tests (`SearchQueryParserTests`)**: 7 new tests covering extensions, bilingual kinds, sizes/ranges, relative & ISO dates, quoted literals, chip editing, and `fd`/`rg`/`mdfind` pushdown generation (112 Swift tests total)

## [1.12.0] — 2026-11-25

### Added

- **Type-to-select (type-ahead) in List & Icon views (`TypeAheadMatcher`)**: type characters directly in any focused browser pane to jump to matching items case- and diacritic-insensitively, cycle matches on repeated single-key presses (Finder-style), and automatically scroll matched rows/icons into view without stealing input from search, inline rename, or the embedded terminal
- **Inline New Folder & New File creation (`UniqueItemNameResolver`)**: `⌘⇧N` and context-menu New Folder / New Empty File now create collision-safe items immediately (on both local and SSH locations), scroll them into view, and enter inline rename right away with stem-only selection for files — no modal alert
- **Floating Transfer Progress HUD with Cancel (`TransferProgressStore`, `TransferProgressOverlay`)**: slow local copies and SFTP jobs display a macOS glass progress card in the bottom-right corner (delayed 350 ms so instant moves never flicker) with an explicit **Cancel** button, preserving instant APFS copy-on-write cloning on same-volume copies while streaming cross-volume large file copies in 1 MB chunks with live byte progress and partial-file cleanup on cancellation
- **Async recursive folder size in `Get Info` (`FolderSizeCalculator`)**: `FileDetailsView` and `MultiSelectionInfoView` calculate folder and `.app` bundle sizes asynchronously on background workers with hardlink deduplication, symlink-loop safety, live ticking progress, exact-byte tooltips, and automatic cancellation when dismissed
- **Right-click List view column headers**: right-clicking any List view column header opens a native Finder-style menu to toggle `Kind`, `Size`, `Date Modified`, `Date Created`, `Relative Path`, and `Full Path` in sync with `View → Columns`
- **Pure unit tests (`FinderParityTests`)**: 5 new tests covering type-ahead prefix/diacritic/cycling, case-insensitive unique naming, hardlink-deduplicated/symlink-safe folder size calculation, and transfer progress formatting (105 Swift tests total)

### Fixed

- **Icon view Delete shortcut**: bare `Delete` in Icon view no longer triggers Trash without `⌘`, matching `⌘⌫` in List view and macOS Finder

## [1.11.0] — 2026-11-25

### Added

- **Real Copy / Cut / Paste / Move Here (`⌘C` / `⌘X` / `⌘V` / `⌘⌥V`)**: `FileClipboard` now integrates with `NSPasteboard.general` so files copy and paste seamlessly between Arbor, Finder, Slack, and Mail, while supporting Finder's `⌘⌥V` (**Move Items Here**) and automatic detection of newer files copied externally
- **macOS Finder muscle-memory shortcuts**: **`⌘⌫`** moves to Trash (preventing accidental bare-Delete trashing), **`⌘⌥⌫`** triggers Permanent Delete confirmation, **`⌘⇧N`** creates a New Folder, **`⌘I`** opens Get Info, **`⌘O`** / **`⌘↓`** opens the selection, and **`⌘1`** / **`⌘2`** switch between List and Icon view
- **Live Sidebar Locations & Mounted Volumes (`MountedVolumesStore`)**: unified **Locations** section displays internal disks, external USB drives, DMGs, and network shares with live mount/unmount updates, free-space tooltips, and one-click **Eject (`⏏`)** alongside SSH locations; removed non-interactive placeholder rows
- **Compact inline status bar (`BreadcrumbBar` + `StatusBarSummary`)**: displays item count, selection count with byte total, and available volume capacity right on the bottom bar
- **Open With… & Compress / Extract (`.zip`)**: file context menu now includes an **Open With** submenu (native app icons + default app via `NSWorkspace.urlsForApplications(toOpen:)`) and Finder-compatible **Compress** / **Extract Archive** powered by `/usr/bin/ditto` (`ArchiveService`) with collision-safe naming (`ArchiveNameResolver`)
- **Clear remote search feedback**: invoking `⌘F` on remote SSH folders now shows a clear message instead of failing silently
- **Pure unit test suite (`FinderParityTests`)**: 4 new tests covering archive collision-safe naming, status bar summary formatting, and copy/cut/paste/Finder-override clipboard resolution (100 Swift tests total)

## [1.10.0] — 2026-11-25

### Added

- **Opt-in Local MLX Smart Search Expansion (`SearchQueryExpander`, `MLXExpansionService`, `arbor_mlx_helper.py`)**: strictly **OFF by default**, runs offline in an isolated child process using Apple Silicon `mlx-lm` to bridge vocabulary mismatches in both Name and Content search (e.g. `"factura luz"` → `electricity`, `bill`, `utility`, `invoice`, `meter`; `"rate limit"` → `throttling`, `quota`, `burst`)
- **Interactive Search Chips & Sparkle Toggle (`SearchBarView`, `SearchSession`, `ContentSearchResultsView`)**: literal search always runs immediately with zero delay; when Smart Expansion is enabled (in Settings or via the search bar's sparkle toggle), related terms stream in as removable pill chips (`×`) and run in a single fast `rg -e` / `mdfind ||` / `fd` pass in `SearchRing.expanded` — always sorted strictly *below* direct literal hits and clearly badged (`✨ Related`)
- **Settings → Search → Smart Expansion (Local MLX · Opt-in)**: benchmark-backed model presets (`0.8B 4-bit`, `2B 4-bit`, **`2B 8-bit` Recommended**, `4B 4-bit`, `9B 4-bit`, or Custom HF ID/local path), auto-detected Homebrew `mlx-lm` runtime with override, idle auto-unload TTL (`2 / 5 / 10 min`), **Unload Model** button, and live **Test Expansion** widget
- **Reproducible MLX Benchmark (`scripts/bench-mlx-expansion.py`, `scripts/bench-mlx-queries.json`)**: 24 bilingual ES/EN/dev queries measuring latency, peak Metal RAM, strict JSON compliance, hit rate, and noise rate — confirming `Qwen3.5-2B-8bit` as the sweet spot (100% hit rate, 231 ms median, 2.39 GB Metal)
- **Pure unit test suite (`SearchQueryExpanderTests`)**: 6 new tests covering JSON/`<think>`/fence extraction, stopword/echo/accent deduplication, LRU caching, `.expanded` ring ordering strictly below `.global`, and opt-in preference defaults

## [1.9.0] — 2026-11-25

### Added

- **Content Search (`Name | Content` mode in search bar)**: search text inside files alongside filename search, with a dedicated `ContentSearchResultsView` showing each matching file once with its native icon, relative path, match count pill, file size, and highlighted line-numbered monospaced snippets
- **Streaming `ripgrep` (`rg --json`) for folder content search**: parses `rg --json` incrementally (handling UTF-8 byte-to-character offsets, base64 payloads, and minified-line centering) with immediate early cutoff, per-file snippet grouping (`SearchRingMerger.upsert`), and a cycle-safe, binary-aware, size-bounded Swift fallback scanner (`ContentFileScanner.walkAndScan`) when `rg` is not installed
- **Safe Global Content search + opt-in Deep Disk Scan**: defaults to Spotlight `kMDItemTextContent` streaming (fast, covers PDFs/docs, avoids waking cloud files) with automatic preview snippet extraction for small local text files, progressive current-folder `rg` ring on top, and an inline **Deep Disk Scan (rg)** button in `SearchStatusBanner` when you want unindexed code/text files scanned directly on disk
- **Settings → Search → Content Search (grep)**: configure max file size (`1 MB / 5 MB / 25 MB / Unlimited`), snippets per file (`3 / 5 / 10`), `.gitignore` respect toggle, and Global deep ripgrep default
- **Pure unit test suite (`ContentSearchTests`)**: 8 new tests covering `rg --json` parsing, UTF-8/base64 offsets, long minified line windowing, binary & oversized file skipping, cycle-safe fallback content walk, snippet upsert deduplication, and preference persistence

## [1.8.0] — 2026-11-25

### Added

- **Streaming search with guardrails & progressive concentric rings**: `SearchService` now streams `mdfind` and `fd` incrementally with immediate early cutoff (`StreamingProcessRunner`), hard per-search timeouts with `SIGTERM` → `SIGKILL` escalation, and a breadth-first cycle-safe fallback walker (`CycleSafeDirectoryWalker`) using `(dev, ino)` tracking plus configurable node/depth caps
- **Progressive "staircase" Global search**: when searching Globally, matches from your current folder (Ring 0 in-memory + Ring 1 subtree) appear immediately on top while Home/Global results stream underneath without shifting early hits
- **Background Search Tabs (`⌘⇧F` & Open in Tab)**: search state moved to a pane-owned `SearchSession`; press `⌘⇧F` to open a dedicated Global Search Tab (or click **Open in Tab** in the search bar) so long searches run in the background with a live spinner and match badge on the tab pill while you keep browsing other tabs. Closing a tab cancels its active search immediately
- **Live search status bar (`SearchStatusBanner`)**: shows active search engine, elapsed time, ring breakdown, an explicit **Stop** button (preserving partial results), inline **Load up to 2,000 / 5,000** expansion on limit reached, and **Continue (+10s)** on timeout
- **Settings → Search (`⌘,`)**: configure default result limit, search timeout, max scanned entries, max depth, progressive scoping, auto-opening Global searches in a new tab, and editable folder/Global exclusion lists (including safe defaults skipping `Library/Caches` and `Library/CloudStorage`)
- **Pure unit test suite (`SearchEngineTests`)**: 13 new tests covering NUL/chunk stream splitting, exclusion scoping, concentric-ring deduplication/ordering, infinite-producer early cutoff, hard timeouts, task cancellation, symlink cycles, depth/node caps, and preference persistence

### Fixed

- **Global search no longer hangs the app on short/broad queries**: eliminated unbounded `readDataToEndOfFile()` buffering of `mdfind` stdout and moved all `FileEntry` disk metadata lookups off `@MainActor`
- **Floating search bar no longer overlaps the single-tab `+` button**
- **Show Enclosing Folder** now works for both files and folders in search results and highlights the revealed item

## [1.7.8] — 2026-11-24

### Fixed

- **List view jumped and selected another row while clicking.** The real cause was our own drag-autoscroll controller: it treated macOS's `.drag` pasteboard as "a drag is in progress" (it is never emptied after a drag), and started a 60 Hz timer on every `leftMouseDown` inside `RunLoop.Mode.common` — the same mode the table's tracking loop uses. The timer ticked during a normal 60–150 ms click and scrolled the list. Its step math also clamped the scroll origin to `0` instead of `-topInset`, which pushed the resting table under the column header. Drag autoscroll now has an explicit session lifecycle (`beginDragSession` / `noteDropHover` / `endDragSession`) and pure, tested math (`DragAutoScrollMath`)
- **Empty band above the list / column headers covered by the tab bar.** The manual `.padding(.top, 52)` and zeroed content insets from 1.7.5–1.7.7 are gone: the table uses the native safe-area inset again. With two or more tabs the tab bar is a `safeAreaInset` (AppKit adds its height to the inset) instead of an overlay covering the headers
- **Icon view opened scrolled and with inconsistent top padding.** The flow layout starts with the real toolbar height (never a temporary `16pt`), ignores transient sub-pixel chrome measurements, and resets the scroll to the top when the current folder changes
- Double-click resolves the pressed row from the mouse-down capture, since `clickedRow` is `-1` for SwiftUI's table


## [1.7.7] — 2026-11-24

### Fixed

- **List view jumped on click and selected the wrong row** (and double-click could not open folders). The table's clip view reserves 28pt for the column header, so the resting scroll origin is `-28`; AppKit clamped it to `0` when revealing the selection, moving the content under the pointer. The origin is now captured on mouse-down and restored, and the selection is put back on the row that was actually pressed
- **First row drawn under the column titles**: the previous attempt zeroed the clip view's content inset, which NSTableView uses for the header. It is preserved now, so the header always sits above row 0
- Double-click resolves the pressed row from the mouse-down capture (`clickedRow` is `-1` for SwiftUI's table)


## [1.7.6] — 2026-11-24

### Fixed

- **List view scrolled on the first click and selected a different row** (double-click could not open folders either). AppKit expressed the floating chrome as a scroll content inset whose resting origin is negative; when it revealed the selected row it clamped that origin to 0, scrolling the list by the chrome height (about three rows) and moving the row under the cursor. The list now keeps the chrome gap as layout padding and the table's scroll view carries no content inset: the origin stays 0 and there is nothing to clamp
- **Double-click on a row** resolves the row from the click event instead of `clickedRow`, which is `-1` for SwiftUI's table at that point
- `ScrollEdgeEffectEnabler` no longer forces `automaticallyAdjustsContentInsets` on every scroll view (the source of those negative origins)


## [1.7.4] — 2026-11-24

### Fixed

- **Dropping a file onto a folder's icon in icon view did nothing** (while dropping on its label worked). `NSImageView` registers itself as an image drag destination when an image is set; being the deepest view under the cursor it swallowed the drop, so AppKit validated it and never delivered `acceptDrop`. The icon view's dragged types are cleared whenever its image changes
- **The icon grid jumped on the first click** (and could shift mid-drag). The chrome gap was implemented as a scroll-view content inset, which forces a negative resting origin; AppKit clamps that origin back to 0 when it reveals a selected item. The gap now comes from the flow layout's top section inset, so the resting origin is 0 and there is nothing to clamp
- First row of the icon grid no longer slides under the floating toolbar when selected


## [1.7.3] — 2026-11-24

### Fixed

- **Clicking a folder in icon view scrolled the grid up by the height of the chrome.** AppKit scrolls the clip to reveal the selected item and clamps the safe-area offset back to 0. The origin captured on mouse-down is now restored after selection, so a click never moves the content
- **A ghost "pin to Favorites" row appeared when clicking a folder in list view.** SwiftUI calls the row's drag provider while preparing a drag (on press, before the drag threshold), and that call recorded a drag payload as a side effect — the sidebar then showed the folder as if it were being dragged to Favorites. Providers no longer mutate drag state; in-app drops read the URLs from the pasteboard
- If the safe-area inset arrives while a drag is in progress, the content is kept under the pointer so the drop target does not move


## [1.7.2] — 2026-11-24

### Fixed

- **First drag onto a folder in icon view failed, and the grid jumped on first click.** AppKit applied the window's 52 pt top content inset several seconds after the icon view mounted, which shifted the content under the pointer — the drop resolved to no folder (the icon snapped back) and the grid visibly moved. The scroll position is now compensated when that inset arrives, so nothing shifts afterwards
- Icon-view drops no longer require landing exactly on the folder's frame: the whole icon+label cell resolves to the folder, and the hovered folder shows an accent plate
- Added opt-in drag & drop diagnostics: launch with `ARBOR_DND_DEBUG=1` to append source/target resolution to `/tmp/arbor-dnd.log`


## [1.7.1] — 2026-11-24

### Fixed

- **Dropping files onto folders in icon view**: AppKit proposed an insertion point when the pointer was over a cell's padding, which rejected the drop. The whole icon+label area now resolves to the folder, and the target shows an accent plate while hovering
- **List view had no drop feedback**: the folder under the pointer now highlights, so the destination is visible before releasing
- **Dropping into a folder refreshed the listing twice**, which made rows jump for a frame right after the drop
- `ARBOR_SUPPORT_DIRECTORY` lets a second build use its own session file, so testing never touches the real session


## [1.7.0] — 2026-11-24

### Added

- **Interactive SSH auth**: passwords and key passphrases prompt a secure in-app sheet through an OpenSSH askpass bridge; secrets can be remembered in the Keychain and are answered automatically afterwards (entries are only readable by Arbor)
- **Per-profile identity file** (`identityFile`, like `ssh -i`) with `IdentitiesOnly`
- **Host-key rotation flow**: when a recorded host key changes, the verification sheet shows the recorded and offered fingerprints with an explicit **Replace and Connect** action (`ssh-keygen -R` + re-trust)
- **Recursive delete for SSH locations**: folders delete bottom-up over SFTP, and the Delete key routes to the permanent-delete confirmation when a provider has no Trash
- **Cut and paste for moving files**: ⌘X remembers the selection and ⌘V moves it into the selected folder (or the one being browsed), with context-menu entries and undo
- **Continuous drag autoscroll**: dragging to the edge of a list keeps scrolling and accelerates, so a file can travel across a long folder and be dropped on a folder far away
- **Session backup**: the previous `session.json` is kept as `session.previous.json` and used when the live file is missing or unreadable

### Fixed

- **Drag and drop delivered the wrong files**: a multi-selection handed every dragged item the same file, and single files lost their name (browsers invented one). Each row's `NSItemProvider` now describes only its own file, carries `suggestedName`, and no longer exposes the file's contents, which is what made WebKit drop handlers build a nameless file
- **Dropping files on a sidebar favorite did nothing**: favorites only understood reordering. Dropping on a favorite folder now moves the files into it (⌥ copies), highlights the row, and records the move in the pane's undo stack
- **Dropping on a folder row only worked over the Name column**: Kind/Size/Date drops fell through and were treated as a drop on the current folder. The row under the pointer is resolved at drop time
- **Breadcrumb drops were unreliable**: only the text of a crumb was a target, so separators and gaps were dead zones. Each crumb now owns the separator on its right, highlights while hovered, and accepts drops across its full height
- Drag autoscroll stalled after a small scroll and could not reach the top of the list because the visible edge sits under the breadcrumb chrome
- **SSH transport hang on macOS 26**: `FileHandle.read(upToCount:)` never returns on a live pipe (reproducible with `/bin/cat`); the transport and askpass bridge now use `availableData`. SSH connections never completed before this
- The SFTP helper replaced the `openssh` crate (which hardcodes `BatchMode=yes`) with a direct `ssh -s <host> sftp` spawn, so interactive auth works and stderr diagnostics still reach the app's error classification
- The helper now inherits the full app environment (agent socket included) instead of replacing it, and repeated SSH retries no longer deadlock askpass prompts behind one another
- Quick Look: the panel data source no longer routes through `MainActor.assumeIsolated` (lock-protected storage instead), arrow-key sync matches by URL so mixed and remote listings select the right row, and the index callback is released when the panel closes
- Document preview: the local-asset scheme handler is fully thread-safe (`vendorCache` behind a lock, document root bound explicitly) with no main-actor assumption
- Eliminated all build warnings (concurrency isolation in `MarkdownHTMLRenderer`, `DocumentPreviewController`, `ContentView`)

### Changed

- **Architecture documented honestly**: Swift is the macOS core and Rust ships only as stdio sidecars (`arbor-sftp-helper`); `arbor-core` and `arbor-ffi` are not linked into the app. README, ROADMAP, CONTRIBUTING and ARCHITECTURE follow the code
- `BreadcrumbBar` extracted from `FileBrowserView`, `FilenameSearchPattern` from `SearchService`, and drag payloads centralized in `FileDragPayload`
- Pure-logic coverage grew from 47 to 63 SPM tests (drag payloads, paste destinations, sidebar drop routing) running in CI via `swift test`
## [1.6.1] — 2026-11-13

### Added

- **Open Terminal Here** in the folder, empty-space, and sidebar context menus, placed above **Run Agent Here…**; it replaces the previous **New Terminal Here** label

## [1.6.0] — 2026-11-13

### Added

- **Rendered Markdown preview** for `.md` / `.markdown` — headings, lists, tables, quotes, fenced code, links and images (relative, `../`, remote), with zoom (⌘+ ⌘− ⌘0) and reload (⌘R)
- **Mermaid diagrams** in Markdown (flowchart, sequence, gantt, class, state, pie, …) via a bundled offline runtime, with a readable error for invalid diagrams
- **Quick edit** in both previews: ⌘E switches to a monospaced editor, ⌘S saves and re-renders, unsaved changes prompt on close
- **Syntax-highlighted code preview** for 35+ languages (JS/TS/JSX/TSX, Python, Swift, Rust, Go, Ruby, PHP, Java, Kotlin, C/C++/C#, HTML/XML, CSS/SCSS, JSON, YAML, TOML/INI, GraphQL, shell, SQL, Dockerfile, Makefile, …) with language, line count and size in the header; detection by extension, file name and shebang
- **Quick Look** (Space / ⌘Y) for local files and folders; Up/Down walk the listing from the panel and the browser selection follows
- **Go to Folder…** (⇧⌘G) accepting absolute paths, `~`, and names relative to the current folder, with Tab completion and file reveal
- **Arrow navigation** from the search field into the results (Down/Up, then Return)
- **SSH remote locations** (MVP): provider-neutral `ItemRef`/location model, SFTP browsing and basic mutations, host-key verification, OpenSSH config discovery, reconnectable favorites and sessions

### Changed

- **Global search uses Spotlight first** (~0.3 s instead of a 5–15 s cold `fd` walk of `$HOME`); `fd` remains the backend for the current folder
- **Search semantics are Finder-like**: `.gitignore`d files are searchable, bundle internals are not, and a glob-looking name falls back to a literal match (`corchetes[1].txt` finds itself)
- **View menu** is a single menu again (macOS 26 duplicated it and dropped every custom command); split toggle is **⌘⌥S** so it works on non-US keyboard layouts
- File menu keeps **Close / Close All** (⌘W) alongside Quick Look

### Fixed

- Search could hang forever: `fd`/`mdfind` output was read after `waitUntilExit`, deadlocking once the 64 KB stdout pipe filled; output is now drained while the process runs
- Cancelling a search left the child process running; it is now terminated
- Filenames containing newlines were split and never found (NUL-delimited output now)
- Double-click in list view did not open folders (SwiftUI `Table` is outline-backed on macOS 26 and the installer rejected it)
- Return in the Go to Folder sheet was not delivered in optimized builds; the sheet now uses an AppKit key monitor
- The keyboard stopped reaching the listing after closing the Go to Folder sheet

## [1.5.0] — 2026-08-15

### Added

- **Quick Diff** compares exactly two selected text files from the context menu or with `⌘D`
- Side-by-side and unified layouts with line-level additions, removals, and changes
- Independent horizontal scrolling per side-by-side pane with synchronized vertical navigation
- Clear guards for folders, binary files, unsupported encodings, oversized files, and excessive line counts

### Fixed

- Icon-view context menus are built when opened so multi-selection actions always reflect the current selection

## [1.4.9] — 2026-08-14

### Changed

- File and folder context menus now label the full-path clipboard action explicitly as **Copy File Path** (or **Copy File Paths** for multi-selection)

## [1.4.8] — 2026-08-14

### Added

- Icon view shows **Quick Look thumbnails** for images, PDFs, and videos (Finder-like content previews); list view keeps compact type icons

### Fixed

- Selection chrome hugs the thumbnail’s aspect ratio instead of filling the grid cell

## [1.4.7] — 2026-08-11

### Fixed

- Icon view selection / hit targets hug the **icon and name** again (Finder-like); cell padding starts marquee instead of selecting or dragging the file

## [1.4.6] — 2026-08-11

### Fixed

- Restore Liquid Glass / soft scroll-edge underlap under the toolbar in **icon view** (AppKit grid was safe-area clipped and painted opaque)

## [1.4.5] — 2026-08-11

### Changed

- **Much smoother scrolling** in list and icon views — stop rebuilding the browser on every scroll tick; cache file icons; lighten scroll/install hot paths
- **Icon view** now uses AppKit `NSCollectionView` virtualization (Finder-like) instead of SwiftUI `LazyVGrid`

### Fixed

- Icon-view keyboard Return/Delete when the grid has focus; drop onto folders in icon view

## [1.4.4] — 2026-08-11

### Added

- **Sort By** — toolbar menu, View → Sort By, and list column headers; Name / Kind / Date Modified / Date Created / Size, plus Keep Folders on Top; shared live across split panes and tabs in the same window

### Changed

- Hidden files shown via Show Hidden Files now render at Finder-like **semi-transparent** opacity in list and icon views

## [1.4.3] — 2026-08-11

### Added

- **Show Hidden Files** — View menu toggle and Finder-style **⌘⇧.**; preference is app-wide and persisted across launches (listings and search)

## [1.4.2] — 2026-08-07

### Fixed

- Dock **New Window** (and Dock reopen with no windows) opens on the **current virtual desktop**, even when another Arbor window lives on a different Space

## [1.4.1] — 2026-08-06

### Fixed

- Folder listings **auto-refresh** when files change outside Arbor (visible tab panes only, debounced), plus a reload when the app becomes active again

## [1.4.0] — 2026-08-05

Bring-your-own AI coding CLIs into the folder you’re browsing — Settings-configured runners, prompt sheet, and embedded/external terminal hosts.

### Added

- **Settings → Tools** (⌘,): OpenCode, Kimi Code, Cursor Agent, and Custom presets with PATH detection, path override, argv templates (`{folder}`, `{prompt}`, `{selection}`), and launch host (Embedded Terminal / Terminal.app / Ghostty)
- **Run Agent Here…** from folder context menus (browser, empty space, Favorites) and the **Agent** menu (⇧⌘R); prompt sheet with command preview; empty prompt = Quick Run
- **Quick Run Agent** (⌥⌘R) launches the default tool’s quick-run template
- **Open in Cursor** opens the target folder in Cursor IDE (separate from Cursor Agent CLI)
- Embedded terminal **Close** and **Copy Output** header actions (alongside Restart / Follow Folder)

### Fixed

- Embedded shells start as login+interactive (`zsh -il`) with Homebrew on PATH; agent launches rewrite bare binaries to absolute paths when detected
- Kimi templates `cd` into `{folder}` first (Kimi uses process cwd; OpenCode already took the folder as an arg)

## [1.3.1] — 2026-08-05

### Fixed

- Split view: drop files onto the other pane’s **current folder** (empty space / listing chrome), not only onto nested folder rows
- After a cross-pane move/copy/trash/rename/undo, **every pane** showing an affected folder reloads so the source side does not stay stale
- Focusing a split pane no longer remounts the browser (which re-ran `onAppear` and **reset scroll**)

## [1.3.0] — 2026-08-05

Major windowing and workspace update: tabs, split view, session restore, embedded
terminal, Check for Updates, and Open in New Window — plus Liquid Glass polish for
Tahoe.

### Added

- Finder-style **tabs** in a window: floating glass pill island in the detail column (sidebar stays full-height), trailing **+**, ⌘T new tab (clones current folder), ⌘W closes tab (closes window on last tab); pill island appears once you have more than one tab; inactive tab browsers stay mounted so selection and view state are preserved
- Horizontal **split view** per tab: two folder panes (`HSplitView`), each with its own navigation; **Open in Split** from folder context menus; **View → Toggle Split View** (⌘\) / **Close Split View**; sidebar and focused-scene values follow the focused pane
- Split titles show both pane folders as `left | right` (toolbar + tab pills) with the focused side semibold and the other italic/secondary; clicking a name focuses that pane
- **Session restore**: quit/relaunch reopens browser windows with saved frames, tabs, split pane folder URLs, focused pane, and selected tab; missing paths fall back to Home; state is written atomically to `~/Library/Application Support/Arbor/session.json`
- **Embedded terminal** pane (SwiftTerm PTY): bottom split bound to the focused browser folder; **View → Show/Hide Terminal** (⌘J or ⌃\`); **Follow Folder** (default on) cds the shell when the browser navigates; **Restart** recreates the shell in the current folder; show/hide and follow preferences persist in UserDefaults; PTY canvas insets glyph text from the pane edges
- Help → **Check for Updates…** compares the installed version to the latest GitHub Release (open release page / copy `brew upgrade --cask arbor`)
- Context menu **Open in New Window** for a selected folder (browser and Favorites sidebar)
- Back/Forward keeps each folder’s **vertical scroll position** (icon grid and list) per pane history, Finder-style

### Fixed

- Toolbar keeps Liquid Glass translucency with folder content scrolling behind chrome
- Window toolbar attaches outside `HSplitView` so split focus no longer flattens glass into an opaque bar
- Split panes use the native soft scroll-edge underlap; Forward scroll restore no longer races content remount

## [1.2.0] — 2026-08-04

### Added

- Help → **Release History…** loads [`CHANGELOG.md`](CHANGELOG.md) from the public GitHub repo
- Help → **View Releases on GitHub**
- Release History marks the **Installed** version next to the matching changelog section

### Fixed

- Release History changelog layout no longer collapses into a single run-on paragraph

## [1.1.0] — 2026-08-04

### Added

- Finder-like **New Window** from File → New Window (⌘N)
- Dock right-click menu item **New Window**
- New windows clone the frontmost / last-focused folder
- Shared favorites across windows; independent navigation and selection per window

### Fixed

- Closing all windows and clicking the Dock icon no longer opens two windows

## [1.0.0] — 2026-08-04

### Added

- Initial public macOS release (Apple silicon, macOS 26 Tahoe+)
- Finder-like browser: sidebar favorites, list and icon views, search, drag-and-drop, undo
- Homebrew cask install (`cacuscacus/arbor`)
- GitHub Releases packaging (`Arbor-*-macos-arm64.zip`)

[Unreleased]: https://github.com/cacuscacus/arbor/compare/v1.17.1...HEAD
[1.17.1]: https://github.com/cacuscacus/arbor/releases/tag/v1.17.1
[1.17.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.17.0
[1.16.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.16.0
[1.15.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.15.0
[1.14.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.14.0
[1.13.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.13.0
[1.8.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.8.0
[1.7.8]: https://github.com/cacuscacus/arbor/releases/tag/v1.7.8
[1.7.7]: https://github.com/cacuscacus/arbor/releases/tag/v1.7.7
[1.7.6]: https://github.com/cacuscacus/arbor/releases/tag/v1.7.6
[1.7.4]: https://github.com/cacuscacus/arbor/releases/tag/v1.7.4
[1.7.3]: https://github.com/cacuscacus/arbor/releases/tag/v1.7.3
[1.7.2]: https://github.com/cacuscacus/arbor/releases/tag/v1.7.2
[1.7.1]: https://github.com/cacuscacus/arbor/releases/tag/v1.7.1
[1.7.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.7.0
[1.6.1]: https://github.com/cacuscacus/arbor/releases/tag/v1.6.1
[1.6.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.6.0
[1.5.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.5.0
[1.4.9]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.9
[1.4.8]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.8
[1.4.7]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.7
[1.4.6]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.6
[1.4.5]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.5
[1.4.4]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.4
[1.4.3]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.3
[1.4.2]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.2
[1.4.1]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.1
[1.4.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.4.0
[1.3.1]: https://github.com/cacuscacus/arbor/releases/tag/v1.3.1
[1.3.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.3.0
[1.2.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.2.0
[1.1.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.1.0
[1.0.0]: https://github.com/cacuscacus/arbor/releases/tag/v1.0.0
