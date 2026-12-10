import Foundation
import SwiftUI

extension PDFReaderView {
    func loadDocument() async {
        if case .loaded(let existingCache, _) = loadState {
            existingCache.shutdown()
        }
        loadState = .loading
        isChromeVisible = false
        activeOverlay = nil
        dismissTransientControls()

        guard let fileURL,
              FileManager.default.fileExists(atPath: fileURL.path) else {
            loadState = .failed
            isChromeVisible = true
            return
        }

        let pageCache = ReaderPDFPageCache(fileURL: fileURL, format: format)
        guard let metadata = await pageCache.loadMetadata(),
              !Task.isCancelled else {
            pageCache.shutdown()
            if !Task.isCancelled {
                loadState = .failed
                isChromeVisible = true
            }
            return
        }

        let clampedPage = min(max(0, initialPageIndex), metadata.pageCount - 1)
        let activeMode = pageMode
        let initialSpread = clampedPage / activeMode.pagesPerSpread
        lastAppliedPageMode = activeMode
        currentSpreadIndex = initialSpread
        loadState = .loaded(pageCache: pageCache, metadata: metadata)
        pageCache.startBackgroundPreviewPrewarm(
            around: initialSpread,
            pageCount: metadata.pageCount,
            pagesPerSpread: activeMode.pagesPerSpread
        )
    }

    func handleStoredPageModeChange(oldRawValue: String, newRawValue: String) {
        let newMode = ReaderPageMode.resolved(from: newRawValue)
        guard newMode != lastAppliedPageMode else { return }
        let oldMode = ReaderPageMode.resolved(from: oldRawValue)
        lastAppliedPageMode = newMode
        guard oldMode != newMode,
              case .loaded(_, let metadata) = loadState,
              metadata.pageCount > 0 else {
            return
        }
        let anchorPage = min(max(0, currentSpreadIndex * oldMode.pagesPerSpread), metadata.pageCount - 1)
        let targetSpread = anchorPage / newMode.pagesPerSpread
        if currentSpreadIndex != targetSpread {
            currentSpreadIndex = targetSpread
        }
    }

    func dismissTransientControls() {
        isPageScrubberVisible = false
        isScrubbingPage = false
        isBackgroundOpacityScrubberVisible = false
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        isAddPartListPopoverMode = false
        isBackgroundPopoverVisible = false
    }

    func togglePageMode() {
        guard case .loaded(_, let metadata) = loadState, metadata.pageCount > 0 else { return }
        dismissTransientControls()

        let currentMode = pageMode
        let nextMode = currentMode.toggled
        let anchorPage = min(max(0, currentSpreadIndex * currentMode.pagesPerSpread), metadata.pageCount - 1)
        let targetSpread = anchorPage / nextMode.pagesPerSpread

        lastAppliedPageMode = nextMode
        currentSpreadIndex = targetSpread
        storedPageModeRawValue = nextMode.rawValue
        persistPage(for: targetSpread, pageMode: nextMode)
    }

