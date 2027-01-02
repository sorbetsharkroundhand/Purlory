import AppKit
import PurloryDocumentEngine
import PurloryIntelligence
import SwiftMath
import SwiftUI
import UniformTypeIdentifiers

/// Native commands, IME, undo and text-storage edit routing.
extension BlockTextView {
    var peerIsComposing: Bool {
        guard let peerRegistry, case .project(let key) = writingDocumentIdentity else { return false }
        return peerRegistry.peers(for: key).contains { $0 !== self && $0.hasMarkedText() }
    }

    @objc func undo(_ sender: Any?) {
        guard isEditable, !peerIsComposing, !hasMarkedText(), let manager = undoManager, manager.canUndo else { return }
        breakUndoCoalescing()
        manager.undo()
        if !isSourceMode { refreshRenderedBlocks(collapseInlineMath: false) }
    }

    @objc func redo(_ sender: Any?) {
        guard isEditable, !peerIsComposing, !hasMarkedText(), let manager = undoManager, manager.canRedo else { return }
        breakUndoCoalescing()
        manager.redo()
        if !isSourceMode { refreshRenderedBlocks(collapseInlineMath: false) }
    }

    func historyCommandEnabled(_ action: Selector?) -> Bool? {
        if action ==
            #selector(undo(_:)) {
            return isEditable && !peerIsComposing && !hasMarkedText() && undoManager?.canUndo == true
        }
        if action ==
            #selector(redo(_:)) {
            return isEditable && !peerIsComposing && !hasMarkedText() && undoManager?.canRedo == true
        }
        return nil
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        historyCommandEnabled(menuItem.action) ?? super.validateMenuItem(menuItem)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        historyCommandEnabled(item.action) ?? super.validateUserInterfaceItem(item)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeGraphWindow()
        if window == nil {
            overlayState.teardown()
            mediaState.cancelAsyncWork()
            workspaceInteraction?.detach()
            pendingPostUndoObserver = nil
            pendingPostUndoActions.removeAll()
            hideSelectionToolbar()
            hideImageToolbar()
            hideImageAltEditor()
            hideMathPreview()
        }
        editorWindowDidChange?(self)
        guard automaticallyFocusOnAttachment, !didInitialFocus, window != nil else { return }
        didInitialFocus = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            editorDidActivate?()
            // AppKit may provide the window undo manager only after editor activation.
            editorWindowDidChange?(self)
            DispatchQueue.main.async { [weak self] in
                // 포커스가 돌아오면 커서 문단의 수식을 소스 모드로 되돌린다.
                self?.refreshRenderedBlocks()
                self?.refreshActiveLineHighlight()
            }
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            // 포커스를 잃으면 커서가 수식 문단에 남아 있어도 렌더로 전환하고,
            // 커서 줄 하이라이트도 지운다.
            DispatchQueue.main.async { [weak self] in
                self?.refreshRenderedBlocks()
                self?.refreshActiveLineHighlight()
            }
        }
        return ok
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let workspaceTrackingArea { removeTrackingArea(workspaceTrackingArea)
            self.workspaceTrackingArea = nil
        }
        guard workspaceInteraction != nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        workspaceTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        workspaceInteraction?.mouseMoved(event)
        graphCursor(at: event.locationInWindow)?.set()
    }

    override func cursorUpdate(with event: NSEvent) {
        if let cursor = graphCursor(at: event.locationInWindow) { cursor.set() }
        else { super.cursorUpdate(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        workspaceInteraction?.mouseExited()
    }

    override func mouseDragged(with event: NSEvent) {
        if workspaceInteraction?.mouseDragged(event) == true { return }
        let previous = trackingTextSelection
        trackingTextSelection = true
        defer { trackingTextSelection = previous }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if workspaceInteraction?.mouseUp(event) == true { return }
        let previous = trackingTextSelection
        trackingTextSelection = true
        defer { trackingTextSelection = previous }
        super.mouseUp(with: event)
    }

    /// 전체 경로에서 마커 유무를 실측해 캐시를 되돌린다. 이 경로는 이미 O(문서)라
    /// 스캔 한 번이 복잡도를 바꾸지 않는다 — 마커를 지운 뒤 빠른 경로로 복귀하는 길.
    func syncMarkerFlag() {
        let ns = string as NSString
        mediaState.mayHaveMarkers =
            ns.range(of: "$$").location != NSNotFound
                || ns.range(of: "![").location != NSNotFound
    }

    /// Force-invalidates the incremental serialization cache (e.g. after full document load).
    func invalidateSerialCache() {
        serializationCache.invalidate()
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?)
        -> Bool {
        guard !peerIsComposing else { return false }
        if replacementString != nil {
            let ns = string as NSString
            let removedNewlines: Int
            if affectedCharRange.length > 0, affectedCharRange.upperBound <= ns.length {
                let old = ns.substring(with: affectedCharRange)
                removedNewlines = old.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
            } else {
                removedNewlines = 0
            }
            serializationCache.notePendingEdit(tracked: true, removedNewlines: removedNewlines)
        } else {
            serializationCache.notePendingEdit(tracked: false, removedNewlines: 0)
        }
        let manager = !allowsUndo && documentUndoManager?.isUndoRegistrationEnabled == true ? documentUndoManager : nil
        manager?.disableUndoRegistration()
        defer { manager?.enableUndoRegistration() }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    override func shouldChangeText(
        inRanges affectedRanges: [NSValue],
        replacementStrings: [String]?
    ) -> Bool {
        guard !peerIsComposing else { return false }
        let isOutermost = activeTextChangeDepth == 0
        let priorCleanCaret = cleanTypingCaretLocation
        let manager = !allowsUndo && documentUndoManager?.isUndoRegistrationEnabled == true ? documentUndoManager : nil
        manager?.disableUndoRegistration()
        defer { manager?.enableUndoRegistration() }
        let allowed = super.shouldChangeText(
            inRanges: affectedRanges, replacementStrings: replacementStrings
        )
        if allowed {
            activeTextChangeDepth += 1
            if isOutermost,
               let priorCleanCaret,
               replacementStrings != nil,
               activePasteDepth == 0,
               !isTransforming,
               undoManager?.isUndoing != true,
               undoManager?.isRedoing != true {
                registerCleanTypingCaretUndo(restoring: priorCleanCaret, inverse: nil)
            }
        }
        return allowed
    }

    override func didChangeText() {
        let bodyInsertion = mediaState.pendingMathBodyInsertion
        mediaState.pendingMathBodyInsertion = nil
        super.didChangeText()
        activeTextChangeDepth = max(0, activeTextChangeDepth - 1)
        guard !isTransforming else { return }
        let isUndoingOrRedoing = undoManager?.isUndoing == true || undoManager?.isRedoing == true
        if activePasteDepth == 0, !isSourceMode, !hasMarkedText(), !isUndoingOrRedoing {
            transformMarkerIfNeeded()
            reconcileMultilineMathAfterTyping(bodyInsertion: bodyInsertion)
            transformInlineMarkerIfNeeded()
            refreshRenderedBlocks()
        } else if hasMarkedText() {
            mediaState.lastRenderParagraphCount = 0
        }
        scheduleEditingOverlayRefresh(restartBlink: true)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let recorder = inputTraceRecorder
        guard !peerIsComposing else { return }
        cancelGraphPreview()
        let traceToken = recorder?.beginOperation(kind: .setMarkedText, composing: hasMarkedText())
        defer { if let traceToken { recorder?.endOperation(traceToken) } }
        nativeTextUpdateDepth += 1
        defer { finishNativeTextUpdate() }
        writingProjectionCapture.beginComposition()
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        writingProjectionCapture.endComposition(hasMarkedText() ? markedRange() : nil)
    }

    override func unmarkText() {
        let recorder = inputTraceRecorder
        let traceToken = recorder?.beginOperation(kind: .unmarkText, composing: hasMarkedText())
        defer { if let traceToken { recorder?.endOperation(traceToken) } }
        nativeTextUpdateDepth += 1
        defer { finishNativeTextUpdate() }
        writingProjectionCapture.beginComposition()
        super.unmarkText()
        writingProjectionCapture.endComposition(nil)
    }

    /// 커서 바로 앞에서 완성된 인라인 마커(`***…***` `**…**` `*…*` `~~…~~` `==…==` `` `…` ``)를
    /// 소비해 서식 속성으로 바꾼다 — transformMarkdown의 인라인 판.
    func transformInlineMarkerIfNeeded() {
        let sel = selectedRange()
        guard sel.length == 0 else { return }
        _ = transformInlineMarkerIfNeeded(at: sel.location)
    }

    /// Consumes a closing inline Markdown delimiter pair ending at `caretLocation` in place
    /// (preserving embedded inline math atoms and nested attributes) and returns the post-edit
    /// end offset of the converted inline span when an emphasis/code conversion occurred.
    @discardableResult
    func transformInlineMarkerIfNeeded(
        at caretLocation: Int,
        convertMath: Bool = true,
        resetTypingAttributes: Bool = true,
        registerCleanCaretUndo: Bool = true,
        onReplace: ((NSRange, Int) -> Void)? = nil
    ) -> Int? {
        guard !isSourceMode, let storage = textStorage else { return nil }
        let ns = string as NSString
        guard caretLocation > 0, caretLocation <= ns.length else { return nil }
        let lastChar = ns.character(at: caretLocation - 1)
        // 인라인 마커(`$`, `*`, `~`, `=`, `` ` ``)나 링크 닫기(`)`)로 끝나는 입력만 검사한다.
        guard lastChar == 0x24 || lastChar == 0x2A || lastChar == 0x7E
            || lastChar == 0x3D || lastChar == 0x60 || lastChar == 0x29
        else { return nil }
        let para = ns.paragraphRange(for: NSRange(location: caretLocation, length: 0))
        guard caretLocation > para.location else { return nil }
        // Never consume Markdown/math delimiters inside an existing inline code span.
        if storage.attribute(.purloryCode, at: caretLocation - 1, effectiveRange: nil) as? Bool == true {
            return nil
        }
        let info = blockInfo(in: para)
        guard info.block.supportsInlineFormatting else { return nil }
        let text = paragraphContent(para)
        let nsText = text as NSString
        let caretInPara = caretLocation - para.location
        guard caretInPara <= nsText.length else { return nil }

        // "$…$" 닫기 타이핑 — 인라인 수식 원자로 즉시 전환 (이슈 #20).
        // 코드 스팬·링크 목적지에 걸친 쌍은 변환하지 않는다.
        if convertMath, lastChar == 0x24 {
            if caretIsInsideUnclosedLinkDestination(in: para, content: text, caretInPara: caretInPara) {
                return nil
            }
            let skips = inlineCodeSkips(in: para, content: text)
            if MathScanner.closingInline(in: text, atCaret: caretInPara, skipping: skips) != nil {
                _ = convertInlineMath(in: para, onReplace: onReplace)
                return nil
            }
        }

        if lastChar != 0x29, lastChar != 0x24 {
            if caretIsInsideUnclosedLinkDestination(in: para, content: text, caretInPara: caretInPara) {
                return nil
            }
            let links = inlineLinks(in: para, content: text)
            var codeAttrRanges: [NSRange] = []
            storage.enumerateAttribute(.purloryCode, in: para, options: []) { value, run, _ in
                if value as? Bool == true {
                    codeAttrRanges.append(
                        NSRange(location: run.location - para.location, length: run.length)
                    )
                }
            }
            let rawCodeRanges = MarkdownInlineScanner.rawInlineCodeRanges(
                in: text, links: links, protectedRanges: codeAttrRanges
            )
            let rawMathRanges: [NSRange]
            if nsText.range(of: "$", options: .literal).location != NSNotFound {
                var skips = inlineCodeSkips(in: para, content: text)
                if !rawCodeRanges.isEmpty { skips.append(contentsOf: rawCodeRanges) }
                rawMathRanges = MathScanner.regions(in: text, skipping: skips).map(\.range)
            } else {
                rawMathRanges = []
            }
            var nonCodeProtected = codeAttrRanges
            if !rawCodeRanges.isEmpty { nonCodeProtected.append(contentsOf: rawCodeRanges) }
            if !rawMathRanges.isEmpty { nonCodeProtected.append(contentsOf: rawMathRanges) }
            for rule in InlineMarkdown.typingRules {
                let isCode = rule.attrs[.purloryCode] as? Bool == true
                guard let match = MarkdownInlineScanner.closingTypingMatch(
                    pattern: rule.pattern,
                    isCode: isCode,
                    in: text,
                    atCaret: caretInPara,
                    links: links,
                    protectedRanges: isCode ? codeAttrRanges : nonCodeProtected
                ) else { continue }
                let openRange = NSRange(
                    location: para.location + match.range.location,
                    length: match.body.location - match.range.location
                )
                let bodyRange = NSRange(
                    location: para.location + match.body.location,
                    length: match.body.length
                )
                let closeRange = NSRange(
                    location: para.location + match.body.upperBound,
                    length: match.range.upperBound - match.body.upperBound
                )
                let markerRange = NSRange(
                    location: para.location + match.range.location, length: match.range.length
                )
                let expandedBody = isCode ? expandedInlineMathText(in: bodyRange) : nil
                let expectedInner = expandedBody?.text ?? nsText.substring(with: match.body)
                let priorCleanCaret = cleanTypingCaretLocation
                isTransforming = true
                let changed = shouldChangeText(in: markerRange, replacementString: expectedInner)
                var finalBodyLength = bodyRange.length
                if changed {
                    storage.beginEditing()
                    if closeRange.length > 0 {
                        storage.deleteCharacters(in: closeRange)
                        onReplace?(closeRange, 0)
                    }
                    var styledBodyRange = bodyRange
                    if isCode {
                        let mathDelta = expandInlineMathAtomsInPlace(in: bodyRange, onReplace: onReplace)
                        styledBodyRange = NSRange(
                            location: bodyRange.location,
                            length: bodyRange.length + mathDelta
                        )
                        finalBodyLength = styledBodyRange.length
                        storage.removeAttribute(.purloryBold, range: styledBodyRange)
                        storage.removeAttribute(.purloryItalic, range: styledBodyRange)
                        storage.removeAttribute(.purloryStrikethrough, range: styledBodyRange)
                        storage.removeAttribute(.purloryHighlight, range: styledBodyRange)
                        storage.removeAttribute(.purloryColor, range: styledBodyRange)
                    }
                    storage.addAttributes(rule.attrs, range: styledBodyRange)
                    if openRange.length > 0 {
                        storage.deleteCharacters(in: openRange)
                        onReplace?(openRange, 0)
                    }
                    storage.endEditing()
                    let newPara = (string as NSString).paragraphRange(
                        for: NSRange(location: para.location, length: 0)
                    )
                    applyBlock(
                        info.block, checked: info.checked, marker: info.marker,
                        indent: info.indent, codeLang: info.codeLang,
                        to: newPara, registerUndo: false
                    )
                    didChangeText()
                }
                isTransforming = false
                guard changed else { return nil }
                let finalBodyEnd = markerRange.location + finalBodyLength
                if resetTypingAttributes {
                    resetTypingAttributesToParagraphStyle(at: finalBodyEnd)
                    if registerCleanCaretUndo {
                        registerCleanTypingCaretUndo(restoring: priorCleanCaret, inverse: finalBodyEnd)
                    }
                }
                return finalBodyEnd
            }
        }

        // `[텍스트](주소)` 닫는 `)` 타이핑 시 즉시 인라인 링크 장식 갱신.
        if caretInPara > 0, nsText.character(at: caretInPara - 1) == 41 {
            decorateInlineLinks(in: para)
        }
        return nil
    }

    /// Resets `typingAttributes` to clean paragraph style without trailing inline emphasis.
    func resetTypingAttributesToParagraphStyle(at location: Int) {
        let ns = string as NSString
        let clamped = min(max(0, location), ns.length)
        let para = ns.paragraphRange(for: NSRange(location: clamped, length: 0))
        let info = blockInfo(in: para)
        var typing = styleAttributes(for: info.block, checked: info.checked, indent: info.indent)
        typing[.purloryBlock] = info.block.rawValue
        if info.checked { typing[.purloryChecked] = true }
        if let marker = info.marker { typing[.purloryMarker] = marker }
        if info.indent > 0 { typing[.purloryIndent] = info.indent }
        if let codeLang = info.codeLang { typing[.purloryCodeLang] = codeLang }
        typingAttributes = typing
        cleanTypingCaretLocation = clamped
        updateTailSnapshot()
    }

    func transformMarkerIfNeeded() {
        guard !isSourceMode else { return }
        let sel = selectedRange()
        guard sel.length == 0 else { return }
        let ns = string as NSString
        let para = ns.paragraphRange(for: sel)
        guard para.length > 0 else { return }
        let first = ns.character(at: para.location)
        // 블록 마커 시작 후보(`[`, `>`, `` ` ``, `$`, `-`, `#`, `*`, `0`~`9`)가 아니면 문단 복사·정규식을 건너뛴다.
        guard first == 0x5B || first == 0x3E || first == 0x60 || first == 0x24
            || first == 0x2D || first == 0x23 || first == 0x2A || (0x30 ... 0x39).contains(first)
        else { return }
        let info = blockInfo(in: para)
        let text = paragraphContent(para)

        if info.block == .bullet {
            // "- [ ] "를 두 단계로 쓰는 경우: bullet 상태에서 "[ ] " → todo.
            if let match = text.range(of: #"^\[\s?\]\s"#, options: .regularExpression) {
                consumeMarker(
                    length: text[text.startIndex ..< match.upperBound].utf16.count,
                    in: para, block: .todo, indent: info.indent
                )
            }
            return
        }
        if info.block == .quote, text.hasPrefix("> "), info.indent < 6 {
            consumeMarker(length: 2, in: para, block: .quote, indent: info.indent + 1)
            return
        }
        guard info.block == .p else { return }

        if text == "```" {
            consumeMarker(length: 3, in: para, block: .code)
        } else if let match = text.range(of: #"^```([A-Za-z0-9_+#.-]+)\s$"#, options: .regularExpression) {
            let lang = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            consumeMarker(
                length: text[text.startIndex ..< match.upperBound].utf16.count,
                in: para, block: .code, codeLang: lang.isEmpty ? nil : lang
            )
        } else if text == "$$ " {
            consumeMarker(length: 3, in: para, block: .math)
        } else if text.hasPrefix("$$"), text.hasSuffix("$$"), text.count >= 5 {
            // "$$H_2$$"처럼 여닫는 마커까지 통째로 타이핑한 경우 — 마커를 벗겨
            // 수식 블록으로 바꾼다 ("$$ " 두 글자+공백 방식과 동일한 결과).
            consumeMathWrapper(in: para)
        } else if text == "---" {
            consumeDivider(in: para)
        } else if text.hasPrefix("###### ") {
            consumeMarker(length: 7, in: para, block: .h6)
        } else if text.hasPrefix("##### ") {
            consumeMarker(length: 6, in: para, block: .h5)
        } else if text.hasPrefix("#### ") {
            consumeMarker(length: 5, in: para, block: .h4)
        } else if text.hasPrefix("### ") {
            consumeMarker(length: 4, in: para, block: .h3)
        } else if text.hasPrefix("## ") {
            consumeMarker(length: 3, in: para, block: .h2)
        } else if text.hasPrefix("# ") {
            consumeMarker(length: 2, in: para, block: .h1)
        } else if let match = text.range(of: #"^\[\s?\]\s"#, options: .regularExpression) {
            consumeMarker(
                length: text[text.startIndex ..< match.upperBound].utf16.count,
                in: para, block: .todo
            )
        } else if text.hasPrefix("> ") {
            consumeMarker(length: 2, in: para, block: .quote)
        } else if text.hasPrefix("- ") || text.hasPrefix("* ") {
            consumeMarker(length: 2, in: para, block: .bullet)
        } else if let match = text.range(of: #"^(\d+)\.\s"#, options: .regularExpression) {
            let marker = String(text[text.startIndex ..< match.upperBound])
                .trimmingCharacters(in: .whitespaces)
            consumeMarker(
                length: text[text.startIndex ..< match.upperBound].utf16.count,
                in: para, block: .number, marker: marker
            )
        }
    }

    func consumeMarker(
        length: Int, in paragraph: NSRange, block: PurloryBlock,
        marker: String? = nil, indent: Int = 0, codeLang: String? = nil
    ) {
        guard let storage = textStorage else { return }
        isTransforming = true
        let markerRange = NSRange(location: paragraph.location, length: length)
        if shouldChangeText(in: markerRange, replacementString: "") {
            storage.replaceCharacters(in: markerRange, with: "")
            didChangeText()
        }
        isTransforming = false
        let ns = string as NSString
        let newPara = ns.paragraphRange(for: NSRange(location: paragraph.location, length: 0))
        applyBlock(block, marker: marker, indent: indent, codeLang: codeLang, to: newPara)
    }

    /// "$$…$$" 한 줄을 마커 없이 수식 블록으로 — 내용만 남기고 블록을 부여한다.
    func consumeMathWrapper(in paragraph: NSRange) {
        guard let storage = textStorage else { return }
        let text = paragraphContent(paragraph)
        guard text.count >= 5 else { return }
        let inner = String(text.dropFirst(2).dropLast(2))
        isTransforming = true
        let contentRange = NSRange(
            location: paragraph.location, length: (text as NSString).length
        )
        if shouldChangeText(in: contentRange, replacementString: inner) {
            storage.replaceCharacters(in: contentRange, with: inner)
            didChangeText()
        }
        isTransforming = false
        let newPara = (string as NSString).paragraphRange(
            for: NSRange(location: paragraph.location, length: 0)
        )
        applyBlock(.math, to: newPara)
        refreshRenderedBlocks()
    }

    func consumeDivider(in paragraph: NSRange) {
        guard let storage = textStorage else { return }
        isTransforming = true
        let markerRange = NSRange(location: paragraph.location, length: 3)
        if shouldChangeText(in: markerRange, replacementString: "") {
            storage.replaceCharacters(in: markerRange, with: "")
            didChangeText()
        }
        isTransforming = false
        let ns = string as NSString
        let dividerPara = ns.paragraphRange(for: NSRange(location: paragraph.location, length: 0))
        applyBlock(.divider, to: dividerPara)
        // 디자인처럼 아래에 새 문단을 만들고 커서를 옮긴다.
        setSelectedRange(NSRange(location: dividerPara.upperBound > dividerPara.location
                ? dividerPara.upperBound - 1 : dividerPara.location, length: 0))
        insertText("\n", replacementRange: selectedRange())
        let caretPara = (string as NSString).paragraphRange(
            for: NSRange(location: selectedRange().location, length: 0)
        )
        applyBlock(.p, to: caretPara)
    }

    // MARK: 키 동작 (Enter/Backspace/Tab 블록 규칙)

    override func insertTab(_ sender: Any?) {
        if !isSourceMode, !hasMarkedText(), indentListOrQuote(delta: 1) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if !isSourceMode, !hasMarkedText(), indentListOrQuote(delta: -1) { return }
        super.insertBacktab(sender)
    }

    /// 목록(`.bullet`, `.number`, `.todo`) 및 인용(`.quote`) 문단의 들여쓰기를 증감한다.
    @discardableResult
    func indentListOrQuote(delta: Int) -> Bool {
        let sel = selectedRange()
        let ns = string as NSString
        let firstPara = ns.paragraphRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
        let firstInfo = blockInfo(in: firstPara)
        guard [.bullet, .number, .todo, .quote].contains(firstInfo.block) else { return false }
        var changed = false
        var location = sel.location
        repeat {
            let para = ns.paragraphRange(for: NSRange(location: min(location, ns.length), length: 0))
            let info = blockInfo(in: para)
            if [.bullet, .number, .todo, .quote].contains(info.block) {
                let nextIndent = min(6, max(0, info.indent + delta))
                if nextIndent != info.indent {
                    let nextMarker = info.block == .number && delta > 0 ? "1." : info.marker
                    applyBlock(
                        info.block, checked: info.checked, marker: nextMarker,
                        indent: nextIndent, to: para
                    )
                    changed = true
                }
            }
            location = para.upperBound
        } while location < sel.upperBound
        return changed || [.bullet, .number, .todo, .quote].contains(firstInfo.block)
    }

    override func insertLineBreak(_ sender: Any?) {
        guard !hasMarkedText() else { return super.insertLineBreak(sender) }
        guard mediaState.selectedImageLocation == nil else { return insertNewline(sender) }
        // U+2028 is a line separator, not a paragraph separator. Use the normal
        // input path for undo, autosave and inline attributes without resetting
        // the block or advancing a list number as Enter does.
        insertText("\u{2028}", replacementRange: selectedRange())
        refreshActiveLineHighlight()
    }

    override func insertNewline(_ sender: Any?) {
        nativeTextUpdateDepth += 1
        defer { finishNativeTextUpdate() }
        if isSourceMode {
            super.insertNewline(sender)
            return
        }
        // 이미지 객체 선택 중 Enter — 이미지 아래에 새 문단을 만들고 커서를 옮긴다
        // (그림 블럭 완성도). insertText가 막혀 있어 기본 경로로는 아무 일도 없다.
        if let loc = mediaState.selectedImageLocation {
            let para = (string as NSString).paragraphRange(
                for: NSRange(location: min(loc, (string as NSString).length), length: 0)
            )
            imageLineBreak(after: para)
            return
        }
        guard !hasMarkedText() else { return super.insertNewline(sender) }
        defer { breakUndoCoalescing() }
        let sel = selectedRange()
        let ns = string as NSString
        let para = ns.paragraphRange(for: sel)
        let info = blockInfo(in: para)

        // Typing `$$` + Enter (or `$$<latex>` + Enter) on a prose paragraph opens a canonical
        // multiline `.math` block (`open` / `mid` / `close`) atomically.
        if sel.length == 0, info.block == .p {
            let content = paragraphContent(para)
            let contentLen = (content as NSString).length
            let caretInPara = min(max(0, sel.location - para.location), contentLen)
            let beforeCaret = (content as NSString).substring(to: caretInPara)
            if Self.isMultilineMathOpenerLine(beforeCaret) {
                openMultilineMathBlock(in: para, caretInPara: caretInPara)
                return
            }
        }

        // Multiline `.math` Enter lifecycle: keep interior lines inside the group and provide
        // clean exits on closing `$$` + Enter or trailing empty-line Enter.
        if info.block == .math, let delim = mathDelim(in: para) {
            handleMultilineMathNewline(sender, para: para, selection: sel, delim: delim)
            return
        }

        // 빈 목록/코드 블록에서 Enter → 들여쓰기가 있으면 한 단계 내리고, 0이면 본문으로 해제.
        if sel.length == 0, paragraphContent(para).isEmpty,
           [.bullet, .number, .todo, .code].contains(info.block) {
            if info.indent > 0 {
                applyBlock(
                    info.block, checked: false, marker: info.marker,
                    indent: info.indent - 1, to: para
                )
            } else {
                applyBlock(.p, to: para)
            }
            return
        }

        super.insertNewline(sender)

        // 새 문단의 블록 상속 규칙.
        let caretPara = (string as NSString).paragraphRange(
            for: NSRange(location: selectedRange().location, length: 0)
        )
        switch info.block {
        case .h1, .h2, .h3, .h4, .h5, .h6, .quote, .math, .divider, .image:
            applyBlock(.p, to: caretPara)
        case .todo:
            applyBlock(.todo, checked: false, indent: info.indent, to: caretPara)
        case .number:
            let next = (Int((info.marker ?? "1.").dropLast()) ?? 1) + 1
            applyBlock(.number, marker: "\(next).", indent: info.indent, to: caretPara)
        case .bullet:
            applyBlock(.bullet, indent: info.indent, to: caretPara)
        case .code:
            applyBlock(.code, codeLang: info.codeLang, to: caretPara)
        case .p:
            if blockInfo(in: caretPara).block != .p {
                applyBlock(.p, to: caretPara)
            }
        }
    }

    override func moveLeft(_ sender: Any?) {
        moveAcrossMathSyntax { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        moveAcrossMathSyntax { super.moveRight(sender) }
    }

    override func moveUp(_ sender: Any?) {
        moveAcrossMathSyntax { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        moveAcrossMathSyntax { super.moveDown(sender) }
    }

    /// Leave programmatic selections (including undo) untouched. Only adjust
    /// a native arrow movement that would land inside invisible syntax.
    private func moveAcrossMathSyntax(_ move: () -> Void) {
        let previous = selectedRange()
        let composing = hasMarkedText()
        move()
        let next = selectedRange()
        guard !isSourceMode, !composing, !hasMarkedText(), next.length == 0,
              storageMathDelim(in: next) != nil, let storage = textStorage else { return }
        let group: NSRange
        let body: NSRange
        if let region = mediaState.mathEditingRegion, let activeEquation,
           NSLocationInRange(next.location, region.group) {
            group = region.group
            body = activeEquation
        } else {
            guard let owner = mathGroup(containing: next.location),
                  let local = MathGraphSource.extract(rawSource: paragraphContent(owner),
                                                      isCompleteDisplay: true, delimiterForm: .multiline).equationRange
            else { return }
            group = owner
            body = NSRange(location: group.location + local.location, length: local.length)
        }
        guard next.location < body.location || next.location > body.upperBound else { return }
        let exiting = NSLocationInRange(previous.location, group)
        let target: Int = if next.location < body.location {
            exiting && group.location > 0 ? group.location - 1 : body.location
        } else {
            exiting && group.upperBound < storage.length ? group.upperBound : body.upperBound
        }
        setSelectedRange(NSRange(location: target, length: 0))
    }

    /// Fence lines belong to the manuscript, but a deletion at the edge of
    /// the visible expression must not splice it into an invisible directive.
    var activeEquation: NSRange? {
        guard !isSourceMode, !hasMarkedText(), let region = mediaState.mathEditingRegion,
              region.revision == storageEditGeneration, selectedRange().length == 0 else { return nil }
        return region.equation
    }

    override func deleteForward(_ sender: Any?) {
        if let activeEquation, selectedRange().location == activeEquation.upperBound { return }
        super.deleteForward(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        if let activeEquation, selectedRange().location == activeEquation.location { return }
        if isSourceMode {
            super.deleteBackward(sender)
            return
        }
        // 이미지가 객체 선택된 상태면 백스페이스로 문단째 지운다 (요구 3).
        if let loc = mediaState.selectedImageLocation {
            let para = (string as NSString).paragraphRange(
                for: NSRange(location: min(loc, (string as NSString).length), length: 0)
            )
            deleteImageParagraph(para)
            return
        }
        let sel = selectedRange()
        if sel.length == 0, !hasMarkedText() {
            let ns = string as NSString
            let para = ns.paragraphRange(for: sel)
            let info = blockInfo(in: para)
            // 블록 문단 맨 앞에서 Backspace → 들여쓰기가 있으면 먼저 내리고, 0이면 블록 해제.
            if sel.location == para.location, info.block != .p {
                if info.block == .math, let delim = mathDelim(in: para), delim != "open" {
                    // Inside a multiline `.math` group (`mid` / `close`), Backspace at line start
                    // merges with the preceding line instead of splitting the group into `.p`.
                    super.deleteBackward(sender)
                    return
                }
                if info.indent > 0 {
                    applyBlock(
                        info.block, checked: info.checked, marker: info.marker,
                        indent: info.indent - 1, to: para
                    )
                } else {
                    applyBlock(.p, to: para)
                    if info.block == .math {
                        reconcileMultilineMath(around: para)
                    }
                }
                return
            }
        }
        super.deleteBackward(sender)
    }

    override func keyDown(with event: NSEvent) {
        let recorder = inputTraceRecorder
        let traceToken = recorder?.beginOperation(
            kind: .keyDown,
            eventTimestamp: event.timestamp,
            composing: hasMarkedText()
        )
        defer { if let traceToken { recorder?.endOperation(traceToken) } }
        workspaceInteraction?.keyDown(event)
        if mediaState.selectedImageLocation != nil, handleObjectKey(event) { return }
        if handleMathEditingKey(event) { return }
        // AppKit coalesces adjacent typing even across idle time and event groups.
        // A new burst must not undo earlier writing; never split a live IME session.
        if !hasMarkedText(), let previous = lastTypingKeyTimestamp,
           event.timestamp - previous >= 2 {
            breakUndoCoalescing()
        }
        lastTypingKeyTimestamp = event.timestamp
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        let previousSoftReturn = isHandlingSoftReturn
        isHandlingSoftReturn = modifiers == .shift && (event.keyCode == 36 || event.keyCode == 76)
        defer { isHandlingSoftReturn = previousSoftReturn }
        // Let the input method handle/commit marked text before remapping the
        // resulting newline command. A raw key interception skips Hangul IME.
        // Hold a composition scope across the key event when marked text is already
        // active so a Hangul syllable transition (commit old syllable -> mark new
        // jamo within one keyDown) does not fire a false intermediate IME commit.
        let wasComposing = hasMarkedText()
        if wasComposing { writingProjectionCapture.beginComposition() }
        defer {
            if wasComposing {
                writingProjectionCapture.endComposition(hasMarkedText() ? markedRange() : nil)
            }
        }
        super.keyDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        if isHandlingSoftReturn, !hasMarkedText(),
           selector == #selector(NSStandardKeyBindingResponding.insertNewline(_:))
           || selector == #selector(NSStandardKeyBindingResponding.insertNewlineIgnoringFieldEditor(_:)) {
            super.doCommand(by: #selector(NSStandardKeyBindingResponding.insertLineBreak(_:)))
        } else {
            super.doCommand(by: selector)
        }
    }

    /// 수식 소스 모드에서의 객체 조작 키 — 이동(⌥↑↓)·문단 삭제(⌘⌦)·블록 탈출(⌘Enter)만 가로채고
    /// 나머지 입력은 LaTeX 편집으로 그대로 흘려보낸다 (이슈 #22, #321).
    func handleMathEditingKey(_ event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !isTransforming, !isSourceMode, !hasMarkedText() else {
            return false
        }
        let ns = string as NSString
        let sel = selectedRange()
        let para = ns.paragraphRange(
            for: NSRange(location: min(sel.location, ns.length), length: 0)
        )
        guard blockInfo(in: para).block == .math,
              NSIntersectionRange(sel, para).length > 0 || NSLocationInRange(sel.location, para)
              || sel.location == para.location
        else { return false }
        let raw = event.charactersIgnoringModifiers ?? ""
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        if flags == .command, (event.keyCode == 36 || event.keyCode == 76 || raw == "\r" || raw == "\n") {
            exitMathBlockToParagraph()
            return true
        }
        guard let upScalar = UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue),
              let downScalar = UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue),
              let deleteForwardScalar = UnicodeScalar(NSEvent.SpecialKey.deleteForward.rawValue)
        else { return false }
        let upArrow = String(upScalar)
        let downArrow = String(downScalar)
        let deleteForward = String(deleteForwardScalar)
        switch (raw, flags.contains(.option), flags.contains(.command)) {
        case (upArrow, true, false):
            moveMathParagraph(para, offset: -1)
        case (downArrow, true, false):
            moveMathParagraph(para, offset: 1)
        case (deleteForward, _, true):
            deleteMathParagraph(para)
        default:
            return false
        }
        return true
    }

    // MARK: Multiline display math lifecycle (#321)

    func mathLineAttributes(delim: String?) -> [NSAttributedString.Key: Any] {
        var attrs = styleAttributes(for: .math, checked: false, indent: 0)
        attrs[.purloryBlock] = PurloryBlock.math.rawValue
        if let delim, !delim.isEmpty {
            attrs[.purloryMathDelim] = delim
        }
        return attrs
    }

    private func proseLineAttributes() -> [NSAttributedString.Key: Any] {
        var attrs = styleAttributes(for: .p, checked: false, indent: 0)
        attrs[.purloryBlock] = PurloryBlock.p.rawValue
        return attrs
    }

    /// Replaces `range` with `replacement` as a single undoable edit, restoring selection and
    /// empty-trailing-paragraph `.p` typing attributes symmetrically across Undo/Redo.
    @discardableResult
    func replaceMathRangeAtomically(
        _ range: NSRange,
        with replacement: NSAttributedString,
        caretAfter newCaret: NSRange,
        forceProseAtEmptyTail: Bool,
        markHasMarkers: Bool = false
    ) -> Bool {
        guard let storage = textStorage else { return false }
        let prevSelection = selectedRange()
        isTransforming = true
        let changed = shouldChangeText(in: range, replacementString: replacement.string)
        if changed {
            storage.beginEditing()
            storage.replaceCharacters(in: range, with: replacement)
            storage.endEditing()
            setSelectedRange(newCaret)
            if forceProseAtEmptyTail {
                typingAttributes = proseLineAttributes()
                updateTailSnapshot()
            } else {
                syncTypingAttributes()
            }
            // Shared documents register their text undo in the coordinator. On redo that
            // replacement must run before the selection is restored in the new coordinates.
            didChangeText()
            registerSelectionStateUndo(
                restoring: [prevSelection],
                cleanCaret: nil,
                inverseSelections: [newCaret],
                inverseCleanCaret: nil,
                inverseForceProseAtEmptyTail: forceProseAtEmptyTail
            )
        }
        isTransforming = false
        guard changed else { return false }
        if markHasMarkers { mediaState.mayHaveMarkers = true }
        refreshRenderedBlocks()
        scheduleEditingOverlayRefresh(restartBlink: true)
        return true
    }

    /// Opens a canonical `open` / `mid` / `close` multiline `.math` block in one atomic undoable edit.
    private func openMultilineMathBlock(in para: NSRange, caretInPara: Int) {
        let content = paragraphContent(para)
        let nsContent = content as NSString
        let hasTrailingNewline = para.length > nsContent.length
        let clampedCaret = min(max(0, caretInPara), nsContent.length)
        let beforeCaret = nsContent.substring(to: clampedCaret)
        let afterCaret = nsContent.substring(from: clampedCaret)

        let line0 = beforeCaret + "\n"
        let line1 = afterCaret + "\n"
        let line2 = "$$" + (hasTrailingNewline ? "\n" : "")

        let built = NSMutableAttributedString()
        built.append(NSAttributedString(string: line0, attributes: mathLineAttributes(delim: "open")))
        built.append(NSAttributedString(string: line1, attributes: mathLineAttributes(delim: "mid")))
        built.append(NSAttributedString(string: line2, attributes: mathLineAttributes(delim: "close")))

        let newCaret = NSRange(location: para.location + (line0 as NSString).length, length: 0)
        replaceMathRangeAtomically(
            para,
            with: built,
            caretAfter: newCaret,
            forceProseAtEmptyTail: false,
            markHasMarkers: true
        )
    }

    /// Handles `Enter` inside a multiline `.math` block (`open` / `mid` / `close`).
    private func handleMultilineMathNewline(
        _ sender: Any?,
        para: NSRange,
        selection sel: NSRange,
        delim: String
    ) {
        let ns = string as NSString
        if sel.length == 0 {
            let content = paragraphContent(para)
            let contentLen = (content as NSString).length

            // Trailing empty `mid` line exit: consistent with `.code` empty-line exit.
            if delim == "mid", content.isEmpty {
                if para.upperBound < ns.length {
                    let nextPara = ns.paragraphRange(for: NSRange(location: para.upperBound, length: 0))
                    if storageBlockInfo(in: nextPara).block == .math,
                       storageMathDelim(in: nextPara) == "close",
                       paragraphContent(nextPara).trimmingCharacters(in: .whitespaces) == "$$" {
                        exitTrailingEmptyMidLineBeforeClose(emptyMidPara: para, closePara: nextPara)
                        return
                    }
                    if storageBlockInfo(in: nextPara).block != .math {
                        exitUnclosedEmptyMidLine(emptyMidPara: para)
                        return
                    }
                } else {
                    exitUnclosedEmptyMidLine(emptyMidPara: para)
                    return
                }
            }

            // Caret at start of opening `$$` line (`|$$`) -> insert a plain `.p` line above the group.
            if delim == "open", sel.location == para.location {
                let insertedStart = para.location
                super.insertNewline(sender)
                let insertedPara = (string as NSString).paragraphRange(
                    for: NSRange(location: insertedStart, length: 0)
                )
                applyBlock(.p, to: insertedPara)
                reconcileMultilineMath(around: insertedPara)
                refreshRenderedBlocks()
                return
            }

            // Caret at end of closing `$$` line -> cleanly exit to a new `.p` paragraph below.
            if delim == "close", sel.location == para.location + contentLen {
                let prevSelection = sel
                super.insertNewline(sender)
                let newCaret = selectedRange()
                let caretPara = (string as NSString).paragraphRange(
                    for: NSRange(location: newCaret.location, length: 0)
                )
                applyBlock(.p, to: caretPara)
                registerSelectionStateUndo(
                    restoring: [prevSelection],
                    cleanCaret: nil,
                    inverseSelections: [newCaret],
                    inverseCleanCaret: nil,
                    inverseForceProseAtEmptyTail: isCaretOnEmptyTrailingParagraph
                )
                refreshRenderedBlocks()
                return
            }

            // Caret before closing `$$` -> split inside the math group and reconcile delimiters.
            if delim == "close" {
                let originLocation = min(para.location, ns.length)
                super.insertNewline(sender)
                let caretPara = (string as NSString).paragraphRange(
                    for: NSRange(location: selectedRange().location, length: 0)
                )
                let span = NSRange(
                    location: originLocation,
                    length: max(0, caretPara.upperBound - originLocation)
                )
                reconcileMultilineMath(around: span)
                refreshRenderedBlocks()
                return
            }
        }

        let originLocation = min(para.location, ns.length)
        super.insertNewline(sender)
        let caretPara = (string as NSString).paragraphRange(
            for: NSRange(location: selectedRange().location, length: 0)
        )
        applyBlock(.math, mathDelim: "mid", to: caretPara)
        let span = NSRange(
            location: originLocation,
            length: max(0, caretPara.upperBound - originLocation)
        )
        reconcileMultilineMath(around: span)
        refreshRenderedBlocks()
    }

    /// Removes the trailing empty `mid` line immediately before a standalone `$$` closing line
    /// and places the caret on a fresh `.p` paragraph below `$$` in one atomic undoable edit.
    private func exitTrailingEmptyMidLineBeforeClose(emptyMidPara: NSRange, closePara: NSRange) {
        let combinedRange = NSRange(
            location: emptyMidPara.location,
            length: closePara.upperBound - emptyMidPara.location
        )
        let closeContent = paragraphContent(closePara)
        let closeHasTrailingNewline = closePara.length > (closeContent as NSString).length

        let lineClose = closeContent + "\n"
        let built = NSMutableAttributedString()
        built.append(NSAttributedString(string: lineClose, attributes: mathLineAttributes(delim: "close")))
        if closeHasTrailingNewline {
            built.append(NSAttributedString(string: "\n", attributes: proseLineAttributes()))
        }

        let newCaret = NSRange(location: combinedRange.location + (lineClose as NSString).length, length: 0)
        replaceMathRangeAtomically(
            combinedRange,
            with: built,
            caretAfter: newCaret,
            forceProseAtEmptyTail: !closeHasTrailingNewline
        )
    }

    /// Closes an unclosed multiline `.math` group at its trailing empty `mid` line by inserting
    /// `$$` (`close`) and placing the caret on a new `.p` line below it.
    private func exitUnclosedEmptyMidLine(emptyMidPara: NSRange) {
        let hasTrailingNewline = emptyMidPara.length > 0
        let lineClose = "$$\n"
        let built = NSMutableAttributedString()
        built.append(NSAttributedString(string: lineClose, attributes: mathLineAttributes(delim: "close")))
        if hasTrailingNewline {
            built.append(NSAttributedString(string: "\n", attributes: proseLineAttributes()))
        }

        let newCaret = NSRange(location: emptyMidPara.location + (lineClose as NSString).length, length: 0)
        replaceMathRangeAtomically(
            emptyMidPara,
            with: built,
            caretAfter: newCaret,
            forceProseAtEmptyTail: !hasTrailingNewline
        )
    }

    /// Cleanly exits the active `.math` block (multiline group or standalone single-line) to a new `.p`
    /// paragraph immediately below it (`⌘Enter`).
    func exitMathBlockToParagraph() {
        guard !isSourceMode, !hasMarkedText(), let storage = textStorage else { return }
        let ns = storage.string as NSString
        let sel = selectedRange()
        let para = ns.paragraphRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
        guard blockInfo(in: para).block == .math else { return }

        guard let delim = mathDelim(in: para) else {
            // Standalone single-line `.math` (`delim == nil`): jump to end of line and create `.p`.
            let contentLen = (paragraphContent(para) as NSString).length
            setSelectedRange(NSRange(location: para.location + contentLen, length: 0))
            insertNewline(nil)
            return
        }

        // Locate the last paragraph of this multiline `.math` group.
        var lastPara = para
        if lastPara.length == 0, lastPara.location > 0 {
            let prev = ns.paragraphRange(for: NSRange(location: lastPara.location - 1, length: 0))
            if storageBlockInfo(in: prev).block == .math {
                lastPara = prev
            }
        }
        if storageMathDelim(in: lastPara) != "close" {
            while lastPara.upperBound < ns.length {
                let next = ns.paragraphRange(for: NSRange(location: lastPara.upperBound, length: 0))
                guard storageBlockInfo(in: next).block == .math else { break }
                let nextDelim = storageMathDelim(in: next)
                if nextDelim == "open" || nextDelim == nil { break }
                lastPara = next
                if nextDelim == "close" { break }
            }
        }

        let lastContent = paragraphContent(lastPara)
        let lastDelim = storageMathDelim(in: lastPara) ?? delim
        let isClosed = lastDelim == "close" && Self.isMultilineMathCloserLine(lastContent)
        let hasTrailingNewline = lastPara.length > (lastContent as NSString).length

        let built = NSMutableAttributedString()
        let newCaretOffset: Int
        if isClosed {
            let lineClose = lastContent + "\n"
            built.append(NSAttributedString(string: lineClose, attributes: mathLineAttributes(delim: "close")))
            if hasTrailingNewline {
                built.append(NSAttributedString(string: "\n", attributes: proseLineAttributes()))
            }
            newCaretOffset = (lineClose as NSString).length
        } else {
            let lineLast = lastContent + "\n"
            let lineClose = "$$\n"
            built.append(NSAttributedString(string: lineLast, attributes: mathLineAttributes(delim: lastDelim)))
            built.append(NSAttributedString(string: lineClose, attributes: mathLineAttributes(delim: "close")))
            if hasTrailingNewline {
                built.append(NSAttributedString(string: "\n", attributes: proseLineAttributes()))
            }
            newCaretOffset = (lineLast as NSString).length + (lineClose as NSString).length
        }

        let newCaret = NSRange(location: lastPara.location + newCaretOffset, length: 0)
        breakUndoCoalescing()
        if replaceMathRangeAtomically(
            lastPara,
            with: built,
            caretAfter: newCaret,
            forceProseAtEmptyTail: !hasTrailingNewline
        ) {
            breakUndoCoalescing()
        }
    }

    /// Incremental O(local) multiline `.math` delimiter reconciliation after live typing/deletion.
    /// Returns in O(1) for ordinary prose keystrokes untouched by math blocks or `$$` delimiters.
    func reconcileMultilineMathAfterTyping(bodyInsertion: NSRange?) {
        guard !isSourceMode, !hasMarkedText(), let storage = textStorage, storage.length > 0 else {
            return
        }
        let ns = storage.string as NSString
        let sel = selectedRange()
        let anchor = min(sel.location, max(0, ns.length - 1))
        let para = ns.paragraphRange(for: NSRange(location: anchor, length: 0))
        let info = storageBlockInfo(in: para)

        // O(1) plain-prose gate: when the edited paragraph is plain `.p`, the document has no
        // math/image markers, and the user did not just type `$`, skip 3-paragraph attribute scans
        // and paragraph String copies completely.
        let typedDollar = sel.location > 0 && sel.location <= ns.length
            && ns.character(at: sel.location - 1) == 0x24
        if info.block == .p && !mediaState.mayHaveMarkers && !typedDollar {
            return
        }

        let delim = storageMathDelim(in: para)

        // A pure insertion into a known body cannot change a neighbor's role if
        // the paragraph stayed intact and no closing delimiter was introduced.
        // Splits, merges, replacements and mixed attributes still need full repair.
        if bodyInsertion == para, info.block == .math, delim == "mid", !typedDollar,
           !Self.isMultilineMathCloserLine(paragraphContent(para)),
           paragraphHasUniformMathMetadata(in: para, block: .math, delim: "mid") {
            inputTraceRecorder?.mathWork.repairRecords += 1
            return
        }

        // Muscle-memory closing: typing `$$` on a `mid` line immediately before an auto-closed
        // standalone `$$` closing line absorbs the duplicate closing line cleanly.
        if sel.length == 0,
           info.block == .math,
           delim == "mid",
           paragraphContent(para).trimmingCharacters(in: .whitespaces) == "$$",
           para.upperBound < ns.length {
            let nextPara = ns.paragraphRange(for: NSRange(location: para.upperBound, length: 0))
            if storageBlockInfo(in: nextPara).block == .math,
               storageMathDelim(in: nextPara) == "close",
               paragraphContent(nextPara).trimmingCharacters(in: .whitespaces) == "$$" {
                let nextEndsWithNewline = nextPara.length > 0
                    && ns.character(at: nextPara.upperBound - 1) == 0x0A
                let deleteRange: NSRange
                if nextEndsWithNewline {
                    deleteRange = nextPara
                } else {
                    let start = max(para.location, para.upperBound - 1)
                    deleteRange = NSRange(location: start, length: nextPara.upperBound - start)
                }
                isTransforming = true
                if shouldChangeText(in: deleteRange, replacementString: "") {
                    storage.deleteCharacters(in: deleteRange)
                    didChangeText()
                }
                isTransforming = false
                let updatedNS = storage.string as NSString
                let clamped = min(para.location, max(0, updatedNS.length - 1))
                reconcileMultilineMath(around: NSRange(location: clamped, length: 0))
                return
            }
        }

        // Fast O(1) gate: check only the active paragraph and its immediate neighbors.
        let paraInMath = info.block == .math || paragraphHasAnyMathDelim(in: para)
        var neighborInMath = false
        if !paraInMath {
            if para.location > 0 {
                let prev = ns.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
                if storageBlockInfo(in: prev).block == .math || paragraphHasAnyMathDelim(in: prev) {
                    neighborInMath = true
                }
            }
            if !neighborInMath, para.upperBound < ns.length {
                let next = ns.paragraphRange(for: NSRange(location: para.upperBound, length: 0))
                if storageBlockInfo(in: next).block == .math || paragraphHasAnyMathDelim(in: next) {
                    neighborInMath = true
                }
            }
        }

        if paraInMath || neighborInMath {
            reconcileMultilineMath(around: para)
            return
        }

        // Plain `.p` line where user just finished typing `$$` (re-pairing a dissolved block).
        guard info.block == .p else { return }
        guard ns.range(of: "$$", options: .literal, range: para).location != NSNotFound else { return }
        tryPairPlainMultilineMath(around: para)
    }

    /// Bounded local scan (at most 64 paragraphs) to re-pair plain `.p` lines when the user
    /// restores an opening or closing `$$` delimiter.
    private func tryPairPlainMultilineMath(around para: NSRange) {
        guard let storage = textStorage else { return }
        let ns = storage.string as NSString
        let content = paragraphContent(para)
        let maxScan = 64

        if Self.isMultilineMathOpenerLine(content) {
            var cursor = para.upperBound
            var steps = 0
            while cursor < ns.length, steps < maxScan {
                let next = ns.paragraphRange(for: NSRange(location: cursor, length: 0))
                let nextBlock = storageBlockInfo(in: next).block
                guard nextBlock == .p else { break }
                if Self.isMultilineMathCloserLine(paragraphContent(next)) {
                    let span = NSRange(location: para.location, length: next.upperBound - para.location)
                    reconcileMultilineMath(around: span, allowPromotingPlainPairs: true)
                    return
                }
                cursor = next.upperBound
                steps += 1
            }
        }

        if Self.isMultilineMathCloserLine(content) {
            var cursor = para.location
            var steps = 0
            while cursor > 0, steps < maxScan {
                let prev = ns.paragraphRange(for: NSRange(location: cursor - 1, length: 0))
                let prevBlock = storageBlockInfo(in: prev).block
                guard prevBlock == .p else { break }
                let prevContent = paragraphContent(prev)
                if Self.isMultilineMathOpenerLine(prevContent) {
                    let span = NSRange(location: prev.location, length: para.upperBound - prev.location)
                    reconcileMultilineMath(around: span, allowPromotingPlainPairs: true)
                    return
                }
                if Self.isMultilineMathCloserLine(prevContent) { break }
                cursor = prev.location
                steps += 1
            }
        }
    }

    /// Reconciles `.purloryBlock` and `.purloryMathDelim` (`open` / `mid` / `close` / `nil`)
    /// locally across the contiguous math region surrounding `range`.
    /// Never performs a full-document scan and never emits orphaned delimiters or `$$$$$$`.
    func reconcileMultilineMath(around range: NSRange, allowPromotingPlainPairs: Bool = false) {
        guard !isSourceMode, let storage = textStorage, storage.length > 0 else { return }
        let ns = storage.string as NSString
        let startAnchor = min(max(0, range.location), ns.length - 1)
        let endAnchor = min(max(startAnchor, range.length > 0 ? range.upperBound - 1 : startAnchor), ns.length - 1)

        var firstPara = ns.paragraphRange(for: NSRange(location: startAnchor, length: 0))
        var lastPara = ns.paragraphRange(for: NSRange(location: endAnchor, length: 0))

        let recorder = inputTraceRecorder
        func belongsToMathRegion(_ para: NSRange) -> Bool {
            recorder?.mathWork.repairRecords += 1
            return storageBlockInfo(in: para).block == .math || paragraphHasAnyMathDelim(in: para)
        }

        // Expand upward across contiguous `.math` / math-delim paragraphs (including one adjacent
        // `.math` paragraph above if the anchor itself dissolved or merged).
        while firstPara.location > 0 {
            let prev = ns.paragraphRange(for: NSRange(location: firstPara.location - 1, length: 0))
            guard prev.location < firstPara.location, belongsToMathRegion(prev) else { break }
            firstPara = prev
        }
        // Expand downward across contiguous `.math` / math-delim paragraphs.
        while lastPara.upperBound < ns.length {
            let next = ns.paragraphRange(for: NSRange(location: lastPara.upperBound, length: 0))
            guard next.location >= lastPara.upperBound, next.location < ns.length, belongsToMathRegion(next) else {
                break
            }
            lastPara = next
        }

        // Collect all paragraphs in the local contiguous region.
        var paras: [NSRange] = []
        var loc = firstPara.location
        while loc < lastPara.upperBound {
            let p = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            guard p.upperBound > loc else { break }
            paras.append(p)
            loc = p.upperBound
        }
        guard !paras.isEmpty else { return }
        recorder?.mathWork.repairRecords += paras.count

        struct Target {
            let para: NSRange
            let block: PurloryBlock
            let delim: String?
        }

        var changes: [Target] = []
        var inGroup = false

        for idx in paras.indices {
            let p = paras[idx]
            let info = storageBlockInfo(in: p)
            let existingDelim = storageMathDelim(in: p)
            let hasAnyDelim = paragraphHasAnyMathDelim(in: p)
            let content = paragraphContent(p)

            let targetBlock: PurloryBlock
            let targetDelim: String?

            if !inGroup {
                if info.block == .code {
                    targetBlock = info.block
                    targetDelim = nil
                } else if info.block == .math, existingDelim == nil, !hasAnyDelim {
                    // Standalone single-line display math (`$$x^2$$`) — leave untouched.
                    targetBlock = .math
                    targetDelim = nil
                } else if Self.isMultilineMathOpenerLine(content) {
                    if info.block == .math, existingDelim == "open" {
                        targetBlock = .math
                        targetDelim = "open"
                        inGroup = true
                    } else if info.block == .math, existingDelim == "close" {
                        // Orphaned closing `$$` after opener deletion — dissolve to `.p`.
                        targetBlock = .p
                        targetDelim = nil
                    } else if allowPromotingPlainPairs, info.block == .p {
                        var hasCloserAhead = false
                        var j = idx + 1
                        while j < paras.count {
                            recorder?.mathWork.repairRecords += 1
                            let cand = paras[j]
                            let candBlock = storageBlockInfo(in: cand).block
                            let candDelim = storageMathDelim(in: cand)
                            if candBlock == .code ||
                                (candBlock == .math && candDelim == nil && !paragraphHasAnyMathDelim(in: cand)) {
                                break
                            }
                            if Self.isMultilineMathCloserLine(paragraphContent(cand)) {
                                hasCloserAhead = true
                                break
                            }
                            j += 1
                        }
                        if hasCloserAhead {
                            targetBlock = .math
                            targetDelim = "open"
                            inGroup = true
                        } else {
                            targetBlock = .p
                            targetDelim = nil
                        }
                    } else if info.block == .math || hasAnyDelim {
                        targetBlock = .p
                        targetDelim = nil
                    } else {
                        targetBlock = info.block
                        targetDelim = nil
                    }
                } else if info.block == .math || hasAnyDelim {
                    // Former multiline math member with no active opener — dissolve cleanly to `.p`.
                    targetBlock = .p
                    targetDelim = nil
                } else {
                    targetBlock = info.block
                    targetDelim = nil
                }
            } else {
                if info.block == .code {
                    inGroup = false
                    targetBlock = info.block
                    targetDelim = nil
                } else if info.block == .math, existingDelim == nil, !hasAnyDelim {
                    // Do not swallow an adjacent standalone single-line `.math` block.
                    inGroup = false
                    targetBlock = .math
                    targetDelim = nil
                } else if Self.isMultilineMathCloserLine(content) {
                    targetBlock = .math
                    targetDelim = "close"
                    inGroup = false
                } else {
                    targetBlock = .math
                    targetDelim = "mid"
                }
            }

            let needsUpdate: Bool = if targetBlock != info.block || targetDelim != existingDelim {
                true
            } else if targetDelim == nil, hasAnyDelim {
                true
            } else if targetBlock == .math, let targetDelim,
                      !paragraphHasUniformMathMetadata(in: p, block: .math, delim: targetDelim) {
                true
            } else {
                false
            }

            if needsUpdate {
                changes.append(Target(para: p, block: targetBlock, delim: targetDelim))
            }
        }

        guard !changes.isEmpty else { return }

        let hasInlineMathToExpand = changes.contains { change in
            change.block == .math && expandedInlineMathText(in: change.para) != nil
        }

        if hasInlineMathToExpand {
            for change in changes.reversed() {
                applyBlock(
                    change.block,
                    mathDelim: change.delim,
                    clearMathDelim: change.delim == nil,
                    to: change.para,
                    registerUndo: true,
                    invalidateCache: false,
                    notifyOverlays: false
                )
            }
            syncTypingAttributes()
            needsDisplay = true
            scheduleEditingOverlayRefresh()
            return
        }

        guard let firstChange = changes.first, let lastChange = changes.last else { return }
        let span = NSRange(
            location: firstChange.para.location,
            length: lastChange.para.upperBound - firstChange.para.location
        )
        let wasTransforming = isTransforming
        isTransforming = true
        let allowed = shouldChangeText(in: span, replacementString: nil)
        if allowed {
            storage.beginEditing()
            for change in changes {
                applyBlock(
                    change.block,
                    mathDelim: change.delim,
                    clearMathDelim: change.delim == nil,
                    to: change.para,
                    registerUndo: false,
                    invalidateCache: false,
                    notifyOverlays: false
                )
            }
            storage.endEditing()
            didChangeText()
        }
        isTransforming = wasTransforming
        guard allowed else { return }
        syncTypingAttributes()
        needsDisplay = true
        scheduleEditingOverlayRefresh()
    }

    func widthOfSelectedImage() -> Int {
        guard let loc = mediaState.selectedImageLocation else { return 100 }
        let ns = string as NSString
        let para = ns.paragraphRange(for: NSRange(location: min(loc, ns.length), length: 0))
        return Self.imageAttrs(
            from: paragraphContent(para).trimmingCharacters(in: .whitespaces),
            definitions: currentImageDefinitions()
        )?.width ?? 100
    }

    /// Moves an image paragraph up (`offset < 0`) or down (`offset > 0`) as an atomic undoable swap.
    func moveImageParagraph(_ para: NSRange, offset: Int) {
        moveBlockParagraph(para, offset: offset, undoName: "이미지 이동", reselectImage: true)
    }

    /// Moves a math paragraph (or multi-line math group) up or down without corrupting image selection.
    func moveMathParagraph(_ para: NSRange, offset: Int) {
        moveBlockParagraph(para, offset: offset, undoName: "수식 이동", reselectImage: false)
    }

    func moveBlockParagraph(_ para: NSRange, offset: Int, undoName: String, reselectImage: Bool = false) {
        guard let storage = textStorage else { return }
        let ns = string as NSString
        guard ns.length > 0, para.location <= ns.length else { return }
        var moving = ns.paragraphRange(for: NSRange(location: min(para.location, ns.length), length: 0))
        if !reselectImage, blockInfo(in: moving).block == .math, let group = mathGroup(containing: moving.location) {
            moving = group
        }
        let neighbor: NSRange
        if offset < 0 {
            guard moving.location > 0 else { return }
            neighbor = ns.paragraphRange(for: NSRange(location: moving.location - 1, length: 0))
        } else {
            guard moving.upperBound < ns.length else { return }
            neighbor = ns.paragraphRange(for: NSRange(location: moving.upperBound, length: 0))
        }
        guard neighbor != moving else { return }
        let unitA = offset < 0 ? neighbor : moving
        let unitB = offset < 0 ? moving : neighbor
        let combinedRange = NSRange(location: unitA.location, length: unitA.length + unitB.length)

        let attrA = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: unitA))
        let attrB = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: unitB))
        if attrA.string.hasSuffix("\n") && !attrB.string.hasSuffix("\n") {
            let aNLAttrs = attrA.attributes(at: attrA.length - 1, effectiveRange: nil)
            let bNLAttrs = attrB.length > 0
                ? attrB.attributes(at: attrB.length - 1, effectiveRange: nil)
                : aNLAttrs
            attrA.deleteCharacters(in: NSRange(location: attrA.length - 1, length: 1))
            attrB.append(NSAttributedString(string: "\n", attributes: bNLAttrs))
        }

        let swapped = NSMutableAttributedString()
        swapped.append(attrB)
        swapped.append(attrA)

        let newParaStart = offset < 0 ? unitA.location : (unitA.location + attrB.length)
        let currentCaretOffset = max(0, selectedRange().location - moving.location)
        let movedAttr = offset < 0 ? attrB : attrA
        let movedContentLen = movedAttr.string.hasSuffix("\n") ? max(0, movedAttr.length - 1) : movedAttr.length
        let selectionAfter = reselectImage
            ? NSRange(location: newParaStart, length: 0)
            : NSRange(location: newParaStart + min(currentCaretOffset, movedContentLen), length: 0)

        breakUndoCoalescing()
        applyAttributedParagraphSwap(
            in: combinedRange,
            with: swapped,
            selectionAfter: selectionAfter,
            actionName: undoName,
            reselectImageLocation: reselectImage ? newParaStart : nil
        )
    }

    // MARK: 체크박스 클릭

    override func mouseDown(with event: NSEvent) {
        if workspaceInteraction?.mouseDown(event) == true { return }
        if let hint = ghostAcceptHint, window?.firstResponder === self, isEditable,
           !hasMarkedText(), !(ghostText ?? "").isEmpty, selectedRange() == hint.caret,
           hint.frame.contains(convert(event.locationInWindow, from: nil)),
           delegate?.textView?(self, doCommandBy: #selector(insertTab(_:))) == true {
            ghostAcceptHint = nil
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if activateSavedPlot(at: point) { return }
        // 인라인 수식 원자 더블클릭 — 소스(`$latex$`)로 펼쳐 편집한다 (이슈 #20).
        if event.clickCount == 2, revealInlineMathSource(at: point) { return }
        if let layoutManager, let textContainer {
            let containerPoint = NSPoint(
                x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y
            )
            let index = layoutManager.characterIndex(
                for: containerPoint, in: textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )
            let ns = string as NSString
            if ns.length > 0, index <= ns.length {
                let para = ns.paragraphRange(
                    for: NSRange(location: min(index, ns.length), length: 0)
                )
                let info = blockInfo(in: para)
                // ⌘+클릭: 인라인 마크다운 링크(`[텍스트](URL)`) 열기.
                if event.modifierFlags.contains(.command),
                   info.block.supportsInlineFormatting,
                   openInlineMarkdownLink(at: index, inParagraph: para) {
                    return
                }
                // 체크박스 히트 존: 문단 들여쓰기(32px + indentOffset) 안쪽.
                let checkboxZone = 28 + CGFloat(info.indent) * 24
                if info.block == .todo, containerPoint.x < checkboxZone {
                    applyBlock(.todo, checked: !info.checked, indent: info.indent, to: para)
                    return
                }
                // 렌더된 이미지 클릭 — 항상 객체 선택(소스는 절대 노출하지 않는다).
                let isRendered = mediaState.imageRenders.contains { $0.range.location == para.location }
                if info.block == .image, isRendered {
                    selectImageObject(at: para)
                    return
                }
                // 렌더된 수식 박스 클릭 — 끌면 블록 이동, 그 자리에서 떼면
                // 기존처럼 소스 편집 모드 (요구 6).
                if info.block == .math,
                   let mathBox = mathDrawnRect(forParagraphAt: para.location)?
                   .insetBy(dx: -Self.mathBoxMargin, dy: -Self.mathBoxMargin),
                   mathBox.contains(point) {
                    clearImageSelection()
                    trackMathDrag(from: event, paragraph: para)
                    return
                }
            }
        }
        // 이미지가 아닌 곳을 누르면 객체 선택을 해제한다.
        clearImageSelection()
        let previous = trackingTextSelection
        trackingTextSelection = true
        defer { trackingTextSelection = previous }
        super.mouseDown(with: event)
    }

    /// 문단 내 `characterIndex`가 `[텍스트](URL)` 링크 안에 있으면 URL을 브라우저로 연다.
    func openInlineMarkdownLink(at characterIndex: Int, inParagraph para: NSRange) -> Bool {
        let text = paragraphContent(para)
        let localOffset = characterIndex - para.location
        guard localOffset >= 0, localOffset <= (text as NSString).length else { return false }
        for link in inlineLinks(in: para, content: text) where !link.image {
            guard NSLocationInRange(localOffset, link.source) else { continue }
            let rawSpan = (text as NSString).substring(with: link.source)
            guard let openParen = rawSpan.range(of: "](") else { continue }
            var dest = String(rawSpan[openParen.upperBound...].dropLast())
                .trimmingCharacters(in: .whitespaces)
            if let spaceIdx = dest.firstIndex(where: { $0 == " " || $0 == "\t" }) {
                dest = String(dest[..<spaceIdx])
            }
            if dest.hasPrefix("<"), dest.hasSuffix(">"), dest.count >= 2 {
                dest = String(dest.dropFirst().dropLast())
            }
            if let url = URL(string: dest), url.scheme != nil {
                NSWorkspace.shared.open(url)
                return true
            }
        }
        return false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let layoutManager, let textContainer {
            let containerPoint = NSPoint(
                x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y
            )
            let index = layoutManager.characterIndex(
                for: containerPoint, in: textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )
            let ns = string as NSString
            if ns.length > 0 {
                let para = ns.paragraphRange(
                    for: NSRange(location: min(index, ns.length), length: 0)
                )
                if blockInfo(in: para).block == .math,
                   let latex = mathSource(at: para.location), !latex.isEmpty {
                    mediaState.mathActionLocation = para.location
                    let menu = NSMenu(title: "수식")
                    menu.addItem(withTitle: "LaTeX 복사", action: #selector(copyMathLatex(_:)), keyEquivalent: "")
                    menu.addItem(withTitle: "이미지 복사", action: #selector(copyMathImage(_:)), keyEquivalent: "")
                    menu.addItem(withTitle: "PDF로 복사", action: #selector(copyMathPDF(_:)), keyEquivalent: "")
                    menu.addItem(.separator())
                    if let base = super.menu(for: event) {
                        for item in base.items {
                            if let copy = item.copy() as? NSMenuItem { menu.addItem(copy) }
                        }
                    }
                    return menu
                }
            }
        }
        return super.menu(for: event)
    }

    func commitDeferredTextContainerWidth() {
        guard let container = textContainer, frame.width > 0 else { return }
        let savedOrigin = enclosingScrollView?.contentView.bounds.origin
        let inset = resolvedHorizontalInset(forWidth: frame.width, container: container)
        let targetContainerWidth = max(0, frame.width - inset * 2)
        let widthChanged = abs(container.size.width - targetContainerWidth) > 0.5
        container.widthTracksTextView = false
        if abs(textContainerInset.width - inset) > 0.5 {
            textContainerInset = NSSize(width: inset, height: textContainerInset.height)
        }
        if widthChanged {
            container.size = NSSize(width: targetContainerWidth, height: container.size.height)
        }
        container.widthTracksTextView = true
        if let scroll = enclosingScrollView as? WritingScrollView,
           !scroll.workspaceTypewriter,
           let savedOrigin {
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin = savedOrigin
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        }
        workspaceInteraction?.layoutDidChange()
        if widthChanged, !mediaState.mathRenders.isEmpty || !mediaState.imageRenders.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.refreshRenderedBlocks() }
        }
    }

    private func resolvedHorizontalInset(forWidth width: CGFloat, container: NSTextContainer) -> CGFloat {
        if editorialWorkspaceStyle {
            let margin = EditorMetrics.workspaceSideInset(forWidth: width, windowWidth: window?.frame.width ?? 640)
            // The single manuscript measures the ink column. Stacked scenes
            // share the container width used by their incremental height cache.
            return proseLayout == .manuscript ? max(0, margin - container.lineFragmentPadding) : margin
        }
        return EditorMetrics.sideInset(forWidth: width)
    }

    /// 폭이 바뀌면 수식·이미지 축소 배율이 달라진다 — 줄 높이를 다시 맞춘다.
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(frame.width - newSize.width) > 0.5
        if widthChanged, let container = textContainer, container.widthTracksTextView {
            let inset = resolvedHorizontalInset(forWidth: newSize.width, container: container)
            if isLiveReflowAnimating, container.size.width > 0 {
                // Stitch DESIGN.md §6: never interpolate line width across intermediate animation frames.
                // Keep laid-out container width fixed and recenter inset smoothly at 120Hz.
                let centeredInset = max(inset, (newSize.width - container.size.width) * 0.5)
                container.widthTracksTextView = false
                if abs(textContainerInset.width - centeredInset) > 0.5 {
                    textContainerInset = NSSize(width: centeredInset, height: textContainerInset.height)
                }
                super.setFrameSize(newSize)
                container.widthTracksTextView = true
                workspaceInteraction?.layoutDidChange()
                return
            }
            let targetContainerWidth = max(0, newSize.width - inset * 2)
            container.widthTracksTextView = false
            if abs(textContainerInset.width - inset) > 0.5 {
                textContainerInset = NSSize(width: inset, height: textContainerInset.height)
            }
            super.setFrameSize(newSize)
            if abs(container.size.width - targetContainerWidth) > 0.5 {
                container.size = NSSize(width: targetContainerWidth, height: container.size.height)
            }
            container.widthTracksTextView = true
        } else {
            super.setFrameSize(newSize)
        }
        workspaceInteraction?.layoutDidChange()
        guard widthChanged else { return }
        // 폭이 바뀌면 수식·이미지 축소 배율이 달라진다 — 줄 높이를 다시 맞춘다.
        if !mediaState.mathRenders.isEmpty || !mediaState.imageRenders.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.refreshRenderedBlocks() }
        }
    }

    func currentSelectionState() -> SelectionStyleState {
        var state = SelectionStyleState()
        guard let storage = textStorage else { return state }
        let sel = selectedRange()
        let ns = string as NSString
        let para = ns.paragraphRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
        state.block = blockInfo(in: para).block
        let attrs = sel.location < storage.length
            ? storage.attributes(at: sel.location, effectiveRange: nil) : typingAttributes
        state.bold = attrs[.purloryBold] as? Bool == true
        state.italic = attrs[.purloryItalic] as? Bool == true
        state.strikethrough = attrs[.purloryStrikethrough] as? Bool == true
        state.highlight = attrs[.purloryHighlight] as? Bool == true
        state.code = attrs[.purloryCode] as? Bool == true
        return state
    }

    /// 툴바 액션 실행 — 끝나면 포커스를 에디터로 되돌리고 하이라이트를 갱신한다.
    func perform(_ action: SelectionToolbarAction) {
        switch action {
        case .toggleBold: toggleInlineStyle(.purloryBold)
        case .toggleItalic: toggleInlineStyle(.purloryItalic)
        case .toggleStrikethrough: toggleInlineStyle(.purloryStrikethrough)
        case .toggleCode: toggleInlineStyle(.purloryCode)
        case .insertLink: insertMarkdownLinkAtSelection()
        case .block(let block): convertSelectionBlock(to: block)
        }
        overlayState.workspaceSelectionPanel?.makeFirstResponder(nil)
        if let window, !window.isKeyWindow { window.makeKey() }
        window?.makeFirstResponder(self)
        presentSelectionToolbar()
    }

    /// 선택 범위를 `[선택](https://)` 마크다운 링크로 감싸고 URL 자리를 선택한다.
    public func insertMarkdownLinkAtSelection() {
        let pasteboardURL: String? = {
            guard let raw = NSPasteboard.general.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                raw.hasPrefix("https://") || raw.hasPrefix("http://"),
                !raw.contains(where: { $0.isWhitespace })
            else { return nil }
            return raw
        }()
        _ = wrapSelectionAsMarkdownLink(urlPart: pasteboardURL ?? "https://", selectURL: true)
    }

    /// Wraps the current single-paragraph selection in `[label](urlPart)` while preserving
    /// existing inline formatting inside the label and expanding any inline math atoms to `$latex$`.
    @discardableResult
    func wrapSelectionAsMarkdownLink(urlPart: String, selectURL: Bool) -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return false }
        let sel = selectedRange()
        let ns = storage.string as NSString
        let rawSelected = sel.length > 0 ? ns.substring(with: sel) : ""
        guard !rawSelected.contains("\n") else { return false }

        let para = ns.paragraphRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
        let info = blockInfo(in: para)
        var baseAttrs = styleAttributes(for: info.block, checked: info.checked, indent: info.indent)
        baseAttrs[.purloryBlock] = info.block.rawValue
        if info.checked { baseAttrs[.purloryChecked] = true }
        if let marker = info.marker { baseAttrs[.purloryMarker] = marker }
        if info.indent > 0 { baseAttrs[.purloryIndent] = info.indent }
        if info.block == .code, let codeLang = info.codeLang, !codeLang.isEmpty {
            baseAttrs[.purloryCodeLang] = codeLang
        }
        if info.block == .math, para.length > 0, para.location < storage.length,
           let mathDelim = storage.attribute(.purloryMathDelim, at: para.location, effectiveRange: nil) as? String,
           !mathDelim.isEmpty {
            baseAttrs[.purloryMathDelim] = mathDelim
        }
        if let align = alignValue(at: para) {
            baseAttrs[.purloryAlign] = align
        }

        let label = sel.length > 0
            ? (expandedInlineMathText(in: sel)?.text ?? rawSelected)
            : "링크"
        let replacement = "[\(label)](\(urlPart))"
        guard shouldChangeText(in: sel, replacementString: replacement) else { return false }

        isTransforming = true
        let insertedRange: NSRange
        let urlStart: Int
        let urlLen = (urlPart as NSString).length
        storage.beginEditing()
        if sel.length == 0 {
            storage.replaceCharacters(in: sel, with: replacement)
            insertedRange = NSRange(location: sel.location, length: (replacement as NSString).length)
            storage.setAttributes(baseAttrs, range: insertedRange)
            urlStart = sel.location + 1 + (label as NSString).length + 2
        } else {
            let suffix = "](\(urlPart))"
            storage.insert(NSAttributedString(string: suffix, attributes: baseAttrs), at: sel.upperBound)
            let mathDelta = expandInlineMathAtomsInPlace(in: sel)
            storage.insert(NSAttributedString(string: "[", attributes: baseAttrs), at: sel.location)
            let expandedLen = sel.length + mathDelta
            insertedRange = NSRange(location: sel.location, length: 1 + expandedLen + (suffix as NSString).length)
            urlStart = sel.location + 1 + expandedLen + 2
        }
        redecorateParagraphs(in: insertedRange)
        storage.endEditing()
        isTransforming = false
        didChangeText()

        if selectURL {
            setSelectedRange(NSRange(location: urlStart, length: urlLen))
        } else {
            setSelectedRange(NSRange(location: insertedRange.upperBound, length: 0))
        }
        return true
    }

    /// 선택 범위의 인라인 속성 토글 — 전체가 켜져 있으면 끄고, 아니면 켠다.
    func toggleInlineStyle(_ key: NSAttributedString.Key) {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
        let sel = selectedRange()
        guard sel.length > 0 else { return }
        var allOn = true
        storage.enumerateAttribute(key, in: sel, options: []) { value, _, stop in
            if (value as? Bool) != true {
                allOn = false
                stop.pointee = true
            }
        }
        let expandedMath = (!allOn && key == .purloryCode) ? expandedInlineMathText(in: sel) : nil
        guard shouldChangeText(in: sel, replacementString: expandedMath?.text) else { return }
        isTransforming = true
        var targetRange = sel
        if allOn {
            storage.removeAttribute(key, range: sel)
        } else if key == .purloryCode, expandedMath != nil {
            storage.beginEditing()
            let delta = expandInlineMathAtomsInPlace(in: sel)
            targetRange = NSRange(location: sel.location, length: sel.length + delta)
            storage.addAttribute(key, value: true, range: targetRange)
            // 인라인 코드는 배타 — 굵게·기울임·취소선·하이라이트·색과 겹치지 않는다.
            storage.removeAttribute(.purloryBold, range: targetRange)
            storage.removeAttribute(.purloryItalic, range: targetRange)
            storage.removeAttribute(.purloryStrikethrough, range: targetRange)
            storage.removeAttribute(.purloryHighlight, range: targetRange)
            storage.removeAttribute(.purloryColor, range: targetRange)
            storage.endEditing()
        } else {
            storage.addAttribute(key, value: true, range: sel)
            if key == .purloryCode {
                // 인라인 코드는 배타 — 굵게·기울임·취소선·하이라이트·색과 겹치지 않는다.
                storage.removeAttribute(.purloryBold, range: sel)
                storage.removeAttribute(.purloryItalic, range: sel)
                storage.removeAttribute(.purloryStrikethrough, range: sel)
                storage.removeAttribute(.purloryHighlight, range: sel)
                storage.removeAttribute(.purloryColor, range: sel)
            }
        }
        redecorateParagraphs(in: targetRange)
        if targetRange != sel {
            setSelectedRange(targetRange)
            registerSelectionUndo(restoring: sel, inverse: targetRange)
        }
        isTransforming = false
        didChangeText()
    }

    /// 선택이 걸친 문단들을 블록으로 전환 — 이미 그 블록이면 본문으로 토글.
    func convertSelectionBlock(to target: PurloryBlock) {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
        let sel = selectedRange()
        let initialNS = string as NSString
        let firstPara = initialNS.paragraphRange(
            for: NSRange(location: min(sel.location, initialNS.length), length: 0)
        )
        let resolved: PurloryBlock = blockInfo(in: firstPara).block == target ? .p : target
        let affectedRange: NSRange = sel.length == 0
            ? firstPara
            : initialNS.paragraphRange(for: sel)

        if affectedRange.length == 0 {
            let keepIndent = [.bullet, .number, .todo, .quote].contains(resolved)
                ? blockInfo(in: affectedRange).indent : 0
            applyBlock(resolved, indent: keepIndent, to: affectedRange)
            refreshRenderedBlocks()
            return
        }

        let keepInline = resolved.supportsInlineFormatting
        let expanded = keepInline ? nil : expandedInlineMathText(in: affectedRange)
        let newSelection: NSRange
        if let expanded {
            var newLoc = sel.location
            var newLen = sel.length
            for item in expanded.deltas {
                if sel.location > item.location {
                    newLoc += item.delta
                } else if sel.upperBound > item.location {
                    newLen += item.delta
                }
            }
            newSelection = NSRange(location: max(0, newLoc), length: max(0, newLen))
        } else {
            newSelection = sel
        }

        guard shouldChangeText(in: affectedRange, replacementString: expanded?.text) else {
            return
        }

        let wasTransforming = isTransforming
        isTransforming = true
        // Use incremental paragraph-splice serialization rather than full cache invalidation.
        serializationCache.notePendingEdit(tracked: false, removedNewlines: 0)
        storage.beginEditing()
        let totalDelta = expanded != nil ? expandInlineMathAtomsInPlace(in: affectedRange) : 0
        let targetRange = NSRange(location: affectedRange.location, length: affectedRange.length + totalDelta)
        var location = targetRange.location
        while location < targetRange.upperBound {
            let currentNS = storage.string as NSString
            let para = currentNS.paragraphRange(for: NSRange(location: location, length: 0))
            guard para.length > 0 else { break }
            let current = blockInfo(in: para)
            let keepIndent = [.bullet, .number, .todo, .quote].contains(resolved) ? current.indent : 0
            applyBlock(
                resolved, indent: keepIndent, to: para,
                registerUndo: false, invalidateCache: false, notifyOverlays: false
            )
            location = para.upperBound
        }
        storage.endEditing()

        let finalLength = (string as NSString).length
        let clampedLoc = min(max(0, newSelection.location), finalLength)
        let clampedLen = min(max(0, newSelection.length), finalLength - clampedLoc)
        let clampedSelection = NSRange(location: clampedLoc, length: clampedLen)
        setSelectedRange(clampedSelection)
        registerSelectionUndo(restoring: sel, inverse: clampedSelection)
        didChangeText()
        isTransforming = wasTransforming
        syncTypingAttributes()
        needsDisplay = true
        scheduleEditingOverlayRefresh()
        refreshRenderedBlocks()
    }

    private func registerSelectionUndo(restoring targetSelection: NSRange, inverse: NSRange) {
        registerSelectionStateUndo(
            restoring: [targetSelection],
            cleanCaret: nil,
            inverseSelections: [inverse],
            inverseCleanCaret: nil
        )
    }

    func registerSelectionStateUndo(
        restoring targetSelections: [NSRange],
        cleanCaret targetCleanCaret: Int?,
        inverseSelections: [NSRange],
        inverseCleanCaret: Int?,
        forceProseAtEmptyTail: Bool = false,
        inverseForceProseAtEmptyTail: Bool = false
    ) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { view in
            view.restoreSelectionStateWithUndo(
                to: targetSelections,
                cleanCaret: targetCleanCaret,
                inverseSelections: inverseSelections,
                inverseCleanCaret: inverseCleanCaret,
                forceProseAtEmptyTail: forceProseAtEmptyTail,
                inverseForceProseAtEmptyTail: inverseForceProseAtEmptyTail
            )
        }
    }

    private func restoreSelectionStateWithUndo(
        to selections: [NSRange],
        cleanCaret: Int?,
        inverseSelections: [NSRange],
        inverseCleanCaret: Int?,
        forceProseAtEmptyTail: Bool = false,
        inverseForceProseAtEmptyTail: Bool = false
    ) {
        registerSelectionStateUndo(
            restoring: inverseSelections,
            cleanCaret: inverseCleanCaret,
            inverseSelections: selections,
            inverseCleanCaret: cleanCaret,
            forceProseAtEmptyTail: inverseForceProseAtEmptyTail,
            inverseForceProseAtEmptyTail: forceProseAtEmptyTail
        )
        let isRedoing = undoManager?.isRedoing == true
        let generationAtInvocation = storageEditGeneration
        schedulePostUndoAction { [weak self] in
            guard let self else { return }
            if isRedoing, storageEditGeneration != generationAtInvocation {
                return
            }
            applyClampedSelections(selections)
            applyRestoredCleanTypingCaret(cleanCaret)
            if forceProseAtEmptyTail, isCaretOnEmptyTrailingParagraph {
                typingAttributes = proseLineAttributes()
                updateTailSnapshot()
            }
        }
    }

    func registerCleanTypingCaretUndo(restoring targetCleanCaret: Int?, inverse inverseCleanCaret: Int?) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { view in
            view.restoreCleanTypingCaretWithUndo(to: targetCleanCaret, inverse: inverseCleanCaret)
        }
    }

    private func restoreCleanTypingCaretWithUndo(to cleanCaret: Int?, inverse: Int?) {
        registerCleanTypingCaretUndo(restoring: inverse, inverse: cleanCaret)
        let isRedoing = undoManager?.isRedoing == true
        let generationAtInvocation = storageEditGeneration
        schedulePostUndoAction { [weak self] in
            guard let self else { return }
            if isRedoing, storageEditGeneration != generationAtInvocation {
                return
            }
            applyRestoredCleanTypingCaret(cleanCaret)
        }
    }

    private func applyRestoredCleanTypingCaret(_ cleanCaret: Int?) {
        if let cleanCaret {
            let sel = selectedRange()
            if sel.length == 0, sel.location == cleanCaret {
                resetTypingAttributesToParagraphStyle(at: cleanCaret)
                return
            }
        }
        cleanTypingCaretLocation = nil
        syncTypingAttributes()
    }

    private func schedulePostUndoAction(_ action: @escaping @MainActor () -> Void) {
        guard let undoManager else {
            action()
            return
        }
        pendingPostUndoActions.append(action)
        guard pendingPostUndoObserver == nil else { return }
        let notificationName: Notification.Name = undoManager.isRedoing
            ? .NSUndoManagerDidRedoChange
            : .NSUndoManagerDidUndoChange
        let observer = NotificationCenter.default.addObserver(
            forName: notificationName,
            object: undoManager,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingPostUndoObserver = nil
                let actions = self.pendingPostUndoActions
                self.pendingPostUndoActions.removeAll()
                for pending in actions {
                    pending()
                }
            }
        }
        pendingPostUndoObserver = PostUndoObserverToken(observer)
    }

    private func applyClampedSelections(_ selections: [NSRange]) {
        guard !selections.isEmpty else { return }
        let length = (string as NSString).length
        let clamped = selections.map { selection -> NSValue in
            let clampedLoc = min(max(0, selection.location), length)
            let clampedLen = min(max(0, selection.length), length - clampedLoc)
            return NSValue(range: NSRange(location: clampedLoc, length: clampedLen))
        }
        setSelectedRanges(clamped, affinity: selectionAffinity, stillSelecting: false)
    }

    /// 범위에 걸친 문단들을 다시 장식 (블록 기본 + 인라인 조립, undo 미등록).
    func redecorateParagraphs(in range: NSRange) {
        let ns = string as NSString
        var location = range.location
        repeat {
            let para = ns.paragraphRange(
                for: NSRange(location: min(location, ns.length), length: 0)
            )
            let info = blockInfo(in: para)
            applyBlock(
                info.block, checked: info.checked, marker: info.marker,
                indent: info.indent, codeLang: info.codeLang,
                to: para, registerUndo: false
            )
            location = para.upperBound
        } while location < range.upperBound
    }

    /// ⌘F 검색 · ⌘G 다음/이전 매치 · ⌘B/⌘I 서식 토글(선택 있을 때만).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        // 한글 입력기에선 charactersIgnoringModifiers가 자모("ㄹ")를 돌려줘 문자
        // 비교가 조용히 실패한다 — ⌘F를 눌러도 찾기 바가 안 뜨던 버그. 레이아웃
        // 무관한 물리 keyCode(F=3 · G=5)로 함께 판정한다.
        let code = event.keyCode
        if flags == [.command, .option], key == "g" || code == 5, isEditingMath,
           mediaState.graphSession.program != nil || mediaState.graphSession.diagnostic != nil {
            let graph = mediaState.graphSession
            graph.toggle()
            graph.focusControl()
            return true
        }
        // 서식·이미지 단축키는 메뉴 막대(PurloryCommands)로 옮겨 단일 소스로 관리한다 —
        // 여기선 문서 내 검색만 처리한다.
        if flags == .command {
            if key == "f" || code == 3 {
                performFind(.showFindInterface)
                return true
            }
            if key == "g" || code == 5 {
                performFind(.nextMatch)
                return true
            }
        } else if flags == [.command, .shift], key == "g" || code == 5 {
            performFind(.previousMatch)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// 메뉴(보기 ▸ 문서에서 찾기)용 리스폰더 체인 진입점 — 단축키가 IME 사정으로
    /// 뷰에 닿지 못해도 메뉴 경로로는 항상 열리게 한다.
    @objc func purloryFindInDocument(_ sender: Any?) {
        performFind(.showFindInterface)
    }

    @objc func purloryFindNext(_ sender: Any?) {
        performFind(.nextMatch)
    }

    @objc func purloryFindPrevious(_ sender: Any?) {
        performFind(.previousMatch)
    }

    // MARK: 메뉴 명령 (리스폰더 체인 — PurloryCommands가 NSApp.sendAction으로 호출)

    //
    // 선택이 있으면 선택에, 없으면 커서 문단에 적용된다(convert는 문단 단위,
    // toggleInlineStyle은 선택이 있어야 동작). 에디터가 first responder일 때만 도달한다.

    @objc func purloryFormatBold(_ sender: Any?) {
        toggleInlineStyle(.purloryBold)
    }

    @objc func purloryFormatItalic(_ sender: Any?) {
        toggleInlineStyle(.purloryItalic)
    }

    @objc func purloryFormatStrikethrough(_ sender: Any?) {
        toggleInlineStyle(.purloryStrikethrough)
    }

    @objc func purloryFormatHighlight(_ sender: Any?) {
        toggleInlineStyle(.purloryHighlight)
    }

    @objc func purloryFormatCode(_ sender: Any?) {
        toggleInlineStyle(.purloryCode)
    }

    @objc func purloryFormatLink(_ sender: Any?) {
        insertMarkdownLinkAtSelection()
    }

    @objc func purloryHeading1(_ sender: Any?) {
        convertSelectionBlock(to: .h1)
    }

    @objc func purloryHeading2(_ sender: Any?) {
        convertSelectionBlock(to: .h2)
    }

    @objc func purloryHeading3(_ sender: Any?) {
        convertSelectionBlock(to: .h3)
    }

    @objc func purloryHeading4(_ sender: Any?) {
        convertSelectionBlock(to: .h4)
    }

    @objc func purloryHeading5(_ sender: Any?) {
        convertSelectionBlock(to: .h5)
    }

    @objc func purloryHeading6(_ sender: Any?) {
        convertSelectionBlock(to: .h6)
    }

    @objc func purloryBodyText(_ sender: Any?) {
        convertSelectionBlock(to: .p)
    }

    @objc func purloryBulletList(_ sender: Any?) {
        convertSelectionBlock(to: .bullet)
    }

    @objc func purloryNumberedList(_ sender: Any?) {
        convertSelectionBlock(to: .number)
    }

    @objc func purloryQuoteBlock(_ sender: Any?) {
        convertSelectionBlock(to: .quote)
    }

    @objc func purloryCodeBlock(_ sender: Any?) {
        convertSelectionBlock(to: .code)
    }

    @objc func purloryMoveParagraphUp(_ sender: Any?) {
        moveCurrentParagraph(direction: -1)
    }

    @objc func purloryMoveParagraphDown(_ sender: Any?) {
        moveCurrentParagraph(direction: 1)
    }

    @objc func purloryToggleSourceMode(_ sender: Any?) {
        setSourceMode(!isSourceMode)
    }

    /// 마크다운 원문 모드 전환 (⌘/) — 현재 문서를 직렬화한 뒤 원문/블록 뷰로 다시 로드한다.
    /// Undo 스택에서 모드 전환 전후의 NSAttributedString 좌표계가 어긋나지 않도록
    /// 전환 자체를 원자적 Undo 액션으로 기록한다 (H1).
    public func setSourceMode(_ enabled: Bool) {
        guard !hasMarkedText(), isSourceMode != enabled, let storage = textStorage else { return }
        breakUndoCoalescing()
        let previousSnapshot = NSAttributedString(attributedString: storage)
        let previousMode = isSourceMode
        let previousSelection = selectedRange()
        let scrollOrigin = enclosingScrollView?.contentView.bounds.origin
        let markdown = serialize()
        load(markdown: markdown, sourceMode: enabled)
        if let scrollOrigin, let scrollView = enclosingScrollView {
            scrollView.contentView.scroll(to: scrollOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        let afterSnapshot = NSAttributedString(attributedString: storage)
        let afterSelection = selectedRange()
        registerModeTransitionUndo(
            fromSnapshot: afterSnapshot,
            fromMode: enabled,
            fromSelection: afterSelection,
            toSnapshot: previousSnapshot,
            toMode: previousMode,
            toSelection: previousSelection
        )
        didChangeText()
    }

    private func registerModeTransitionUndo(
        fromSnapshot: NSAttributedString,
        fromMode: Bool,
        fromSelection: NSRange,
        toSnapshot: NSAttributedString,
        toMode: Bool,
        toSelection: NSRange
    ) {
        guard let undoManager else { return }
        let needsExplicitGroup = !undoManager.isUndoing && !undoManager.isRedoing && undoManager
            .groupingLevel == 0 && !undoManager.groupsByEvent
        if needsExplicitGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { target in
            target.applyModeTransitionSnapshot(
                toSnapshot,
                sourceMode: toMode,
                selection: toSelection,
                inverseSnapshot: fromSnapshot,
                inverseMode: fromMode,
                inverseSelection: fromSelection
            )
        }
        undoManager.setActionName("원문 모드 전환")
        if needsExplicitGroup { undoManager.endUndoGrouping() }
    }

    private func applyModeTransitionSnapshot(
        _ snapshot: NSAttributedString,
        sourceMode: Bool,
        selection: NSRange,
        inverseSnapshot: NSAttributedString,
        inverseMode: Bool,
        inverseSelection: NSRange
    ) {
        guard let storage = textStorage else { return }
        let scrollOrigin = enclosingScrollView?.contentView.bounds.origin
        registerModeTransitionUndo(
            fromSnapshot: snapshot,
            fromMode: sourceMode,
            fromSelection: selection,
            toSnapshot: inverseSnapshot,
            toMode: inverseMode,
            toSelection: inverseSelection
        )
        isSourceMode = sourceMode
        lastTypingKeyTimestamp = nil
        activeTextChangeDepth = 0
        activePasteDepth = 0
        pastedEditRanges.removeAll()
        invalidateMediaIndex()
        isTransforming = true
        storage.setAttributedString(snapshot)
        let clampedLoc = min(max(0, selection.location), storage.length)
        let clampedLen = min(max(0, selection.length), storage.length - clampedLoc)
        setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
        syncTypingAttributes()
        isTransforming = false
        mediaState.selectedImageLocation = nil
        hideImageToolbar()
        hideSelectionToolbar()
        syncMarkerFlag()
        syncInlineMathFlag()
        invalidateSerialCache()
        if !sourceMode { refreshRenderedBlocks(forceRender: true) }
        if let scrollOrigin, let scrollView = enclosingScrollView {
            scrollView.contentView.scroll(to: scrollOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        didChangeText()
        refreshActiveLineHighlight()
        needsDisplay = true
    }

    /// 현재 커서 문단(또는 코드·다중 행 수식 블록 단위)을 위(-1) 또는 아래(+1) 블록과 맞바꾼다 (⌥↑ / ⌥↓).
    /// 원문↔네이티브 블록 단위를 보존하고 단일 Undo/Redo 및 스크롤·모드·선택을 유지한다 (F04).
    public func moveCurrentParagraph(direction: Int) {
        guard !hasMarkedText(), direction != 0, let storage = textStorage else { return }
        let ns = storage.string as NSString
        guard ns.length > 0 else { return }
        let units = movableUnitRanges()
        guard units.count > 1 else { return }

        let caret = min(max(0, selectedRange().location), ns.length)
        guard let currentIndex = units.firstIndex(where: { unit in
            if unit.length == 0 {
                return caret == unit.location
            }
            if unit.location <= caret, caret < unit.upperBound {
                return true
            }
            return unit == units.last && caret == unit.upperBound
        }) else { return }

        let step = direction < 0 ? -1 : 1
        let targetIndex = currentIndex + step
        guard targetIndex >= 0, targetIndex < units.count else { return }

        let firstIndex = min(currentIndex, targetIndex)
        let secondIndex = max(currentIndex, targetIndex)
        let unitA = units[firstIndex]
        let unitB = units[secondIndex]
        let combinedRange = NSRange(location: unitA.location, length: unitA.length + unitB.length)

        let attrA = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: unitA))
        let attrB = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: unitB))

        let aEndsNL = attrA.string.hasSuffix("\n")
        let bEndsNL = attrB.string.hasSuffix("\n")
        if aEndsNL && !bEndsNL {
            let aNLAttrs = attrA.attributes(at: attrA.length - 1, effectiveRange: nil)
            let bNLAttrs = attrB.length > 0
                ? attrB.attributes(at: attrB.length - 1, effectiveRange: nil)
                : aNLAttrs
            attrA.deleteCharacters(in: NSRange(location: attrA.length - 1, length: 1))
            attrB.append(NSAttributedString(string: "\n", attributes: bNLAttrs))
        }

        let swapped = NSMutableAttributedString()
        swapped.append(attrB)
        swapped.append(attrA)

        let currentUnit = units[currentIndex]
        let relativeOffset = max(0, caret - currentUnit.location)
        let movedAttr = step < 0 ? attrB : attrA
        let movedContentLength = movedAttr.string.hasSuffix("\n")
            ? max(0, movedAttr.length - 1)
            : movedAttr.length
        let clampedOffset = min(relativeOffset, movedContentLength)
        let newUnitStart = step < 0 ? unitA.location : (unitA.location + attrB.length)
        let newSelection = NSRange(location: newUnitStart + clampedOffset, length: 0)

        breakUndoCoalescing()
        applyAttributedParagraphSwap(
            in: combinedRange,
            with: swapped,
            selectionAfter: newSelection
        )
    }

    func applyAttributedParagraphSwap(
        in range: NSRange,
        with replacement: NSAttributedString,
        selectionAfter: NSRange,
        actionName: String = "문단 이동",
        reselectImageLocation: Int? = nil
    ) {
        guard let storage = textStorage else { return }
        let previousSnapshot = NSAttributedString(attributedString: storage.attributedSubstring(from: range))
        let previousSelection = selectedRange()
        let previousImageLocation = mediaState.selectedImageLocation
        let scrollOrigin = enclosingScrollView?.contentView.bounds.origin

        if let undoManager {
            let needsExplicitGroup = !undoManager.isUndoing && !undoManager.isRedoing && undoManager
                .groupingLevel == 0 && !undoManager.groupsByEvent
            if needsExplicitGroup { undoManager.beginUndoGrouping() }
            undoManager.registerUndo(withTarget: self) { target in
                target.applyAttributedParagraphSwap(
                    in: NSRange(location: range.location, length: replacement.length),
                    with: previousSnapshot,
                    selectionAfter: previousSelection,
                    actionName: actionName,
                    reselectImageLocation: previousImageLocation
                )
            }
            undoManager.setActionName(actionName)
            if needsExplicitGroup { undoManager.endUndoGrouping() }
        }

        clearImageSelection()
        let wasTransforming = isTransforming
        isTransforming = true
        storage.replaceCharacters(in: range, with: replacement)
        isTransforming = wasTransforming

        invalidateMediaIndex()
        invalidateSerialCache()
        let clampedLoc = min(max(0, selectionAfter.location), storage.length)
        setSelectedRange(NSRange(location: clampedLoc, length: 0))
        if let reselectImageLocation {
            mediaState.selectedImageLocation = min(max(0, reselectImageLocation), storage.length)
        }
        syncTypingAttributes()
        if !isSourceMode {
            refreshRenderedBlocks()
        }
        if let scrollOrigin, let scrollView = enclosingScrollView {
            scrollView.contentView.scroll(to: scrollOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        didChangeText()
        refreshActiveLineHighlight()
        needsDisplay = true
    }

    /// 문단 이동 명령이 다루는 원자적 블록 범위 목록을 반환한다.
    /// - 블록 모드: 연속 `.code` 블록(동일 언어)과 다중 행 `.math` 그룹(`open`..`close`)을 각각 단일 단위로 묶는다.
    /// - 원문 모드: 코드 펜스(```` ``` ```` / `~~~`) 블록과 다중 행 `$$` 블록을 단일 단위로 묶는다.
    private func movableUnitRanges() -> [NSRange] {
        guard let storage = textStorage else { return [] }
        let ns = storage.string as NSString
        guard ns.length > 0 else { return [] }
        var units: [NSRange] = []

        if isSourceMode {
            var location = 0
            while location < ns.length {
                let para = ns.paragraphRange(for: NSRange(location: location, length: 0))
                let line = paragraphContent(para)
                var fence = MarkdownFenceTracker()
                if fence.consumeLine(line), fence.isInsideFence {
                    var end = para.upperBound
                    while end < ns.length, fence.isInsideFence {
                        let nextPara = ns.paragraphRange(for: NSRange(location: end, length: 0))
                        _ = fence.consumeLine(paragraphContent(nextPara))
                        end = nextPara.upperBound
                    }
                    units.append(NSRange(location: para.location, length: end - para.location))
                    location = end
                    continue
                }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let opensMultilineMath = trimmed == "$$"
                    ||
                    (line.hasPrefix("$$") && !line.dropFirst(2)
                        .hasPrefix("$") && !(line.hasSuffix("$$") && line.count >= 4))
                if opensMultilineMath {
                    var end = para.upperBound
                    while end < ns.length {
                        let nextPara = ns.paragraphRange(for: NSRange(location: end, length: 0))
                        let nextTrimmed = paragraphContent(nextPara).trimmingCharacters(in: .whitespaces)
                        end = nextPara.upperBound
                        if nextTrimmed == "$$" || (nextTrimmed.hasSuffix("$$") && nextTrimmed.count >= 2) {
                            break
                        }
                    }
                    units.append(NSRange(location: para.location, length: end - para.location))
                    location = end
                    continue
                }
                units.append(para)
                location = para.upperBound
            }
        } else {
            var location = 0
            while location < ns.length {
                let para = ns.paragraphRange(for: NSRange(location: location, length: 0))
                let info = storageBlockInfo(in: para)
                if info.block == .code {
                    var end = para.upperBound
                    while end < ns.length {
                        let nextPara = ns.paragraphRange(for: NSRange(location: end, length: 0))
                        let nextInfo = storageBlockInfo(in: nextPara)
                        guard nextInfo.block == .code, nextInfo.codeLang == info.codeLang else { break }
                        end = nextPara.upperBound
                    }
                    units.append(NSRange(location: para.location, length: end - para.location))
                    location = end
                    continue
                }
                let delim = storage.attribute(.purloryMathDelim, at: para.location, effectiveRange: nil) as? String
                if info.block == .math, delim == "open" {
                    var end = para.upperBound
                    while end < ns.length {
                        let nextPara = ns.paragraphRange(for: NSRange(location: end, length: 0))
                        let nextInfo = storageBlockInfo(in: nextPara)
                        guard nextInfo.block == .math else { break }
                        let nextDelim = storage.attribute(
                            .purloryMathDelim,
                            at: nextPara.location,
                            effectiveRange: nil
                        ) as? String
                        end = nextPara.upperBound
                        if nextDelim == "close" || nextDelim == nil {
                            break
                        }
                    }
                    units.append(NSRange(location: para.location, length: end - para.location))
                    location = end
                    continue
                }
                units.append(para)
                location = para.upperBound
            }
        }

        if ns.length > 0, ns.character(at: ns.length - 1) == 0x0A {
            units.append(NSRange(location: ns.length, length: 0))
        }
        return units
    }

    func performFind(_ action: NSTextFinder.Action) {
        guard window?.firstResponder === self, !hasMarkedText() else { return }
        if workspaceFind?(action) == true { return }
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }
}

extension BlockTextView: @preconcurrency NSTextStorageDelegate {
    /// 편집된 범위에 수식·이미지 마커가 들어왔는지만 본다 — 문서 길이와 무관.
    ///
    /// 범위를 **양옆 1글자 넓혀** 검사하는 이유: `$`를 치고 다음 키에 `$`를 치면
    /// 각 편집 범위엔 `$`가 하나뿐이라 `$$`를 놓친다. 넓히면 두 번째 키에서 잡힌다.
    /// 같은 이유로 `!` 다음 `[`도 잡힌다.
    ///
    /// 삭제로 마커가 사라지는 경우는 여기서 알 수 없다 — 플래그가 true인 채 남아
    /// 전체 경로를 한 번 더 타고, 거기서 `syncMarkerFlag`가 정확히 되돌린다.
    public func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        inputTraceRecorder?.storageProcessed(range: editedRange, delta: delta,
                                             editedCharacters: editedMask.contains(.editedCharacters),
                                             composing: hasMarkedText())
        // Font/paragraph edits and undo can bypass text input overrides. Wait
        // until TextKit has processed their layout invalidation before measuring.
        scheduleEditingOverlayRefresh()
        // A committed IME insertion can transform Markdown before its native
        // composition call unwinds. Those semantic attributes must reach storage caches.
        if (isRestylingPresentation || (writingProjectionCapture.compositionDepth > 0 && !isTransforming)),
           !editedMask.contains(.editedCharacters) {
            return
        }
        writingProjectionCapture.storageChanged(
            mask: editedMask,
            range: editedRange,
            delta: delta,
            storage: textStorage
        )
        if editedMask.contains(.editedCharacters) {
            if peerRegistry != nil, !needsPeerSnapshot {
                let oldLength = editedRange.length - delta
                if oldLength >= 0 {
                    if let prev = pendingPeerEdit {
                        let unionStart = min(prev.range.location, editedRange.location)
                        let unionEndInPrev = max(prev.range.upperBound, editedRange.location + oldLength)
                        let newLength = unionEndInPrev - unionStart + delta
                        let newDelta = prev.delta + delta
                        if newLength >= 0, newLength >= newDelta {
                            pendingPeerEdit = (NSRange(location: unionStart, length: newLength), newDelta)
                        } else {
                            needsPeerSnapshot = true
                        }
                    } else {
                        pendingPeerEdit = (editedRange, delta)
                    }
                } else {
                    needsPeerSnapshot = true
                }
            }
            storageEditGeneration &+= 1
            // Preserve the preview's existing coalescing deadline while discarding the old snapshot.
            mediaState.mathPreviewPending = nil
            mediaState.graphSession.cancel()
            mediaState.lastEditedCharacterRange = editedRange
            cleanTypingCaretLocation = nil
            writingDecorations.rebase(editedRange: editedRange, delta: delta, storageLength: textStorage.length)
            if activePasteDepth > 0 {
                let replacedOld = NSRange(location: editedRange.location, length: max(0, editedRange.length - delta))
                pastedEditRanges = pastedEditRanges.map {
                    rebaseMediaRange($0, replacing: replacedOld, withLength: editedRange.length)
                }
                pastedEditRanges.append(editedRange)
            }
        }
        updateMediaRenderIndex(mask: editedMask, range: editedRange, delta: delta)
        // 직렬화 증분 캐시 판정 — 모든 편집에 대해 먼저(마커 조기 반환에 가리지 않게).
        updateSerialCacheState(editedMask: editedMask, editedRange: editedRange, delta: delta)

        guard editedMask.contains(.editedCharacters) else { return }
        let ns = textStorage.string as NSString
        let start = max(0, editedRange.location - 1)
        let end = min(ns.length, editedRange.upperBound + 1)
        guard end > start else { return }
        let checkRange = NSRange(location: start, length: end - start)
        if checkRange.length <= 8 {
            var prev: unichar = 0
            for idx in start ..< end {
                let ch = ns.character(at: idx)
                if ch == 0x5B /* '[' */ {
                    mediaState.imageDefinitionsDirty = true
                    if !mediaState.mayHaveMarkers, prev == 0x21 /* '!' */ {
                        mediaState.mayHaveMarkers = true
                    }
                } else if ch == 0x3A /* ':' */, prev == 0x5D /* ']' */ {
                    mediaState.imageDefinitionsDirty = true
                } else if ch == 0x24 /* '$' */ {
                    mediaState.mayHaveInlineMath = true
                    if !mediaState.mayHaveMarkers, prev == 0x24 /* '$' */ {
                        mediaState.mayHaveMarkers = true
                    }
                }
                prev = ch
            }
        } else {
            if !mediaState.imageDefinitionsDirty {
                if ns.range(of: "[", options: .literal, range: checkRange).location != NSNotFound
                    || ns.range(of: "]:", options: .literal, range: checkRange).location != NSNotFound {
                    mediaState.imageDefinitionsDirty = true
                }
            }
            if !mediaState.mayHaveInlineMath,
               ns.range(of: "$", options: .literal, range: checkRange).location != NSNotFound {
                mediaState.mayHaveInlineMath = true
            }
            if !mediaState.mayHaveMarkers {
                if ns.range(of: "$$", options: .literal, range: checkRange).location != NSNotFound
                    || ns.range(of: "![", options: .literal, range: checkRange).location != NSNotFound {
                    mediaState.mayHaveMarkers = true
                }
            }
        }
    }
}
