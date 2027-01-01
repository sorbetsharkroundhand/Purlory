import AppKit
import os
import PurloryDocumentEngine
import PurloryIntelligence
import SwiftMath
import SwiftUI
import UniformTypeIdentifiers

extension BlockTextView: @MainActor NSLayoutManagerDelegate {
    /// A blank manuscript line separates paragraphs without adding characters or
    /// changing typing attributes. Leave headings, code and marked text untouched.
    func layoutManager(
        _ manager: NSLayoutManager,
        shouldSetLineFragmentRect line: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
        baselineOffset baseline: UnsafeMutablePointer<CGFloat>,
        in container: NSTextContainer,
        forGlyphRange glyphs: NSRange
    ) -> Bool {
        // Reserve transient space only on the line containing the insertion point.
        // Changing the line fragment keeps the manuscript and its undo history intact.
        if let anchor = overlayState.ghostAnchor, let ghostText, glyphs.length > 0,
           NSLocationInRange(anchor, manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)),
           let storage = manager.textStorage, anchor < storage.length {
            let font = storage.attribute(.font, at: anchor, effectiveRange: nil) as? NSFont ?? bodyFont
            let suggestion = NSAttributedString(string: ghostText, attributes: [.font: font])
            let width = max(120, container.size.width)
            let atBreak = [10, 13, 0x2028, 0x2029].contains(Int((storage.string as NSString).character(at: anchor)))
            let inline = atBreak && !ghostText.contains(where: \.isNewline) &&
                Self.ghostFitsInline(textWidth: suggestion.size().width, availableWidth: width - used.pointee.maxX)
            let height = suggestion.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin]).height
            let limit = CGFloat(Self.ghostMaxLines) * ceil(font.ascender - font.descender + font.leading)
            let reserve = 48 + (inline ? 0 : ceil(min(height, limit)))
            overlayState.ghostReserve = reserve
            line.pointee.size.height += reserve
            used.pointee.size.height += reserve
            return true
        }
        guard glyphs.length == 1, proseLayout == .manuscript, !isSourceMode,
              let storage = manager.textStorage else { return false }
        let index = manager.characterIndexForGlyph(at: glyphs.location)
        let text = storage.string as NSString
        guard index > 0, index < text.length, text.character(at: index) == 10,
              text.character(at: index - 1) == 10,
              storage.attribute(.purloryBlock, at: index, effectiveRange: nil) as? String == PurloryBlock.p.rawValue,
              !NSLocationInRange(index, markedRange()) else { return false }
        let height = line.pointee.height * 0.8
        line.pointee.size.height = height
        used.pointee.size.height = height
        baseline.pointee = min(baseline.pointee, bodyFont.ascender)
        return true
    }
}

/// Attributed presentation and TextKit block drawing.
extension BlockTextView {
    /// Horizontal step per nested quote level, shared between paragraph indent and bar drawing.
    nonisolated static let quoteIndentStep: CGFloat = 14
    /// Outer top/bottom spacing around a display math block or multiline math group.
    nonisolated static let mathOuterParagraphSpacing: CGFloat = 8
    /// Compact line spacing for source lines inside an active display math block.
    nonisolated static let mathEditLineSpacing: CGFloat = 3
    /// Vertical padding applied around source lines when drawing the unified rounded math box.
    nonisolated static let mathBoxVerticalInset: CGFloat = 6
    /// Vertical gap between the bottom of the unified math source box and the live preview slot.
    nonisolated static let mathPreviewGap: CGFloat = 8

    /// Inline formatting and object attributes that must survive `storage.setAttributes` during restyle/block
    /// decoration.
    private static let preservedInlineKeys: Set<NSAttributedString.Key> =
        Set(InlineMarkdown.inlineKeys + [.attachment, .purloryMath])

