# Project Rules
- Target device is a physical iPad tested manually by the user.
- You may build the project and inspect Xcode issues/diagnostics normally (if building via `xcodebuild`, use `-destination 'generic/platform=iOS'`), then hand off to the user for manual testing.
- NEVER launch/run the app (`RunProject`, `simctl`, etc.), NEVER boot or use the iOS/iPadOS Simulator or Device Hub, NEVER call `RenderPreview`, and NEVER take UI screenshots unless explicitly asked.

# Code Organization
- Keep files modular and focused (single responsibility; aim for ~150–400 lines, split using `TypeName+Responsibility.swift` extensions when approaching ~500+ lines), without over-fragmenting into tiny trivial files.
- Place new files into folders matching the existing project structure (check Project Map first).
- Reuse or extract shared helpers, models, and views instead of duplicating code.
- `ReadingShareExtension/Models/` intentionally mirrors App Group paths and JSON-compatible `Codable` models across targets: keep them JSON-compatible whenever persisted models or App Group storage change in the main app.

# Project Map
- Keep a brief 1-line summary of each Swift file/folder in this section whenever you create, rename, or delete files.

### `reading/` — Main iOS/iPadOS App Target

#### `reading/App/` — App entry point, root tab navigation, and settings
- `MyApp.swift` — `@main` app entry point configuring shared background and reading library stores and running PDF cache maintenance.
- `ContentView.swift` — Dynamic `TabView` rendering user-created reading area tabs (starting with Philosophy) and presenting the new-tab and settings sheets.
- `AppSettingsView.swift` — Settings screen for managing reading area tabs (rename, icon, reorder, delete) and clearing reader disk caches.

#### `reading/Shared/` — Cross-feature storage, sharing, and background management
- `AppActivityShareSheet.swift` — Reusable SwiftUI `UIActivityViewController` wrapper (`AppActivityShareSheet`) and `AppSharePayload` model.
- `AppSharedStorage.swift` — App Group (`group.com.kirphone.reading`) container paths, Darwin notification helpers, and `CrossProcessLibraryObserver`.
- `AppBackgroundStore.swift` — `BookBackgroundScope`, background metadata models, and `@Observable` background store API.
- `AppBackgroundImageProcessor.swift` — `AppBackgroundStore` extension for background cropping, JPEG encoding, file cleanup, and metadata I/O.

#### `reading/Reading/` — Multi-Tab Book Library & PDF/EPUB/DjVu Reader Feature
- **`Models/`** — Hierarchical reading area, folder, book, and reading-progress data models
  - `LibraryItem.swift` — `ReadingTab`, `ReadingLibraryDocument`, `ReadingTabIconCatalog`, `ReadingCatalog`, `LibraryNode`, `Book`, `BookPart`, `BookFormat` (PDF/EPUB/DjVu), and `EPUBLocation` models.
- **`Stores/`** — Multi-tab library persistence, starter book generator, and folder expansion state
  - `LibraryExpansionStore.swift` — Persistent store tracking expanded/collapsed folder IDs in the library tree.
  - `ReadingLibraryStore.swift` — `StagedBookFile`, `ReadingLibraryError`, and `@Observable` multi-tab library store with tab/folder/book/part CRUD and reading progress API.
  - `ReadingLibraryStore+TreeMutations.swift` — Recursive folder, book, and book-part tree search, reorder, and mutation helpers.
  - `ReadingLibraryStore+Storage.swift` — Book file staging, shareable book export, cached file-size lookup, App Group JSON load/save, and disk cache clearing.
  - `WelcomeBookGenerator.swift` — `UIGraphicsPDFRenderer`-backed generator creating the default two-page `Welcome` starter PDF on first launch.
- **`Covers/`** — Book cover rendering and caching
  - `BookCoverCache.swift` — Memory and disk cache for generated PDF/EPUB/DjVu book cover and part thumbnails.
  - `BookCoverGenerator.swift` — PDF, DjVu, and EPUB cover/page image extraction, normalization, and rendering.
  - `EPUBPageSnapshotter.swift` — Offscreen `WKWebView` snapshot fallback for rendering EPUB cover pages.
- **`Sheets/`** — Library and tab modal sheets
  - `LibrarySheets.swift` — Modal sheets for adding/editing reading area tabs (`TabEditorSheet`), folders (`AddFolderSheet`), books (`AddBookSheet`), and renaming (`RenameSheet`).
- **`Library/`** — Hierarchical library browser UI per reading area tab
  - `LibraryView.swift` — Tab-scoped library screen, empty-tab state, toolbar actions (add folder/book, add tab `+`, settings), flattened row list, drag-and-drop, book sharing, and reader presentation.
  - `LibraryTreeState.swift` — Sheet requests, `OpenedBook`, swipe state, flattened visible-row models, and drag state.
  - `LibraryTreeRow.swift` — Folder and book tree row with swipe actions, format/size context menu (Rename & Share), drop targets, and disclosure/progress UI.
  - `LibraryBookPartRow.swift` — Indented row for saved book chapters/parts with read status and swipe actions.
  - `LibraryRowComponents.swift` — Reusable swipeable row container, book cover thumbnail, drag preview, folder label, and reading progress bar components.