    func handlePageTap() {
        if isTableOfContentsSavePopoverVisible {
            isTableOfContentsSavePopoverVisible = false
            return
        }

        if isNotesSavePopoverVisible {
            isNotesSavePopoverVisible = false
            return
        }

        if isAddPartPopoverVisible {
            isAddPartPopoverVisible = false
            return
        }

        if isBackgroundPopoverVisible {
            isBackgroundPopoverVisible = false
            return
        }

        if isBackgroundOpacityScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isBackgroundOpacityScrubberVisible = false
            }
            return
        }

        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
            return
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            isChromeVisible.toggle()
        }
    }

    func togglePageScrubber() {
        guard spreadCount > 0 else { return }
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        withAnimation(.snappy(duration: 0.22)) {
            isPageScrubberVisible.toggle()
            if !isPageScrubberVisible {
                isScrubbingPage = false
            }
        }
    }

    func handleBackgroundButtonTap() {
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false

        if hasAnyBackgroundForCurrentSpread {
            isBackgroundPopoverVisible = false
            isPageScrubberVisible = false
            isScrubbingPage = false
            withAnimation(.snappy(duration: 0.22)) {
                isBackgroundOpacityScrubberVisible.toggle()
            }
        } else {
            isBackgroundOpacityScrubberVisible = false
            if isPageScrubberVisible {
                withAnimation(.snappy(duration: 0.2)) {
                    isPageScrubberVisible = false
                    isScrubbingPage = false
                }
            }
            if activePart != nil {
                isBackgroundPopoverVisible = true
            } else {
                activeBackgroundPickerScope = .book(bookID: bookID)
            }
        }
    }

    func showBackgroundPopover() {
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
        }
        if isBackgroundOpacityScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isBackgroundOpacityScrubberVisible = false
            }
        }
        isBackgroundPopoverVisible = true
    }

    func selectBookBackground() {
        isBackgroundPopoverVisible = false
        activeBackgroundPickerScope = .book(bookID: bookID)
    }

    func selectCurrentPartBackground() {
        isBackgroundPopoverVisible = false
        if let activePart {
            activeBackgroundPickerScope = .part(bookID: bookID, partID: activePart.id)
        } else {
            activeBackgroundPickerScope = .book(bookID: bookID)
        }
    }

    func resetCurrentBackground() {
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        if let activePart, hasActivePartSpecificBackground {
            backgroundStore?.clearBackground(for: .part(bookID: bookID, partID: activePart.id))
        } else {
            backgroundStore?.clearBackground(for: .book(bookID: bookID))
        }
    }

    func showSavedPageSavePopover(for kind: ReaderSavedPageKind) {
        guard canInteractWithTableOfContents else { return }
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
        }
        switch kind {
        case .tableOfContents:
            isTableOfContentsSavePopoverVisible = true
        case .notes:
            isNotesSavePopoverVisible = true
        }
    }

    func saveCurrentPage(as kind: ReaderSavedPageKind) {
        defer {
            switch kind {
            case .tableOfContents:
                isTableOfContentsSavePopoverVisible = false
            case .notes:
                isNotesSavePopoverVisible = false
            }
        }
        guard case .loaded(_, let metadata) = loadState, metadata.pageCount > 0 else {
            return
        }
        let pageIndex = min(max(0, currentSpreadIndex * pageMode.pagesPerSpread), metadata.pageCount - 1)
        savePage(pageIndex, as: kind)
    }

    func savePage(_ pageIndex: Int, as kind: ReaderSavedPageKind) {
        guard case .loaded(_, let metadata) = loadState, metadata.pageCount > 0 else {
            return
        }
        let clampedPageIndex = min(max(0, pageIndex), metadata.pageCount - 1)
        switch kind {
        case .tableOfContents:
            savedTableOfContentsPageIndex = clampedPageIndex
            onTableOfContentsPageChanged(clampedPageIndex)
        case .notes:
            savedNotesPageIndex = clampedPageIndex
            onNotesPageChanged(clampedPageIndex)
        }
    }

    func clearSavedTableOfContents() {
        isTableOfContentsSavePopoverVisible = false
        savedTableOfContentsPageIndex = nil
        onClearTableOfContents()
    }

    func showAddPartPopover() {
        guard canInteractWithTableOfContents else { return }
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
        }
        isAddPartListPopoverMode = false
        isAddPartPopoverVisible = true
    }

    func showPartsListActionPopover() {
        guard canInteractWithTableOfContents else { return }
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
        }
        isAddPartListPopoverMode = true
        isAddPartPopoverVisible = true
    }

    func openPartsListOverlay() {
        guard canInteractWithTableOfContents else {
            isAddPartPopoverVisible = false
            return
        }
        dismissTransientControls()
        withAnimation(.snappy(duration: 0.22)) {
            activeOverlay = .partsList
        }
    }

    func openImportPartsOverlay() {
        guard canInteractWithTableOfContents, hasBuiltInTableOfContents else {
            return
        }
        dismissTransientControls()
        withAnimation(.snappy(duration: 0.22)) {
            activeOverlay = .importParts
        }
    }

    func addPartForCurrentPage(title: String, pageIndex: Int) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              case .loaded(_, let metadata) = loadState,
              metadata.pageCount > 0 else {
            isAddPartPopoverVisible = false
            return
        }
        let clampedPageIndex = min(max(0, pageIndex), metadata.pageCount - 1)
        isAddPartPopoverVisible = false
        onAddPart(trimmedTitle, clampedPageIndex)
    }

    func openTableOfContentsOverlay() {
        guard canInteractWithTableOfContents else { return }
        if hasSavedTableOfContents {
            openSavedPageOverlay(.tableOfContents)
        } else if hasBuiltInTableOfContents {
            dismissTransientControls()
            withAnimation(.snappy(duration: 0.22)) {
                activeOverlay = .builtInTableOfContents
            }
        }
    }

    func openSavedPageOverlay(_ kind: ReaderSavedPageKind) {
        guard canInteractWithTableOfContents else { return }
        let hasSavedPage = switch kind {
        case .tableOfContents: hasSavedTableOfContents
        case .notes: hasSavedNotes
        }
        guard hasSavedPage else { return }
        dismissTransientControls()
        withAnimation(.snappy(duration: 0.22)) {
            activeOverlay = .savedPage(kind)
        }
    }

    func closeActiveOverlay() {
        withAnimation(.snappy(duration: 0.2)) {
            activeOverlay = nil
        }
    }

    func jumpToPage(_ pageIndex: Int) {
        guard let metadata = loadedMetadata, metadata.pageCount > 0 else { return }
        let clampedPage = min(max(0, pageIndex), metadata.pageCount - 1)
        let targetSpread = clampedPage / pageMode.pagesPerSpread
        currentSpreadIndex = targetSpread
        persistPage(for: targetSpread)
    }

    func closeReader() {
        dismissTransientControls()
        activeOverlay = nil
        if case .loaded(let pageCache, _) = loadState {
            pageCache.shutdown()
            persistPage(for: currentSpreadIndex)
        }
        dismiss()
    }

    func persistPage(for spreadIndex: Int, pageMode overrideMode: ReaderPageMode? = nil) {
        guard case .loaded(_, let metadata) = loadState, metadata.pageCount > 0 else {
            return
        }
        let stride = (overrideMode ?? pageMode).pagesPerSpread
        let pageIndex = min(max(0, spreadIndex * stride), metadata.pageCount - 1)
        onPageChanged(pageIndex)
    }
}