    /// 커서 문단에 블록을 부여하고 스타일을 다시 입힌다 (undo 등록 포함).
    func applyBlock(
        _ block: PurloryBlock, checked: Bool = false, marker: String? = nil,
        indent: Int = 0, codeLang: String? = nil, mathDelim: String? = nil,
        clearMathDelim: Bool = false,
        to paragraph: NSRange, registerUndo: Bool = true,
        invalidateCache: Bool = true, notifyOverlays: Bool = true
    ) {
        guard let storage = textStorage else { return }
        let wasTransforming = isTransforming
        isTransforming = true
        let clampedIndent = [.bullet, .number, .todo, .quote].contains(block)
            ? min(6, max(0, indent)) : 0
        let resolvedMathDelim: String?
        if block == .math, !clearMathDelim {
            let existingDelim: String? = (paragraph.length > 0 && paragraph.location < storage.length)
                ? (storage.attribute(.purloryMathDelim, at: paragraph.location, effectiveRange: nil) as? String)
                : nil
            if let delim = mathDelim ?? existingDelim, !delim.isEmpty {
                resolvedMathDelim = delim
            } else {
                resolvedMathDelim = nil
            }
        } else {
            resolvedMathDelim = nil
        }
        var attrs = styleAttributes(
            for: block, checked: checked, indent: clampedIndent, mathDelim: resolvedMathDelim
        )
        attrs[.purloryBlock] = block.rawValue
        if checked { attrs[.purloryChecked] = true }
        if let marker { attrs[.purloryMarker] = marker }
        if clampedIndent > 0 { attrs[.purloryIndent] = clampedIndent }
        if block == .code, let codeLang, !codeLang.isEmpty {
            attrs[.purloryCodeLang] = codeLang
        }
        if let resolvedMathDelim {
            attrs[.purloryMathDelim] = resolvedMathDelim
        }
        var targetParagraph = paragraph
        if paragraph.length > 0 {
            // setAttributes는 인라인 서식 키까지 지운다 — 코드·수식·구분선·이미지가
            // 아니면 보존했다가 되살린 뒤 폰트·색을 다시 조립한다.
            let keepInline = block.supportsInlineFormatting
            let expandedInlineMath = keepInline ? nil : expandedInlineMathText(in: paragraph)

            if let expanded = expandedInlineMath {
                let oldSelection = selectedRange()
                if registerUndo {
                    guard shouldChangeText(in: paragraph, replacementString: expanded.text) else {
                        isTransforming = wasTransforming
                        return
                    }
                }
                let expandedLength = (expanded.text as NSString).length
                targetParagraph = NSRange(location: paragraph.location, length: expandedLength)
                if invalidateCache {
                    serializationCache.notePendingEdit(tracked: false, removedNewlines: 0)
                }
                storage.beginEditing()
                storage.replaceCharacters(in: paragraph, with: expanded.text)
                storage.setAttributes(attrs, range: targetParagraph)
                decorateInline(in: targetParagraph)
                applyStoredAlignment(base: attrs, in: targetParagraph)
                storage.endEditing()
                var newSelLoc = oldSelection.location
                var newSelLen = oldSelection.length
                for item in expanded.deltas {
                    if oldSelection.location > item.location {
                        newSelLoc += item.delta
                    } else if oldSelection.upperBound > item.location {
                        newSelLen += item.delta
                    }
                }
                let clampedLoc = min(max(0, newSelLoc), storage.length)
                let clampedLen = min(max(0, newSelLen), storage.length - clampedLoc)
                setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
                if registerUndo { didChangeText() }
            } else {
                if registerUndo {
                    _ = shouldChangeText(in: paragraph, replacementString: nil)
                }
                let preserved = keepInline ? inlineSnapshot(in: paragraph) : []
                storage.beginEditing()
                storage.setAttributes(attrs, range: paragraph)
                for (range, inline) in preserved {
                    storage.addAttributes(inline, range: range)
                }
                decorateInline(in: paragraph)
                applyStoredAlignment(base: attrs, in: paragraph)
                storage.endEditing()
                if registerUndo { didChangeText() }
            }
        }
        // 커서가 이 문단 안에 있을 때만 typingAttributes를 덮는다.
        let caret = selectedRange().location
        let endsWithNewline = targetParagraph.length > 0
            && targetParagraph.upperBound <= storage.length
            && (storage.string as NSString).character(at: targetParagraph.upperBound - 1) == 0x0A
        let caretInParagraph = caret >= targetParagraph.location
            && (endsWithNewline ? caret < targetParagraph.upperBound : caret <= targetParagraph.upperBound)
        if caretInParagraph {
            typingAttributes = attrs
            updateTailSnapshot()
        }
        isTransforming = wasTransforming
        if notifyOverlays {
            needsDisplay = true
            scheduleEditingOverlayRefresh()
        }
    }