- **`Reader/Shared/`** — Shared reader chrome, metrics, popovers, overlays, and Photo Library backgrounds
  - `ReaderMetrics.swift` — Reader page modes, preferences, spread layout metrics, background layer, spine shadow, remaining-pages helpers, and shared saved-page modal shell (`ReaderSavedPageKind`, `ReaderSavedPageModal`).
  - `ReaderTopBar.swift` — Adaptive top reader toolbar with navigation, TOC, notes, background, typography, and part actions.
  - `ReaderPopovers.swift` — Popover controls for saved-page actions (save/clear), background scope/opacity, EPUB font size, and adding book parts.
  - `ReaderBuiltInTOCOverlay.swift` — Shared `ReaderOutlineItem` model and interactive built-in table-of-contents overlay for PDF, EPUB, and DjVu.
  - `ReaderPartsListOverlay.swift` — Shared interactive list of saved book parts with jump-to-part and built-in TOC import trigger.
  - `ReaderImportPartsOverlay.swift` — Shared overlay for selectively importing built-in TOC entries as library book parts.
  - `ReaderPageScrubberView.swift` — Bottom page scrubber bar with live drag tracking and page indicator.
  - `BookBackgroundCropOverlay.swift` — Interactive aspect-locked crop overlay (`BookBackgroundCropOverlay`) and mask (`BookBackgroundCropMaskView`) for background images.
  - `BookBackgroundPickerSheet.swift` — `PhotosPicker`-backed sheet for picking and cropping custom reader backgrounds per book or per part.
- **`Reader/PDF/`** — Parallel fixed-page (PDF & DjVu) rendering engine and spread reader UI
  - `ReaderPDFMetadata.swift` — `ReaderPDFMetadata`, render priority/kind/job keys, and transparent page background converter.
  - `ReaderPDFDiskCache.swift` — LRU disk cache for rendered PDF/DjVu previews and startup cache pruning.
  - `ReaderPDFRenderPool.swift` — Parallel `CGPDFDocument` / `DjVuDocument` worker pool, outline extraction, and prioritized render job scheduler.
  - `ReaderPDFPageCache.swift` — `@MainActor` PDF/DjVu page image cache with lookahead prefetching, radiating prewarmer, and text/Live Text caches.
  - `ReaderPDFTextProvider.swift` — Thread-safe serial PDF embedded-text & normalized line/character geometry extractor with multi-character selection deduplication, cross-line dehyphenation, OCR space repair, and Live Text fallback detection.
  - `ReaderPDFTextSelectionOverlayView.swift` — Shared `ReaderEditMenuCustomizer` and read-only `UITextInput` + `UITextInteraction` overlay providing native Copy, Look Up, Translate, and overflow Edit Menu actions on text-layer PDFs.
  - `ReaderPDFLiveTextController.swift` — `ReaderLiveTextImageView`, shared VisionKit `ImageAnalyzer` cache, and `ImageAnalysisInteraction` fallback controller for scanned PDFs and DjVu books.
  - `PDFReaderView.swift` — Main PDF/DjVu reader screen state and decomposed SwiftUI body.
  - `PDFReaderView+Actions.swift` — PDF/DjVu document loading, chrome/popover toggling, TOC/notes/part actions, and reading progress persistence.
  - `ReaderPDFSpreadPagerView.swift` — Horizontal spread/single-page fixed-page pager and two-page spread container views.
  - `ReaderPDFZoomableSpreadView.swift` — Native `UIScrollView`-backed zoomable fixed-page (PDF/DjVu) spread view with pinch-to-zoom, double-tap zoom, 2D panning, and text selection coordination.
  - `ReaderPDFZoomableSpreadView+Loading.swift` — `ZoomablePDFPageSlotView` and progressive/zoomed-HD page loading extension.
  - `ReaderPDFPageView.swift` — Single PDF/DjVu page view rendering crisp tiled/cached bitmaps.
  - `ReaderPDFTableOfContentsOverlay.swift` — Overlay showing saved PDF/DjVu table-of-contents or notes spreads with text selection and quick page-overwrite support.
- **`Reader/EPUB/Package/`** — EPUB archive extraction, OPF metadata, and TOC parsing
  - `ReaderEPUBPackage.swift` — `EPUBPathResolver`, `EPUBTextEncodingNormalizer`, spine/TOC models, package loading, and internal hyperlink resolution.
  - `ReaderEPUBDiskCache.swift` — Disk cache for extracted EPUB archives and cached pagination maps.
  - `EPUBZipArchive.swift` — Minimal ZIP archive reader with raw deflate decompression.
  - `EPUBMetadataParsers.swift` — XML parsers for `META-INF/container.xml` and OPF manifest/spine metadata.
  - `EPUBTOCParsers.swift` — XML/XHTML parsers for EPUB 3 Navigation (`nav`) and EPUB 2 NCX table-of-contents files.
