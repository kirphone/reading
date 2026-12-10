import Foundation

// MARK: - Injected CSS & JS Engine

nonisolated enum ReaderEPUBWebScript {
    static let messageHandlerName = "readingEPUB"
    static let scrubMessageHandlerName = "readingEPUBScrub"

    /// Prevents WebKit from placing a broken `com.apple.webarchive` with
    /// `application/xhtml+xml` MIME type and unclosed HTML5 `<meta>` tags onto `UIPasteboard`
    /// when copying text from local `.xhtml` EPUB chapters.
    static let plainTextCopyScript: String = """
    (function() {
        if (window.__readingCopyListenerInstalled) {
            return;
        }
        window.__readingCopyListenerInstalled = true;

        document.addEventListener('copy', function(event) {
            var selection = window.getSelection ? window.getSelection() : null;
            var text = selection ? selection.toString() : '';
            if (!text || text.length === 0) {
                return;
            }
            if (event.clipboardData) {
                event.clipboardData.setData('text/plain', text);
            }
            event.preventDefault();
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName)) {
                window.webkit.messageHandlers.\(messageHandlerName).postMessage({
                    type: 'copy',
                    text: text
                });
            }
        }, true);
    })();
    """

    static func paginationCSS(
        for geometry: ReaderEPUBSpreadGeometry,
        fontSize: Int
    ) -> String {
        let clampedFontSize = ReaderEPUBTypography.clamped(fontSize)
        let columnRules: String = switch geometry.pageMode {
        case .twoPage:
            """
            column-count: 2 !important;
            -webkit-column-count: 2 !important;
            """
        case .singlePage:
            """
            column-count: 1 !important;
            -webkit-column-count: 1 !important;
            column-width: \(geometry.columnWidth)px !important;
            -webkit-column-width: \(geometry.columnWidth)px !important;
            """
        }
        let pageBackgroundCSS: String = switch geometry.pageMode {
        case .twoPage:
            "background-color: #ffffff;"
        case .singlePage:
            "background: transparent !important;\n            background-color: transparent !important;"
        }
        return """
        html {
            margin: 0 !important;
            padding: 0 !important;
            width: 100% !important;
            height: \(geometry.spreadHeight)px !important;
            overflow-y: hidden !important;
            overflow-x: auto !important;
            -webkit-text-size-adjust: 100% !important;
            touch-action: manipulation !important;
            font-size: \(clampedFontSize)px !important;
            \(pageBackgroundCSS)
        }
        body {
            box-sizing: border-box !important;
            margin: 0 !important;
            padding: \(geometry.pageInsetY)px \(geometry.pageInsetX)px !important;
            width: \(geometry.spreadWidth)px !important;
            height: \(geometry.spreadHeight)px !important;
            max-width: none !important;
            min-width: 0 !important;
            \(columnRules)
            column-gap: \(geometry.columnGap)px !important;
            -webkit-column-gap: \(geometry.columnGap)px !important;
            column-fill: auto !important;
            -webkit-column-fill: auto !important;
            overflow-wrap: break-word !important;
            word-wrap: break-word !important;
            touch-action: manipulation !important;
            font-family: -apple-system-ui-serif, "Iowan Old Style", Georgia, serif;
            font-size: \(clampedFontSize)px !important;
            line-height: 1.55 !important;
            color: #1c1c1e;
            \(pageBackgroundCSS)
        }
        p, li, blockquote, dd, dt {
            font-size: 1rem !important;
            line-height: 1.55 !important;
        }
        img, svg, video, canvas {
            max-width: 100% !important;
            max-height: \(geometry.maxMediaHeight)px !important;
            height: auto !important;
            object-fit: contain !important;
            break-inside: avoid !important;
            -webkit-column-break-inside: avoid !important;
        }
        figure, pre, table {
            max-width: 100% !important;
            break-inside: avoid !important;
            -webkit-column-break-inside: avoid !important;
        }
        a {
            color: #0a58ca;
        }
        html.reading-transparent-bg,
        html.reading-transparent-bg body,
        html.reading-transparent-bg div,
        html.reading-transparent-bg section,
        html.reading-transparent-bg article,
        html.reading-transparent-bg main,
        html.reading-transparent-bg header,
        html.reading-transparent-bg footer,
        html.reading-transparent-bg p,
        html.reading-transparent-bg span,
        html.reading-transparent-bg blockquote,
        html.reading-transparent-bg ul,
        html.reading-transparent-bg ol,
        html.reading-transparent-bg li,
        html.reading-transparent-bg h1,
        html.reading-transparent-bg h2,
        html.reading-transparent-bg h3,
        html.reading-transparent-bg h4,
        html.reading-transparent-bg h5,
        html.reading-transparent-bg h6,
        html.reading-transparent-bg table,
        html.reading-transparent-bg tr,
        html.reading-transparent-bg td,
        html.reading-transparent-bg th {
            background: transparent !important;
            background-color: transparent !important;
        }
        """
    }

    static func setupScript(
        geometry: ReaderEPUBSpreadGeometry,
        fontSize: Int,
        transparentBackground: Bool
    ) -> String {
        let escapedCSS = paginationCSS(for: geometry, fontSize: fontSize)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "${", with: "\\${")

        return """
        (function() {
            window.__readingGeometry = {
                spreadWidth: \(geometry.spreadWidth),
                spreadHeight: \(geometry.spreadHeight),
                pageWidth: \(geometry.pageWidth),
                pageInsetX: \(geometry.pageInsetX),
                pageInsetY: \(geometry.pageInsetY),
                pagesPerSpread: \(geometry.pagesPerSpread)
            };

            function ensureStyle(cssText) {
                var style = document.getElementById('__reading_epub_style');
                if (!style) {
                    style = document.createElement('style');
                    style.id = '__reading_epub_style';
                    (document.head || document.documentElement).appendChild(style);
                }
                style.textContent = cssText;
            }

            ensureStyle(`\(escapedCSS)`);

            if (\(transparentBackground ? "true" : "false")) {
                document.documentElement.classList.add('reading-transparent-bg');
            } else {
                document.documentElement.classList.remove('reading-transparent-bg');
            }

            window.__readingSetTransparentBackground = function(enabled) {
                if (enabled) {
                    document.documentElement.classList.add('reading-transparent-bg');
                } else {
                    document.documentElement.classList.remove('reading-transparent-bg');
                }
            };

            window.__readingMeasureLayout = function() {
                var g = window.__readingGeometry;
                var prevSpacer = document.getElementById('__reading_tail_spacer');
                if (prevSpacer && prevSpacer.parentNode) {
                    prevSpacer.parentNode.removeChild(prevSpacer);
                }
                var sentinel = document.getElementById('__reading_end_sentinel');
                if (!sentinel && document.body) {
                    sentinel = document.createElement('span');
                    sentinel.id = '__reading_end_sentinel';
                    sentinel.style.cssText = 'display:inline-block;width:1px;height:1px;margin:0;padding:0;border:0;visibility:hidden;';
                    document.body.appendChild(sentinel);
                }

                if (document.body) {
                    void document.body.offsetWidth;
                }
                var bodyRect = document.body ? document.body.getBoundingClientRect() : null;
                var sentinelRight = 0;
                if (sentinel) {
                    var rect = sentinel.getBoundingClientRect();
                    if (bodyRect) {
                        sentinelRight = rect.right - bodyRect.left;
                    } else {
                        var scrollX = window.scrollX || document.documentElement.scrollLeft || 0;
                        sentinelRight = rect.right + scrollX;
                    }
                }
                var bodyScrollW = Math.max(
                    document.documentElement.scrollWidth || 0,
                    document.body ? (document.body.scrollWidth || 0) : 0
                );
                var effectiveRight = Math.max(sentinelRight, bodyScrollW - g.pageInsetX);
                var rawColumns = Math.max(1, Math.floor((effectiveRight - 2) / g.pageWidth) + 1);
                if (!isFinite(rawColumns) || rawColumns < 1) {
                    rawColumns = 1;
                }

                var pagesPerSpread = Math.max(1, g.pagesPerSpread || 2);
                var spreadCount = Math.max(1, Math.ceil(rawColumns / pagesPerSpread));

                // Pad odd final column in two-page mode so WKWebView paging width is an exact multiple of spreadWidth.
                if (pagesPerSpread === 2 && rawColumns % 2 === 1 && document.body) {
                    var spacer = document.createElement('div');
                    spacer.id = '__reading_tail_spacer';
                    spacer.style.cssText = 'break-before:column;-webkit-column-break-before:always;width:1px;height:1px;margin:0;padding:0;border:0;visibility:hidden;';
                    document.body.appendChild(spacer);
                }

                var actualScrollWidth = Math.max(
                    document.documentElement.scrollWidth || 0,
                    document.body ? (document.body.scrollWidth || 0) : 0
                );

                return {
                    columnCount: rawColumns,
                    spreadCount: spreadCount,
                    contentWidth: spreadCount * g.spreadWidth,
                    actualScrollWidth: actualScrollWidth
                };
            };

            function fragmentAbsoluteX(fragmentId) {
                if (!fragmentId) { return null; }
                var candidates = [fragmentId];
                try {
                    var decoded = decodeURIComponent(fragmentId);
                    if (decoded && decoded !== fragmentId) {
                        candidates.push(decoded);
                    }
                } catch (e) {}

                var el = null;
                for (var i = 0; i < candidates.length && !el; i++) {
                    var key = candidates[i];
                    el = document.getElementById(key) || document.getElementsByName(key)[0] || null;
                    if (!el && typeof CSS !== 'undefined' && CSS.escape) {
                        el = document.querySelector('[id="' + CSS.escape(key) + '"], a[name="' + CSS.escape(key) + '"]');
                    }
                }
                if (!el) { return null; }

                function pickRect(node) {
                    if (!node) { return null; }
                    if (node.getClientRects) {
                        var rects = node.getClientRects();
                        for (var r = 0; r < rects.length; r++) {
                            if (rects[r].width > 0 || rects[r].height > 0) {
                                return rects[r];
                            }
                        }
                    }
                    if (node.getBoundingClientRect) {
                        var box = node.getBoundingClientRect();
                        if (box.width > 0 || box.height > 0 || box.left !== 0 || box.top !== 0) {
                            return box;
                        }
                    }
                    return null;
                }

                var rect = pickRect(el);
                if (!rect && document.createRange) {
                    try {
                        var range = document.createRange();
                        range.selectNode(el);
                        var rangeRects = range.getClientRects();
                        if (rangeRects && rangeRects.length > 0) {
                            rect = rangeRects[0];
                        } else {
                            var rangeBox = range.getBoundingClientRect();
                            if (rangeBox.width > 0 || rangeBox.height > 0 || rangeBox.left !== 0 || rangeBox.top !== 0) {
                                rect = rangeBox;
                            }
                        }
                    } catch (e) {}
                }
                if (!rect) {
                    rect = pickRect(el.nextElementSibling) || pickRect(el.parentElement) || el.getBoundingClientRect();
                }

                var bodyRect = document.body ? document.body.getBoundingClientRect() : null;
                var absoluteX = bodyRect
                    ? (rect.left - bodyRect.left)
                    : (rect.left + (window.scrollX || document.documentElement.scrollLeft || 0));
                if (!isFinite(absoluteX) || absoluteX < 0) {
                    return 0;
                }
                return absoluteX;
            }

            window.__readingFragmentSpreadIndex = function(fragmentId) {
                var absoluteX = fragmentAbsoluteX(fragmentId);
                if (absoluteX === null) { return null; }
                var g = window.__readingGeometry;
                return Math.max(0, Math.floor((absoluteX + 1) / g.spreadWidth));
            };

            window.__readingFragmentColumnIndices = function(fragmentIds) {
                var result = {};
                if (!Array.isArray(fragmentIds) || fragmentIds.length === 0) {
                    return result;
                }
                var g = window.__readingGeometry;
                if (!g || !g.pageWidth || g.pageWidth <= 0) {
                    return result;
                }
                for (var i = 0; i < fragmentIds.length; i++) {
                    var id = fragmentIds[i];
                    var absoluteX = fragmentAbsoluteX(id);
                    if (absoluteX !== null) {
                        result[id] = Math.max(0, Math.floor((absoluteX + 1) / g.pageWidth));
                    }
                }
                return result;
            };

            if (!window.__readingTapListenerInstalled) {
                window.__readingTapListenerInstalled = true;
                document.addEventListener('click', function(event) {
                    var targetNode = event.target;
                    var targetElement = targetNode && targetNode.nodeType === 1
                        ? targetNode
                        : (targetNode ? targetNode.parentElement : null);
                    var anchor = targetElement && targetElement.closest ? targetElement.closest('a[href]') : null;
                    if (anchor) {
                        var rawHref = (anchor.getAttribute('href') || '').trim();
                        if (rawHref.length > 0 && !/^(https?:|mailto:|tel:|javascript:)/i.test(rawHref)) {
                            event.preventDefault();
                            event.stopPropagation();
                            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName)) {
                                window.webkit.messageHandlers.\(messageHandlerName).postMessage({
                                    type: 'link',
                                    href: rawHref
                                });
                            }
                        }
                        return;
                    }
                    var selection = window.getSelection ? window.getSelection().toString() : '';
                    if (selection && selection.length > 0) {
                        return;
                    }
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName)) {
                        window.webkit.messageHandlers.\(messageHandlerName).postMessage({ type: 'tap' });
                    }
                }, false);
            }
        })();
        """
    }

    static func scrubBootstrapScript(
        geometry: ReaderEPUBSpreadGeometry,
        fontSize: Int,
        transparentBackground: Bool
    ) -> String {
        let base = setupScript(
            geometry: geometry,
            fontSize: fontSize,
            transparentBackground: transparentBackground
        )
        return """
        \(base)
        (function() {
            try {
                var metrics = window.__readingMeasureLayout ? window.__readingMeasureLayout() : null;
                if (metrics && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(scrubMessageHandlerName)) {
                    window.webkit.messageHandlers.\(scrubMessageHandlerName).postMessage({
                        type: 'ready',
                        columnCount: metrics.columnCount,
                        spreadCount: metrics.spreadCount,
                        actualScrollWidth: metrics.actualScrollWidth
                    });
                }
            } catch (e) {}
        })();
        """
    }
}