    /// 팔레트/테마 변경 시 문서 전체를 다시 입힌다.
    func restyleAll() {
        let wasRestyling = isRestylingPresentation
        isRestylingPresentation = true
        defer { isRestylingPresentation = wasRestyling }
        let preservedCleanCaret = cleanTypingCaretLocation
        cleanTypingCaretLocation = nil
        let ns = string as NSString
        let caret = min(max(0, selectedRange().location), ns.length)
        let caretParagraph = ns.paragraphRange(for: NSRange(location: caret, length: 0))
        let emptyTail = caretParagraph.length == 0 ? blockInfo(in: caretParagraph) : nil
        let emptyTailInline = typingAttributes.filter { InlineMarkdown.inlineKeys.contains($0.key) }
        textStorage?.beginEditing()
        var location = 0
        while location < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: location, length: 0))
            let info = blockInfo(in: para)
            applyBlock(
                info.block, checked: info.checked, marker: info.marker,
                indent: info.indent, codeLang: info.codeLang,
                to: para, registerUndo: false
            )
            location = para.upperBound
        }
        // The final empty paragraph has no storage attributes. Do not inherit the preceding
        // heading/list when a theme or font change restyles the document.
        if let emptyTail {
            applyBlock(
                emptyTail.block, checked: emptyTail.checked, marker: emptyTail.marker,
                indent: emptyTail.indent, codeLang: emptyTail.codeLang,
                mathDelim: typingAttributes[.purloryMathDelim] as? String,
                to: caretParagraph, registerUndo: false
            )
            typingAttributes.merge(emptyTailInline) { _, inherited in inherited }
            typingAttributes.merge(inlineDecoration(for: typingAttributes)) { _, decorated in decorated }
            if let ps = typingAttributes[.paragraphStyle] as? NSMutableParagraphStyle {
                if let align = emptyTailInline[.purloryAlign] as? String {
                    ps.alignment = align == "right" ? .right : .center
                }
            }
        }
        textStorage?.endEditing()
        lastAppliedIncreaseContrast = resolvedIncreaseContrast
        let currentSel = selectedRange()
        if currentSel.length == 0, let cleanLoc = preservedCleanCaret, cleanLoc == currentSel.location {
            resetTypingAttributesToParagraphStyle(at: cleanLoc)
        } else {
            syncTypingAttributes()
        }
        // 테마가 바뀌면 잉크 색으로 수식을 다시 렌더한다.
        rerenderInlineAtoms()
        // Rebuild visible/rendered media blocks without wiping the paragraph index.
        refreshRenderedBlocks()
        needsDisplay = true
        scheduleEditingOverlayRefresh()
    }

    /// 커서 문단의 속성을 typingAttributes로 동기화 — 빈 문단에서도 블록 유지.
    func syncTypingAttributes() {
        // The input method owns attributes while composing the first character.
        guard !hasMarkedText(), let storage = textStorage else { return }
        let sel = selectedRange()
        let caret = sel.location
        guard caret != NSNotFound else { return }
        if sel.length == 0, let cleanLoc = cleanTypingCaretLocation, cleanLoc == caret {
            updateTailSnapshot()
            return
        }
        cleanTypingCaretLocation = nil
        let ns = string as NSString
        let para = ns.paragraphRange(for: NSRange(location: min(caret, ns.length), length: 0))
        if para.location < storage.length {
            // 굵게 같은 인라인 서식이 커서 앞 글자에서 이어지도록 caret-1 기준 —
            // 블록 속성은 문단 안에서 균일해 어디를 읽어도 같다.
            let anchor = min(
                max(para.location, min(caret, ns.length) - 1), storage.length - 1
            )
            var next = storage.attributes(at: anchor, effectiveRange: nil)
            // Never inherit inline math atom attachments onto newly typed characters.
            next.removeValue(forKey: .attachment)
            next.removeValue(forKey: .purloryMath)
            typingAttributes = next
        }
        updateTailSnapshot()
    }

    // MARK: 인라인 서식 (굵게·기울임·취소선·하이라이트·코드·링크·색·정렬)

    /// purlory 인라인 키 런 스냅샷 — setAttributes로 지워지기 전에 보관한다.
    func inlineSnapshot(
        in range: NSRange
    ) -> [(NSRange, [NSAttributedString.Key: Any])] {
        guard let storage = textStorage, range.length > 0 else { return [] }
        var runs: [(NSRange, [NSAttributedString.Key: Any])] = []
        storage.enumerateAttributes(in: range, options: []) { attrs, run, _ in
            let kept = attrs.filter { Self.preservedInlineKeys.contains($0.key) }
            if !kept.isEmpty { runs.append((run, kept)) }
        }
        return runs
    }

    /// purlory 인라인 키를 읽어 폰트·색을 조립한다 — 항상 블록 기본 폰트 위에서
    /// 호출돼야 한다 (setAttributes 직후 / 로드 직후).
    func decorateInline(in range: NSRange) {
        guard let storage = textStorage, range.length > 0 else { return }
        storage.enumerateAttributes(in: range, options: []) { attrs, run, _ in
            let addition = inlineDecoration(for: attrs)
            if !addition.isEmpty { storage.addAttributes(addition, range: run) }
        }
        decorateInlineLinks(in: range)
    }

    /// 산문 문단 내 `[보이는 말](URL)` 인라인 링크에 시각적 강조(액센트 색·밑줄·툴팁)를 입힌다.
    /// 원문 텍스트는 보존하고 표시 속성만 사용해 `WritingNativeProjectionIndex`와 충돌하지 않는다.
    func decorateInlineLinks(in range: NSRange) {
        guard !isSourceMode, let storage = textStorage, range.length > 0 else { return }
        let ns = storage.string as NSString
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: ns.length))
        guard clamped.length > 0,
              ns.range(of: "(", options: .literal, range: clamped).location != NSNotFound,
              ns.range(of: "](", options: .literal, range: clamped).location != NSNotFound else { return }
        let wasRestyling = isRestylingPresentation
        isRestylingPresentation = true
        defer { isRestylingPresentation = wasRestyling }
        storage.beginEditing()
        defer { storage.endEditing() }
        var loc = clamped.location
        while loc < clamped.upperBound {
            let match = ns.range(
                of: "](",
                options: .literal,
                range: NSRange(location: loc, length: clamped.upperBound - loc)
            )
            guard match.location != NSNotFound else { break }
            let para = ns.paragraphRange(for: NSRange(location: match.location, length: 0))
            defer { loc = max(para.upperBound, match.upperBound) }
            let info = storageBlockInfo(in: para)
            guard info.block.supportsInlineFormatting else { continue }
            let text = paragraphContent(para)
            for link in inlineLinks(in: para, content: text) where !link.image {
                let fullRange = NSRange(location: para.location + link.source.location, length: link.source.length)
                let labelRange = NSRange(location: para.location + link.label.location, length: link.label.length)
                let openBracket = NSRange(
                    location: fullRange.location,
                    length: max(0, labelRange.location - fullRange.location)
                )
                let tailSyntax = NSRange(
                    location: labelRange.upperBound,
                    length: max(0, fullRange.upperBound - labelRange.upperBound)
                )
                let highContrast = resolvedIncreaseContrast
                let syntaxColor = palette.linkSyntaxColor(increaseContrast: highContrast)
                let labelColor = palette.linkLabelColor(increaseContrast: highContrast)
                if openBracket.length > 0 {
                    storage.addAttribute(.foregroundColor, value: syntaxColor, range: openBracket)
                }
                if tailSyntax.length > 0 {
                    storage.addAttribute(.foregroundColor, value: syntaxColor, range: tailSyntax)
                }
                if labelRange.length > 0 {
                    storage.addAttributes([
                        .foregroundColor: labelColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: labelColor.withAlphaComponent(highContrast ? 0.85 : 0.55)
                    ], range: labelRange)
                }
            }
        }
    }

    func inlineDecoration(for attrs: [NSAttributedString.Key: Any])
        -> [NSAttributedString.Key: Any] {
        var addition: [NSAttributedString.Key: Any] = [:]
        var base = attrs[.font] as? NSFont ?? bodyFont
        // 크기 조절은 블록 기본 폰트를 리사이즈한 것 위에 굵게·기울임을 쌓는다.
        if let size = attrs[.purloryFontSize] as? Double,
           abs(base.pointSize - CGFloat(size)) > 0.1 {
            base = NSFontManager.shared.convert(base, toSize: CGFloat(size))
            addition[.font] = base
        }
        if attrs[.purloryCode] as? Bool == true {
            addition[.font] = NSFont.monospacedSystemFont(
                ofSize: base.pointSize * 0.78, weight: .regular
            )
            addition[.backgroundColor] = palette.codeBg
        } else {
            if attrs[.purloryBold] as? Bool == true {
                // NSFontManager does not select the bundled variable font's weight axis.
                let converted = base.familyName == bodyFont.familyName
                    ? PurloryFonts.serif(base.pointSize, weight: .bold)
                    : NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
                if converted != base { addition[.font] = converted }
                // 시스템 serif(New York) 폴백은 볼드가 한글 글리프에
                // 적용되지 않는다 — 커버하지 못하면 스트로크로 가짜 볼드.
                if let hangul = UnicodeScalar(0xAC00), !converted.coveredCharacterSet.contains(hangul) {
                    addition[.strokeWidth] = -2.5
                }
            }
            // 기울임은 항상 obliqueness — 한글엔 이탤릭 페이스가 없어
            // 폰트 변환으론 라틴만 기울어진다.
            if attrs[.purloryItalic] as? Bool == true {
                addition[.obliqueness] = 0.18
            }
            if attrs[.purloryStrikethrough] as? Bool == true {
                addition[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                addition[.strikethroughColor] =
                    (attrs[.purloryColor] as? String).flatMap(NSColor.init(inlineHex:)) ?? palette.ink2
            }
            if attrs[.purloryHighlight] as? Bool == true {
                addition[.backgroundColor] = palette.warning.withAlphaComponent(0.22)
            }
        }
        if let hex = attrs[.purloryColor] as? String, let color = NSColor(inlineHex: hex) {
            addition[.foregroundColor] = color
        }
        return addition
    }

    /// 문단에 저장된 .purloryAlign을 문단 스타일에 반영한다.
    func applyStoredAlignment(
        base attrs: [NSAttributedString.Key: Any], in paragraph: NSRange
    ) {
        guard let storage = textStorage, paragraph.location < storage.length,
              let align = storage.attribute(
                  .purloryAlign, at: paragraph.location, effectiveRange: nil
              ) as? String,
              let ps = (attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy()
              as? NSMutableParagraphStyle
        else { return }
        ps.alignment = align == "right" ? .right : .center
        storage.addAttribute(.paragraphStyle, value: ps, range: paragraph)
    }

    // MARK: 스타일 (디자인 CSS와 1:1)

    func styleAttributes(
        for block: PurloryBlock, checked: Bool, indent: Int = 0, mathDelim: String? = nil
    ) -> [NSAttributedString.Key: Any] {
        let t = palette
        var font = bodyFont
        var color = t.ink
        let ps = NSMutableParagraphStyle()
        // 자연 줄 높이 + 사용자 줄 간격 — 글자가 커서 높이의 중앙에 오도록
        // 라인 박스를 부풀리지 않는다 (요구 1·4, lineHeightMultiple 대체).
        ps.lineSpacing = lineSpacing
        let indentOffset = CGFloat(min(6, max(0, indent))) * 24

        switch block {
        case .p:
            if proseLayout == .continuous {
                ps.firstLineHeadIndent = baseFontSize
                ps.paragraphSpacing = round(baseFontSize * 0.22)
                ps.alignment = .left
                ps.lineBreakMode = .byWordWrapping
                ps.lineBreakStrategy = .hangulWordPriority
            } else if proseLayout == .manuscript {
                // TextKit includes the Korean serif's leading. Keep a 30pt baseline at the
                // 17pt default and let explicit blank lines provide the paragraph break.
                ps.lineSpacing = max(0, lineSpacing - baseFontSize * (5.5 / 17))
                ps.paragraphSpacing = 0
            } else {
                ps.paragraphSpacing = round(baseFontSize * 0.65)
            }
        case .h1:
            font = PurloryFonts.serif(editorialWorkspaceStyle ? baseFontSize * 1.52 : 31 * fontScale, weight: .bold)
            ps.paragraphSpacingBefore = editorialWorkspaceStyle ? round(baseFontSize * 1.35) : 16
            ps.paragraphSpacing = editorialWorkspaceStyle ? round(baseFontSize * 0.55) : 4
        case .h2:
            font = PurloryFonts.serif(
                editorialWorkspaceStyle ? baseFontSize * 1.12 : 25 * fontScale,
                weight: editorialWorkspaceStyle ? .medium : .semibold
            )
            if editorialWorkspaceStyle { color = t.workspaceMuted }
            ps.paragraphSpacingBefore = editorialWorkspaceStyle ? round(baseFontSize * 1.15) : 12
            ps.paragraphSpacing = editorialWorkspaceStyle ? round(baseFontSize * 0.45) : 2
        case .h3:
            font = PurloryFonts.serif(21 * fontScale, weight: .semibold)
            ps.paragraphSpacingBefore = 8
        case .h4:
            font = PurloryFonts.serif(19 * fontScale, weight: .semibold)
            ps.paragraphSpacingBefore = 6
        case .h5:
            font = PurloryFonts.serif(17.5 * fontScale, weight: .semibold)
            ps.paragraphSpacingBefore = 4
        case .h6:
            font = PurloryFonts.serif(16 * fontScale, weight: .medium)
            color = t.ink2
            ps.paragraphSpacingBefore = 4
        case .quote:
            color = t.ink2
            if editorialWorkspaceStyle { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            let qIndent = 19 + CGFloat(min(6, max(0, indent))) * Self.quoteIndentStep
            ps.firstLineHeadIndent = qIndent
            ps.headIndent = qIndent
            ps.paragraphSpacingBefore = 6
            ps.paragraphSpacing = 6
        case .bullet:
            ps.firstLineHeadIndent = 26 + indentOffset
            ps.headIndent = 26 + indentOffset
        case .number:
            ps.firstLineHeadIndent = 34 + indentOffset
            ps.headIndent = 34 + indentOffset
        case .todo:
            ps.firstLineHeadIndent = 32 + indentOffset
            ps.headIndent = 32 + indentOffset
            if checked { color = t.ink3 }
        case .code:
            font = NSFont.monospacedSystemFont(ofSize: 14.5 * fontScale, weight: .regular)
            ps.firstLineHeadIndent = 18
            ps.headIndent = 18
            ps.tailIndent = -18
        case .math:
            font = NSFontManager.shared.convert(bodyFont, toHaveTrait: .italicFontMask)
            ps.alignment = .center
            ps.lineSpacing = Self.mathEditLineSpacing
            switch mathDelim {
            case "open":
                ps.paragraphSpacingBefore = Self.mathOuterParagraphSpacing
                ps.paragraphSpacing = 0
            case "mid":
                ps.paragraphSpacingBefore = 0
                ps.paragraphSpacing = 0
            case "close":
                ps.paragraphSpacingBefore = 0
                ps.paragraphSpacing = Self.mathOuterParagraphSpacing
            default:
                ps.paragraphSpacingBefore = Self.mathOuterParagraphSpacing
                ps.paragraphSpacing = Self.mathOuterParagraphSpacing
            }
            ps.firstLineHeadIndent = 20
            ps.headIndent = 20
            ps.tailIndent = -48
        case .divider:
            ps.minimumLineHeight = 28
            ps.maximumLineHeight = 28
        case .image:
            // 소스(![](…)) 편집 모드에서 가운데 정렬 — 렌더 이미지도 중앙에 온다.
            color = t.ink3
            font = PurloryFonts.ui(13 * fontScale)
            ps.alignment = .center
            ps.paragraphSpacingBefore = 8
            ps.paragraphSpacing = 8
        }

        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: ps
        ]
        if block == .p || block == .quote { attrs[.kern] = CGFloat.zero }
        if editorialWorkspaceStyle, [.h1, .h2].contains(block) {
            attrs[.kern] = -font.pointSize * (block == .h1 ? 0.025 : 0.012)
        }
        if editorialWorkspaceStyle, block == .quote { attrs[.obliqueness] = 0.18 }
        if block == .todo, checked {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attrs[.strikethroughColor] = t.ink3
        }
        return attrs
    }
}

final class PurloryLayoutManager: NSLayoutManager {
    private let processingEditState = OSAllocatedUnfairLock(initialState: false)
    var processingStorageEdit: Bool {
        processingEditState.withLock { $0 }
    }

    override func processEditing(
        for textStorage: NSTextStorage,
        edited editMask: NSTextStorageEditActions,
        range newCharRange: NSRange,
        changeInLength delta: Int,
        invalidatedRange invalidatedCharRange: NSRange
    ) {
        let wasProcessing = processingEditState.withLock { state -> Bool in
            let previous = state
            state = true
            return previous
        }
        defer { processingEditState.withLock { $0 = wasProcessing } }
        super.processEditing(
            for: textStorage,
            edited: editMask,
            range: newCharRange,
            changeInLength: delta,
            invalidatedRange: invalidatedCharRange
        )
    }

    private var view: BlockTextView? {
        firstTextView as? BlockTextView
    }

    struct MathVisualGroup: Equatable {
        let range: NSRange
        let badgeParagraphLocation: Int
        let isMultilineGroup: Bool
    }

    /// Paragraph block metadata read from text storage, falling back to `tailBlockInfo` for an empty trailing line.
    private func blockInfo(
        _ storage: NSTextStorage, in paragraph: NSRange, view: BlockTextView
    ) -> (block: PurloryBlock, checked: Bool, marker: String?, indent: Int, codeLang: String?, mathDelim: String?) {
        if paragraph.location < storage.length {
            let attrs = storage.attributes(at: paragraph.location, effectiveRange: nil)
            let block = (attrs[.purloryBlock] as? String).flatMap(PurloryBlock.init(rawValue:)) ?? .p
            return (
                block,
                attrs[.purloryChecked] as? Bool ?? false,
                attrs[.purloryMarker] as? String,
                attrs[.purloryIndent] as? Int ?? 0,
                attrs[.purloryCodeLang] as? String,
                attrs[.purloryMathDelim] as? String
            )
        }
        let snapshot: (block: String?, checked: Bool, marker: String?, indent: Int, codeLang: String?)? =
            MainActor.assumeIsolated {
                view.isCaretOnEmptyTrailingParagraph ? view.tailBlockInfo : nil
            }
        guard let snapshot else { return (.p, false, nil, 0, nil, nil) }
        return (
            snapshot.block.flatMap(PurloryBlock.init(rawValue:)) ?? .p,
            snapshot.checked, snapshot.marker, snapshot.indent, snapshot.codeLang, nil
        )
    }

    /// Resolves visual `.math` background and badge groups covering `scanRange`.
    /// Contiguous `open`..`mid`..`close` multiline blocks collapse into one visual group with a
    /// single badge on the opening paragraph; adjacent groups and standalone single-line `.math`
    /// (`mathDelim == nil`) remain distinct.
    func mathVisualGroups(
        in scanRange: NSRange,
        storage: NSTextStorage,
        view: BlockTextView
    ) -> [MathVisualGroup] {
        let ns = storage.string as NSString
        guard ns.length > 0 else { return [] }
        let startAnchor = min(max(0, scanRange.location), ns.length - 1)
        let endAnchor = min(
            max(startAnchor, scanRange.length > 0 ? scanRange.upperBound - 1 : startAnchor),
            ns.length - 1
        )
        // Stop at the owning delimiters, even for thousands of adjacent displays.
        var first = ns.paragraphRange(for: NSRange(location: startAnchor, length: 0))
        while first.location > 0 {
            let current = blockInfo(storage, in: first, view: view)
            guard current.mathDelim == "mid" || current.mathDelim == "close" else { break }
            let previous = ns.paragraphRange(for: NSRange(location: first.location - 1, length: 0))
            let delimiter = blockInfo(storage, in: previous, view: view).mathDelim
            guard delimiter == "mid" || delimiter == "open" else { break }
            first = previous
        }
        let start = first.location
        var last = ns.paragraphRange(for: NSRange(location: endAnchor, length: 0))
        while last.upperBound < ns.length {
            let current = blockInfo(storage, in: last, view: view)
            guard current.mathDelim == "mid" || current.mathDelim == "open" else { break }
            let next = ns.paragraphRange(for: NSRange(location: last.upperBound, length: 0))
            let delimiter = blockInfo(storage, in: next, view: view).mathDelim
            guard delimiter == "mid" || delimiter == "close" else { break }
            last = next
        }
        let end = last.upperBound

        var groups: [MathVisualGroup] = []
        var location = start
        while location < end {
            let para = ns.paragraphRange(for: NSRange(location: location, length: 0))
            guard para.upperBound > location else { break }
            let info = blockInfo(storage, in: para, view: view)
            if info.block == .math {
                if info.mathDelim == "open" {
                    var lastPara = para
                    var lastDelim: String? = "open"
                    while lastPara.upperBound < end, lastDelim != "close" {
                        let nextPara = ns.paragraphRange(for: NSRange(location: lastPara.upperBound, length: 0))
                        guard nextPara.upperBound > lastPara.upperBound else { break }
                        let nextInfo = blockInfo(storage, in: nextPara, view: view)
                        guard nextInfo.block == .math,
                              nextInfo.mathDelim == "mid" || nextInfo.mathDelim == "close"
                        else { break }
                        lastPara = nextPara
                        lastDelim = nextInfo.mathDelim
                    }
                    groups.append(
                        MathVisualGroup(
                            range: NSRange(location: para.location, length: lastPara.upperBound - para.location),
                            badgeParagraphLocation: para.location,
                            isMultilineGroup: true
                        )
                    )
                    location = lastPara.upperBound
                } else {
                    groups.append(
                        MathVisualGroup(
                            range: para,
                            badgeParagraphLocation: para.location,
                            isMultilineGroup: false
                        )
                    )
                    location = para.upperBound
                }
            } else {
                location = para.upperBound
            }
        }
        return groups
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard Thread.isMainThread, let view, let storage = textStorage else { return }
        let theme = MainActor.assumeIsolated { view.palette }
        let ns = storage.string as NSString
        guard ns.length > 0, glyphsToShow.length > 0 else { return }

        let shown = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let firstPara = ns.paragraphRange(
            for: NSRange(location: min(shown.location, ns.length - 1), length: 0)
        )
        let lastPara = ns.paragraphRange(
            for: NSRange(location: min(shown.upperBound, ns.length - 1), length: 0)
        )

        var start = firstPara.location
        let firstBlock = blockInfo(storage, in: firstPara, view: view).block
        if firstBlock == .code {
            while start > 0 {
                let prev = ns.paragraphRange(for: NSRange(location: start - 1, length: 0))
                guard blockInfo(storage, in: prev, view: view).block == firstBlock else { break }
                start = prev.location
            }
        }
        var end = lastPara.upperBound
        let lastBlock = blockInfo(storage, in: lastPara, view: view).block
        if lastBlock == .code {
            while end < ns.length {
                let next = ns.paragraphRange(for: NSRange(location: end, length: 0))
                guard blockInfo(storage, in: next, view: view).block == lastBlock else { break }
                end = next.upperBound
            }
        }

        var location = start
        var codeStart: Int? = nil
        var sawMath = false
        while location < end {
            let para = ns.paragraphRange(for: NSRange(location: location, length: 0))
            let block = blockInfo(storage, in: para, view: view).block
            if block == .code {
                if codeStart == nil { codeStart = para.location }
            } else {
                if let runStart = codeStart {
                    drawGroupBackground(
                        charRange: NSRange(location: runStart, length: para.location - runStart),
                        origin: origin, color: theme.codeBg
                    )
                    codeStart = nil
                }
                if block == .math {
                    sawMath = true
                }
            }
            location = para.upperBound
        }
        if let runStart = codeStart {
            drawGroupBackground(
                charRange: NSRange(location: runStart, length: end - runStart),
                origin: origin, color: theme.codeBg
            )
        }
        if sawMath {
            let groups = mathVisualGroups(
                in: NSRange(location: start, length: end - start),
                storage: storage,
                view: view
            )
            for group in groups {
                let rendered = MainActor.assumeIsolated {
                    view.mathRender(at: group.range.location) != nil
                }
                if !rendered {
                    drawMathGroupBackground(
                        charRange: group.range,
                        origin: origin,
                        color: theme.codeBg
                    )
                }
            }
        }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard Thread.isMainThread, let view, let storage = textStorage, storage.length > 0 else { return }
        let (theme, markerSize, editorialStyle) = MainActor.assumeIsolated {
            (view.palette, view.bodyFont.pointSize, view.editorialWorkspaceStyle)
        }
        let ns = storage.string as NSString
        let shownChars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        drawWritingDiagnostics(forGlyphRange: glyphsToShow, at: origin, view: view)
        var cachedMathBadgeLocations: Set<Int>?

        var location = shownChars.location
        while location < min(shownChars.upperBound + 1, ns.length + 1) {
            let para = ns.paragraphRange(for: NSRange(location: min(location, ns.length), length: 0))
            defer { location = max(para.upperBound, location + 1) }
            let info = blockInfo(storage, in: para, view: view)
            guard info.block != .p else { continue }
            guard let rect = paragraphRect(charRange: para, origin: origin) else { continue }
            let firstLine = firstLineRect(charRange: para, origin: origin) ?? rect
            let indentOffset = CGFloat(info.indent) * 24

            switch info.block {
            case .quote:
                (editorialStyle ? theme.blue.withAlphaComponent(0.65) : theme.ink2).setFill()
                let barWidth: CGFloat = editorialStyle ? 2 : 3
                for level in 0 ... max(0, info.indent) {
                    let barX = rect.minX + CGFloat(level) * BlockTextView.quoteIndentStep
                    NSRect(x: barX, y: rect.minY + 2, width: barWidth, height: rect.height - 4)
                        .fill()
                }
            case .bullet:
                let bullets = ["•", "◦", "▪"]
                let symbol = bullets[max(0, info.indent) % bullets.count]
                draw(marker: symbol, color: theme.workspaceMuted, size: markerSize,
                     x: leftEdge(origin) + 8 + indentOffset, line: firstLine,
                     baseline: firstBaseline(charRange: para, line: firstLine))
            case .number:
                // Align list numerals with the active body font size and baseline.
                draw(marker: info.marker ?? "1.", color: theme.workspaceMuted, size: markerSize,
                     x: leftEdge(origin) + 6 + indentOffset, line: firstLine,
                     baseline: firstBaseline(charRange: para, line: firstLine))
            case .todo:
                // Center checkbox vertically on the active body font cap height.
                let centerY = firstBaseline(charRange: para, line: firstLine)
                    .map { $0 - PurloryFonts.serif(markerSize).capHeight / 2 } ?? firstLine.midY
                drawCheckbox(
                    checked: info.checked, theme: theme,
                    at: NSPoint(x: leftEdge(origin) + 4 + indentOffset, y: centerY - 8)
                )
            case .code:
                if let lang = info.codeLang, !lang.isEmpty {
                    let isFirstInRun: Bool = {
                        guard para.location > 0 else { return true }
                        let prev = ns.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
                        return blockInfo(storage, in: prev, view: view).block != .code
                    }()
                    if isFirstInRun {
                        let tag = NSAttributedString(
                            string: lang,
                            attributes: [
                                .font: PurloryFonts.mono(10), .foregroundColor: theme.workspaceMuted,
                                .kern: 0.4
                            ]
                        )
                        tag.draw(at: NSPoint(x: rect.maxX - tag.size().width - 12, y: rect.minY + 2))
                    }
                }
            case .divider:
                theme.sepStrong.setFill()
                NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: 1).fill()
            case .math:
                let paraLocation = para.location
                let mathRange = MainActor.assumeIsolated {
                    view.mathRender(at: paraLocation)?.range
                }
                if let mathRange {
                    if paraLocation == mathRange.location || NSLocationInRange(shownChars.location, para) {
                        let unionRect = mathContentRect(charRange: mathRange, origin: origin)
                            ?? paragraphRect(charRange: mathRange, origin: origin)
                            ?? rect
                        MainActor.assumeIsolated {
                            if let render = view.mathRender(at: paraLocation) {
                                Self.drawMath(render.image, in: render.equationRect(in: unionRect), theme: theme)
                                if let plot = render.plot {
                                    view.drawSavedPlot(plot, in: plot.rect(in: unionRect))
                                }
                            }
                        }
                    }
                } else {
                    let badgeLocations: Set<Int>
                    if let cached = cachedMathBadgeLocations {
                        badgeLocations = cached
                    } else {
                        let resolved = Set(
                            mathVisualGroups(in: shownChars, storage: storage, view: view)
                                .map(\.badgeParagraphLocation)
                        )
                        cachedMathBadgeLocations = resolved
                        badgeLocations = resolved
                    }
                    if badgeLocations.contains(para.location) {
                        let contentRect = mathContentRect(charRange: para, origin: origin) ?? firstLine
                        let tag = NSAttributedString(
                            string: "수식",
                            attributes: [
                                .font: PurloryFonts.ui(10), .foregroundColor: theme.workspaceMuted,
                                .kern: 0.6
                            ]
                        )
                        tag.draw(at: NSPoint(x: rect.maxX - tag.size().width - 12, y: contentRect.minY + 2))
                    }
                }
            case .image:
                let paraLocation = para.location
                let drewImage = MainActor.assumeIsolated { () -> Bool in
                    guard let render = view.mediaState.imageRenders.first(
                        where: { $0.range.location == paraLocation }
                    ) else { return false }
                    Self.drawImage(
                        render.image, in: render.imageArea(in: rect), display: render.size,
                        align: render.align, selected: render.selected, theme: theme
                    )
                    if let caption = render.caption {
                        let style = NSMutableParagraphStyle()
                        style.alignment = .center
                        style.lineBreakMode = .byTruncatingTail
                        let label = NSAttributedString(string: caption, attributes: [
                            .font: PurloryFonts.ui(11), .foregroundColor: theme.ink2, .paragraphStyle: style
                        ])
                        label.draw(in: NSRect(x: rect.minX, y: rect.maxY - 22, width: rect.width, height: 16))
                    }
                    return true
                }
                if !drewImage {
                    let tag = NSAttributedString(
                        string: "이미지",
                        attributes: [
                            .font: PurloryFonts.ui(10), .foregroundColor: theme.workspaceMuted,
                            .kern: 0.6
                        ]
                    )
                    tag.draw(at: NSPoint(x: rect.maxX - tag.size().width - 12, y: rect.minY + 6))
                }
            default:
                break
            }
        }
    }

    // MARK: 헬퍼

    /// 문단 좌측 기준선(들여쓰기 이전의 텍스트 시작 x).
    private func leftEdge(_ origin: NSPoint) -> CGFloat {
        guard let container = textContainers.first else { return origin.x }
        return origin.x + container.lineFragmentPadding
    }

    private func paragraphRect(charRange: NSRange, origin: NSPoint) -> NSRect? {
        guard let container = textContainers.first else { return nil }
        let range = charRange
        // 빈 문단(개행만)도 rect가 나오도록 개행 포함 그대로 사용.
        if range.length == 0 {
            guard let extra = extraLineRect(origin: origin) else { return nil }
            return extra
        }
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = boundingRect(forGlyphRange: glyphs, in: container)
        rect.origin.x += origin.x
        rect.origin.y += origin.y
        rect.size.width = container.size.width - container.lineFragmentPadding * 2
        rect.origin.x = origin.x + container.lineFragmentPadding
        return rect
    }

    private func firstLineRect(charRange: NSRange, origin: NSPoint) -> NSRect? {
        guard charRange.length > 0 else { return nil }
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        var effective = NSRange()
        var rect = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &effective)
        rect.origin.x += origin.x
        rect.origin.y += origin.y
        return rect
    }

    private func extraLineRect(origin: NSPoint) -> NSRect? {
        var rect = extraLineFragmentRect
        guard rect.height > 0 else { return nil }
        rect.origin.x += origin.x
        rect.origin.y += origin.y
        return rect
    }

    /// 첫 라인의 텍스트 베이스라인 y — 프래그먼트 중앙이 아니라 글리프
    /// 베이스라인(실측) 기준으로 마커를 놓아야 본문 글자와 높이가 맞는다.
    private func firstBaseline(charRange: NSRange, line: NSRect) -> CGFloat? {
        guard charRange.length > 0 else { return nil }
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        return line.minY + location(forGlyphAt: glyphs.location).y
    }

    private func draw(
        marker: String, color: NSColor, size: CGFloat,
        x: CGFloat, line: NSRect, baseline: CGFloat?
    ) {
        let font = PurloryFonts.serif(size)
        let attr = NSAttributedString(
            string: marker,
            attributes: [.font: font, .foregroundColor: color]
        )
        let y = baseline.map { $0 - font.ascender }
            ?? line.minY + (line.height - attr.size().height) / 2
        attr.draw(at: NSPoint(x: x, y: y))
    }

    /// 렌더된 LaTeX 이미지를 수식 문단 중앙에 그린다 (폭 초과 시 축소).
    /// 배경 박스는 문단 폭이 아니라 **수식 크기 + 사방 mathBoxMargin(10pt)** —
    /// 분수처럼 큰 수식이면 박스도 함께 커진다 (요구 5).
    private static func drawMath(_ image: NSImage, in target: NSRect, theme: PurloryTheme) {
        let box = target.insetBy(
            dx: -BlockTextView.mathBoxMargin, dy: -BlockTextView.mathBoxMargin
        )
        theme.codeBg.setFill()
        NSBezierPath(roundedRect: box, xRadius: 12, yRadius: 12).fill()
        image.draw(
            in: target, from: .zero, operation: .sourceOver, fraction: 1,
            respectFlipped: true, hints: nil
        )
    }

    /// 렌더된 이미지를 지정 크기(`display`)·정렬(`align`)로 그린다. 객체 선택 시엔
    /// 선택 테두리도 두른다 (요구 3). display는 뷰의 `imageDisplaySize`가 계산한 값.
    private static func drawImage(
        _ image: NSImage, in rect: NSRect, display: NSSize,
        align: String, selected: Bool, theme: PurloryTheme
    ) {
        guard display.width > 0, display.height > 0 else { return }
        // 줄 높이(=display 높이+여유)를 넘지 않게 안전하게 한 번 더 맞춘다.
        let box = rect.insetBy(dx: 8, dy: 6)
        let scale = min(box.width / display.width, box.height / display.height, 1)
        let size = NSSize(width: display.width * scale, height: display.height * scale)
        // 가로 정렬 — 좌/우는 살짝 안쪽(8pt)에서 시작한다.
        let x: CGFloat = switch align {
        case "left": box.minX
        case "right": box.maxX - size.width
        default: rect.midX - size.width / 2
        }
        let target = NSRect(
            x: x, y: rect.midY - size.height / 2, width: size.width, height: size.height
        )
        image.draw(
            in: target, from: .zero, operation: .sourceOver, fraction: 1,
            respectFlipped: true, hints: nil
        )
        // 선택 테두리·핸들은 ImageBoxOverlay(별도 뷰)가 그린다.
    }

    private func drawCheckbox(checked: Bool, theme: PurloryTheme, at point: NSPoint) {
        let box = NSRect(x: point.x, y: point.y, width: 16, height: 16)
        let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), xRadius: 5, yRadius: 5)
        path.lineWidth = 1.5
        if checked {
            theme.blue.setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            let configuration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)
                .applying(.init(paletteColors: [theme.blue.accessibleForeground()]))
            guard let check = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) else { return }
            let size = check.size
            check.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2,
                                  width: size.width, height: size.height), from: .zero,
                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            theme.ink3.setStroke()
            path.stroke()
        }
    }

    /// Returns the column-wide vertical bounds of the math source or rendered lines in `charRange`,
    /// using TextKit's `lineFragmentUsedRect` so outer `paragraphSpacingBefore` and trailing
    /// `paragraphSpacing` (including any reserved live-preview footer slot) are excluded cleanly.
    func mathContentRect(charRange: NSRange, origin: NSPoint) -> NSRect? {
        guard let container = textContainers.first, let storage = textStorage, charRange.length > 0 else {
            return nil
        }
        let clamped = NSIntersectionRange(charRange, NSRange(location: 0, length: storage.length))
        guard clamped.length > 0 else { return nil }
        let glyphs = glyphRange(forCharacterRange: clamped, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }

        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            guard used.height > 0 else { return }
            minY = min(minY, used.minY)
            maxY = max(maxY, used.maxY)
        }
        guard minY < maxY else { return nil }
        return NSRect(
            x: origin.x + container.lineFragmentPadding,
            y: origin.y + minY,
            width: container.size.width - container.lineFragmentPadding * 2,
            height: maxY - minY
        )
    }

    private func drawMathGroupBackground(
        charRange: NSRange,
        origin: NSPoint,
        color: NSColor
    ) {
        guard var rect = mathContentRect(charRange: charRange, origin: origin) else {
            return
        }
        rect = rect.insetBy(dx: 0, dy: -BlockTextView.mathBoxVerticalInset)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
    }

    private func drawGroupBackground(charRange: NSRange, origin: NSPoint, color: NSColor) {
        guard let container = textContainers.first, charRange.length > 0 else { return }
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return }
        var rect = boundingRect(forGlyphRange: glyphs, in: container)
        rect.origin.x = origin.x + container.lineFragmentPadding
        rect.origin.y += origin.y
        rect.size.width = container.size.width - container.lineFragmentPadding * 2
        rect = rect.insetBy(dx: 0, dy: -6)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
    }
}