- **`Reader/EPUB/Engine/`** — `WKWebView`-based paginated EPUB layout, paging, and scrubbing engine
  - `ReaderEPUBGeometry.swift` — Typography settings, spread geometry calculations, and global pagination map models.
  - `ReaderEPUBPaperStyle.swift` — Shared `ReaderEPUBPaperStyle` helpers for page paper styling, spine shadow gradients, and two-page appearance.
  - `ReaderEPUBWebScript.swift` — Injected pagination CSS, column-layout setup JS, and scrub bootstrap scripts.
  - `ReaderEPUBPaginator.swift` — `WeakScriptMessageHandler` and offscreen chapter pagination calculator.
  - `ReaderEPUBChapterViewController.swift` — Single EPUB chapter `WKWebView` controller, lifecycle, public API, and snapshot capture.
  - `ReaderEPUBChapterViewController+Layout.swift` — Chapter view hierarchy setup, paper/spine framing, double-tap zoom, and async column alignment.
  - `ReaderEPUBChapterViewController+Delegates.swift` — `WKNavigationDelegate`, `WKScriptMessageHandler`, `UIGestureRecognizerDelegate`, and `UIScrollViewDelegate` implementations.
  - `ReaderEPUBScrubPreviewCache.swift` — `ReaderEPUBScrubTarget` and rendered scrub preview image cache.
  - `ReaderEPUBScrubOverlayView.swift` — Live scrubber preview overlay state, setup, layout, and scrub entry points.
  - `ReaderEPUBScrubOverlayView+Loading.swift` — Scrub chapter loading, request coalescing, stall timeouts, and web view delegates.
  - `ReaderEPUBPagerController.swift` — `UIPageViewController`-based EPUB spread pager, chapter cache, and page navigation.
  - `ReaderEPUBPagerController+Scrubbing.swift` — Live scrub overlay lifecycle and smooth handoff back to the active pager.
  - `ReaderEPUBPagerRepresentable.swift` — Navigation commands, `ReaderEPUBBridge`, and SwiftUI `UIViewControllerRepresentable` wrapper.
- **`Reader/EPUB/Views/`** — EPUB reader screen and saved-spread overlay
  - `EPUBReaderView.swift` — Main EPUB reader screen state, computed properties, and decomposed SwiftUI body.
  - `EPUBReaderView+Pagination.swift` — EPUB package loading, geometry updates, repagination, scrubbing, and navigation helpers.
  - `EPUBReaderView+Actions.swift` — Chrome/popover actions, TOC/notes/part management, internal link return stack, and progress saving.
  - `ReaderEPUBSavedTOCOverlay.swift` — Overlay displaying user-saved EPUB table-of-contents or notes spreads with quick location-overwrite support.

### `ReadingShareExtension/` — iOS Books Share Extension Target

- `ShareViewController.swift` — Principal `@objc(ShareViewController)` view controller hosting `ShareExtensionRootView`.
- **`Models/`** — Share extension storage constants and JSON-compatible models
  - `ShareExtensionStorage.swift` — `ReadingShareStorage` App Group (`group.com.kirphone.reading`) paths, shared defaults, and Darwin notifications.
  - `ReadingShareModels.swift` — JSON-compatible `ReadingShareLibraryDocument`, `ReadingShareTab`, `ReadingShareNode`, `ReadingShareBook`, `ReadingShareBookPart`, `ReadingShareBookFormat`, `ReadingShareEPUBLocation`, and folder row models.
  - `ShareAttachmentModels.swift` — `PendingBookAttachment` wrapper and filename sanitization helpers.
- **`Services/`** — Book attachment classification, preview rendering, and multi-tab persistence
  - `BookShareViewModel.swift` — `@MainActor @Observable` share state, multi-tab library loading, and PDF/DjVu preview thumbnail rendering.
  - `BookShareViewModel+Classification.swift` — `NSItemProvider` classification for PDF/EPUB/DjVu books plus temporary file staging.
  - `BookShareViewModel+Saving.swift` — Folder creation, multi-tier book file copying, multi-tab library JSON persistence, and rollback cleanup.
- **`Views/`** — SwiftUI Share Extension UI
  - `ShareExtensionRootView.swift` — Root `NavigationStack` shell with loading/empty states, folder alert, progress bar, and submit button.
  - `ShareBooksDestinationSection.swift` — Book summary header, title input field, reading area (tab) picker, folder picker (with tab-root option), and new-folder trigger.

### `Packages/DjVuKit/` — Local Swift Package for DjVu Decoding (`kjk/djvudec`)

- `Package.swift` — SwiftPM manifest exposing C target `CDjVuDec` and Swift wrapper `DjVuKit` to both app and Share Extension targets.
- `Sources/CDjVuDec/` — Amalgamated MIT-licensed `kjk/djvudec` plain-C DjVu decoder (`include/djvu.h`, `djvu.c`).
- `Sources/DjVuKit/DjVuDocument.swift` — Thread-safe `DjVuDocument`, `DjVuPageInfo`, `DjVuOutlineItem`, and cooperative `DjVuAbortToken` Swift wrapper with memory-mapped I/O and mutex hooks.
