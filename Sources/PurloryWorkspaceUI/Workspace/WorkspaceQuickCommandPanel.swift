import AppKit
import Combine
import PurloryDocumentEngine
import PurloryIntelligence

/// Stitch screen 09 two-column Search & Command Palette (820×520, 26pt continuous radius,
/// live Noto Serif KR match preview pane, exact `palette-in` scale+opacity animation).
@MainActor final class WorkspaceQuickCommandPanel: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate,
    NSTableViewDataSource, NSTableViewDelegate {
    private(set) static var active: WorkspaceQuickCommandPanel?
    static var activeTheme: PurloryTheme? {
        active?.theme
    }

    let searchField = NSSearchField()
    private let table = WorkspaceCommandTable()
    private let surface = NSView()
    private let searchContainer = NSView()
    private let searchIcon = NSImageView()
    private let countLabel = NSTextField(labelWithString: "")
    private let escapeLabel = NSTextField(labelWithString: "ESC")
    private enum Scope: Int, CaseIterable {
        case currentDocument
        case project
        case commands

        var label: String {
            switch self {
            case .currentDocument: "현재 문서 \(CommandCatalog.Shortcut.find.label)"
            case .project: "프로젝트 \(CommandCatalog.Shortcut.projectSearch.label)"
            case .commands: "명령 \(CommandCatalog.Shortcut.palette.label)"
            }
        }
    }

    private let previewContainer = NSView()
    private let scopeWell = NSView()
    private var scopeButtons: [NSButton] = []
    private let orderLabel = NSTextField(labelWithString: "현재 문서 우선 정렬")
    private let prevButton = NSButton(title: "이전", target: nil, action: nil)
    private let nextButton = NSButton(title: "다음", target: nil, action: nil)
    private let previewEyebrow = NSTextField(labelWithString: "MATCH PREVIEW")
    private let previewTitle = NSTextField(labelWithString: "")
    private let previewBody = NSTextView()
    private let openButton = NSButton(title: "원문으로 이동 ↵", target: nil, action: nil)
    private let sideButton = NSButton(title: "옆에서 열기", target: nil, action: nil)
    private let returnButton = NSButton(title: "이전 위치로 복귀", target: nil, action: nil)
    private var scope: Scope = .project
    private let session: ProjectSession
    private let requests: ProjectEditorRequests
    private let inspection: ProjectSourceInspection
    private let token: ProjectSourceInspection.Token
    private let toggleTheme: () -> Void
    private var items: [WorkspaceCommandItem] = []
    private var monitors: [Any] = []
    private var subscriptions: Set<AnyCancellable> = []
    private var searchTask: Task<Void, Never>?
    private var searchGeneration: UInt64 = 0
    private var closing = false
    private(set) var theme: PurloryTheme
    private let backdrop = WorkspaceModalBackdrop()
    private let emptyLabel = NSTextField(labelWithString: "일치하는 장면이나 명령이 없습니다")

    @discardableResult static func present(
        session: ProjectSession,
        requests: ProjectEditorRequests,
        theme: PurloryTheme,
        palette: PaletteSettings = .shared,
        toggleTheme: @escaping () -> Void
    ) -> WorkspaceQuickCommandPanel? {
        guard requests.captureSourcePosition(in: session) != nil,
              let parent = requests.nativeEditor?.window else { return nil }
        active?.close()
        let inspection = ProjectSourceInspection(session: session)
        guard let token = inspection.capture() else { return nil }
        let panel = WorkspaceQuickCommandPanel(
            session: session,
            requests: requests,
            inspection: inspection,
            token: token,
            theme: theme,
            palette: palette,
            toggleTheme: toggleTheme
        )
        active = panel
        let width = min(880, max(540, parent.frame.width - 48))
        let height = min(580, max(380, parent.frame.height - 48))
        panel.window?.setContentSize(NSSize(width: width, height: height))
        panel.window?.setFrameOrigin(.init(x: parent.frame.midX - width / 2, y: parent.frame.midY - height / 2))
        panel.window?.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        panel.backdrop.show(over: parent, opacity: 0.12)
        if let window = panel.window { parent.addChildWindow(window, ordered: .above) }
        panel.window?.makeKeyAndOrderFront(nil)
        panel.window?.makeFirstResponder(panel.searchField)
        WorkspaceHTMLStyle.animatePaletteIn(panel.surface.layer)
        return panel
    }

    private init(session: ProjectSession, requests: ProjectEditorRequests, inspection: ProjectSourceInspection,
                 token: ProjectSourceInspection.Token, theme: PurloryTheme, palette: PaletteSettings,
                 toggleTheme: @escaping () -> Void) {
        self.theme = theme
        self.session = session
        self.requests = requests
        self.inspection = inspection
        self.token = token
        self.toggleTheme = toggleTheme
        let window = WorkspaceModalPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = "빠른 검색 및 명령"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = true
        super.init(window: window)
        window.delegate = self
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true

        surface.wantsLayer = true
        surface.layer?.cornerCurve = .continuous
        surface.layer?.cornerRadius = PurloryRadius.sheet
        surface.layer?.masksToBounds = true
        window.contentView = surface

        searchContainer.wantsLayer = true
        searchContainer.layer?.cornerCurve = .continuous
        searchContainer.layer?.cornerRadius = PurloryRadius.paper

        searchField.placeholderString = "장면, 인물, 원고 본문 검색 또는 명령 실행…"
        searchField.font = PurloryFonts.ui(13.5, weight: .regular)
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.maximumRecents = 0
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        (searchField.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        (searchField.cell as? NSSearchFieldCell)?.cancelButtonCell = nil
        searchField.setAccessibilityIdentifier("purlory.commands.query")
        searchField.setAccessibilityLabel("빠른 검색 및 명령")

        searchIcon.image = WorkspaceIcons.image("magnifyingglass", size: 15)
        countLabel.font = PurloryFonts.mono(10.5)
        escapeLabel.font = PurloryFonts.mono(9.5)

        table.addTableColumn(NSTableColumn(identifier: .init("command")))
        table.headerView = nil
        table.rowHeight = 52
        table.intercellSpacing = .init(width: 0, height: 3)
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.focusRingType = .none
        table.target = self
        table.action = #selector(activateSelected)
        table.setAccessibilityIdentifier("purlory.commands.results")
        table.hover = { [weak self] row in
            guard let self else { return }
            if table.selectedRow != row {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        emptyLabel.font = PurloryFonts.ui(12)
        emptyLabel.alignment = .center

        previewContainer.wantsLayer = true
        previewContainer.layer?.cornerCurve = .continuous
        previewContainer.layer?.cornerRadius = PurloryRadius.paper

        previewEyebrow.font = PurloryFonts.mono(9.5, weight: .medium)
        previewTitle.font = PurloryFonts.serif(22, weight: .semibold)
        previewTitle.lineBreakMode = .byTruncatingTail
        previewTitle.maximumNumberOfLines = 1

        previewBody.isEditable = false
        previewBody.isSelectable = true
        previewBody.drawsBackground = false
        previewBody.textContainerInset = .init(width: 0, height: 4)
        let previewScroll = NSScrollView()
        previewScroll.documentView = previewBody
        previewScroll.drawsBackground = false
        previewScroll.hasVerticalScroller = true
        previewScroll.autohidesScrollers = true

        for button in [returnButton, sideButton, openButton, prevButton, nextButton] {
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerCurve = .continuous
            button.layer?.cornerRadius = button === prevButton || button === nextButton ? 13 : 16
            button.font = PurloryFonts.ui(button === prevButton || button === nextButton ? 11 : 12, weight: .medium)
            button.target = self
        }
        returnButton.action = #selector(closePanel)
        sideButton.action = #selector(openSideBySide)
        openButton.action = #selector(activateSelected)
        prevButton.action = #selector(selectPreviousResult)
        nextButton.action = #selector(selectNextResult)

        // Stitch 09.png top-right segmented scope pills (현재 문서 / 프로젝트 / 명령).
        scopeWell.wantsLayer = true
        scopeWell.layer?.cornerCurve = .continuous
        scopeWell.layer?.cornerRadius = 15
        for mode in Scope.allCases {
            let button = NSButton(title: mode.label, target: self, action: #selector(selectScope(_:)))
            button.tag = mode.rawValue
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerCurve = .continuous
            button.layer?.cornerRadius = 12
            button.font = PurloryFonts.ui(10.5, weight: .medium)
            button.setAccessibilityIdentifier("purlory.commands.scope.\(mode.rawValue)")
            scopeButtons.append(button)
        }

        let scopeStack = NSStackView(views: scopeButtons)
        scopeStack.orientation = .horizontal
        scopeStack.spacing = 2
        scopeStack.translatesAutoresizingMaskIntoConstraints = false
        scopeWell.addSubview(scopeStack)

        let views: [NSView] = [
            searchContainer,
            searchIcon,
            searchField,
            countLabel,
            escapeLabel,
            scopeWell,
            scroll,
            prevButton,
            nextButton,
            emptyLabel,
            previewContainer,
            previewEyebrow,
            previewTitle,
            previewScroll,
            returnButton,
            sideButton,
            openButton
        ]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        surface.addSubview(searchContainer)
        searchContainer.addSubview(searchIcon)
        searchContainer.addSubview(searchField)
        searchContainer.addSubview(countLabel)
        searchContainer.addSubview(escapeLabel)
        surface.addSubview(scopeWell)
        surface.addSubview(scroll)
        orderLabel.translatesAutoresizingMaskIntoConstraints = false
        orderLabel.font = PurloryFonts.ui(10.5)
        surface.addSubview(orderLabel)
        surface.addSubview(prevButton)
        surface.addSubview(nextButton)
        surface.addSubview(emptyLabel)
        surface.addSubview(previewContainer)
        previewContainer.addSubview(previewEyebrow)
        previewContainer.addSubview(previewTitle)
        previewContainer.addSubview(previewScroll)
        previewContainer.addSubview(returnButton)
        previewContainer.addSubview(sideButton)
        previewContainer.addSubview(openButton)

        NSLayoutConstraint.activate([
            searchContainer.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 15),
            searchContainer.trailingAnchor.constraint(equalTo: scopeWell.leadingAnchor, constant: -10),
            searchContainer.topAnchor.constraint(equalTo: surface.topAnchor, constant: 15),
            searchContainer.heightAnchor.constraint(equalToConstant: 42),

            scopeWell.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -15),
            scopeWell.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            scopeWell.heightAnchor.constraint(equalToConstant: 32),

            scopeStack.leadingAnchor.constraint(equalTo: scopeWell.leadingAnchor, constant: 3),
            scopeStack.trailingAnchor.constraint(equalTo: scopeWell.trailingAnchor, constant: -3),
            scopeStack.topAnchor.constraint(equalTo: scopeWell.topAnchor, constant: 3),
            scopeStack.bottomAnchor.constraint(equalTo: scopeWell.bottomAnchor, constant: -3),

            searchIcon.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 14),
            searchIcon.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 16),
            searchIcon.heightAnchor.constraint(equalToConstant: 16),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchField.trailingAnchor.constraint(equalTo: countLabel.leadingAnchor, constant: -10),

            countLabel.trailingAnchor.constraint(equalTo: escapeLabel.leadingAnchor, constant: -10),
            countLabel.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),

            escapeLabel.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -14),
            escapeLabel.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),

            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 15),
            scroll.topAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: prevButton.topAnchor, constant: -10),
            scroll.widthAnchor.constraint(equalTo: surface.widthAnchor, multiplier: 0.41, constant: -12.3),

            orderLabel.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            orderLabel.centerYAnchor.constraint(equalTo: prevButton.centerYAnchor),
            orderLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nextButton.trailingAnchor, constant: 4),
            prevButton.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            prevButton.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -15),
            prevButton.widthAnchor.constraint(equalToConstant: 48),
            prevButton.heightAnchor.constraint(equalToConstant: 26),

            nextButton.leadingAnchor.constraint(equalTo: prevButton.trailingAnchor, constant: 6),
            nextButton.centerYAnchor.constraint(equalTo: prevButton.centerYAnchor),
            nextButton.widthAnchor.constraint(equalToConstant: 48),
            nextButton.heightAnchor.constraint(equalToConstant: 26),

            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 32),

            previewContainer.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 12),
            previewContainer.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -15),
            previewContainer.topAnchor.constraint(equalTo: scroll.topAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -15),

            previewEyebrow.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 21),
            previewEyebrow.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -21),
            previewEyebrow.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 19),

            previewTitle.leadingAnchor.constraint(equalTo: previewEyebrow.leadingAnchor),
            previewTitle.trailingAnchor.constraint(equalTo: previewEyebrow.trailingAnchor),
            previewTitle.topAnchor.constraint(equalTo: previewEyebrow.bottomAnchor, constant: 6),

            previewScroll.leadingAnchor.constraint(equalTo: previewEyebrow.leadingAnchor),
            previewScroll.trailingAnchor.constraint(equalTo: previewEyebrow.trailingAnchor),
            previewScroll.topAnchor.constraint(equalTo: previewTitle.bottomAnchor, constant: 14),
            previewScroll.bottomAnchor.constraint(equalTo: openButton.topAnchor, constant: -14),

            returnButton.leadingAnchor.constraint(equalTo: previewEyebrow.leadingAnchor),
            returnButton.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -19),
            returnButton.heightAnchor.constraint(equalToConstant: 32),
            returnButton.widthAnchor.constraint(equalToConstant: 112),

            openButton.trailingAnchor.constraint(equalTo: previewEyebrow.trailingAnchor),
            openButton.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -19),
            openButton.heightAnchor.constraint(equalToConstant: 32),
            openButton.widthAnchor.constraint(equalToConstant: 118),

            sideButton.trailingAnchor.constraint(equalTo: openButton.leadingAnchor, constant: -8),
            sideButton.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -19),
            sideButton.heightAnchor.constraint(equalToConstant: 32),
            sideButton.widthAnchor.constraint(equalToConstant: 86)
        ])

        applyTheme(theme)
        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown],
            handler: { [weak self] event in
                guard let self, let window = self.window else { return event }
                if event.type == .keyDown {
                    guard event.window === window, event.keyCode == 53,
                          event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
                          window.attachedSheet == nil, NSApp.modalWindow == nil,
                          (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
                    if !event.isARepeat { self.close() }
                    return nil
                }
                guard event.window !== window else { return event }
                self.close()
                return nil
            }
        ) { monitors.append(monitor) }
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification).sink { [weak self] notification in
            guard let self, let parent = notification.object as? NSWindow,
                  parent === self.window?.parent else { return }
            close()
        }.store(in: &subscriptions)
        Publishers.CombineLatest4(palette.$preset, palette.$enabled, palette.$light, palette.$dark)
            .dropFirst()
            .sink { [weak self] preset, enabled, light, dark in
                guard let self, !self.closing else { return }
                let resolved = enabled
                    ? PurloryTheme.of(self.theme.isDark ? .dark : .light, palette: self.theme.isDark ? dark : light)
                    : PurloryTheme.of(self.theme.isDark ? .dark : .light, preset: preset)
                applyTheme(resolved)
            }
            .store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak self] _ in
                guard let self, !self.closing else { return }
                applyTheme(self.theme)
            }
            .store(in: &subscriptions)
        session.activeProjectChanges.dropFirst().sink { [weak self] _ in self?.close() }.store(in: &subscriptions)
        reload()
    }

    required init?(coder: NSCoder) {
        nil
    }

    private func applyTheme(_ next: PurloryTheme) {
        theme = next
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let secondaryInk = next.panelSecondaryInk(increaseContrast: increaseContrast)
        window?.appearance = NSAppearance(named: next.isDark ? .darkAqua : .aqua)
        surface.layer?.backgroundColor = next.pill.withAlphaComponent(1).cgColor
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = (increaseContrast ? next.ink.withAlphaComponent(0.32) : next.frameRim).cgColor
        searchContainer.layer?.backgroundColor = next.chip.cgColor
        scopeWell.layer?.backgroundColor = next.chip.cgColor
        refreshScopeButtons()
        previewContainer.layer?.backgroundColor = next.editorSurface.withAlphaComponent(1).cgColor
        searchField.textColor = next.ink
        searchIcon.contentTintColor = secondaryInk
        countLabel.textColor = secondaryInk
        escapeLabel.textColor = secondaryInk
        emptyLabel.textColor = secondaryInk
        orderLabel.textColor = secondaryInk
        previewEyebrow.textColor = secondaryInk
        previewTitle.textColor = next.ink
        prevButton.layer?.backgroundColor = next.hover.cgColor
        prevButton.attributedTitle = NSAttributedString(
            string: "이전",
            attributes: [.font: PurloryFonts.ui(11, weight: .medium), .foregroundColor: next.ink2]
        )
        nextButton.layer?.backgroundColor = next.hover.cgColor
        nextButton.attributedTitle = NSAttributedString(
            string: "다음",
            attributes: [.font: PurloryFonts.ui(11, weight: .medium), .foregroundColor: next.ink2]
        )
        returnButton.layer?.backgroundColor = next.hover.cgColor
        returnButton.attributedTitle = NSAttributedString(
            string: "이전 위치로 복귀",
            attributes: [.font: PurloryFonts.ui(11.5, weight: .medium), .foregroundColor: next.ink2]
        )
        sideButton.layer?.backgroundColor = next.hover.cgColor
        sideButton.attributedTitle = NSAttributedString(
            string: "옆에서 열기",
            attributes: [.font: PurloryFonts.ui(11.5, weight: .medium), .foregroundColor: next.ink]
        )
        openButton.layer?.backgroundColor = next.blue.cgColor
        openButton.attributedTitle = NSAttributedString(
            string: "원문으로 이동 ↵",
            attributes: [
                .font: PurloryFonts.ui(11.5, weight: .semibold),
                .foregroundColor: next.blue.accessibleForeground()
            ]
        )
        let selected = table.selectedRowIndexes
        table.reloadData()
        if !selected.isEmpty { table.selectRowIndexes(selected, byExtendingSelection: false) }
        updatePreview()
    }

    private func updatePreview() {
        guard items.indices.contains(table.selectedRow) else {
            previewEyebrow.stringValue = "MATCH PREVIEW"
            previewTitle.stringValue = "항목을 선택해 주세요"
            previewBody.textStorage?.setAttributedString(NSAttributedString(string: ""))
            sideButton.isHidden = true
            return
        }
        let item = items[table.selectedRow]
        previewEyebrow.stringValue = "MATCH PREVIEW · \(item.kind.rawValue)"
        previewTitle.stringValue = item.title
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let text: String
        var canOpenSide = false
        switch item.action {
        case .document(let id):
            text = session.document(id)?.body ?? item.detail
            canOpenSide = true
        case .source(let ref):
            text = ref.evidence.quote
            canOpenSide = true
        default:
            text = item.detail
        }
        sideButton.isHidden = !canOpenSide
        let snippet = String(text.prefix(1200))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 8
        let attr = NSMutableAttributedString(string: snippet, attributes: [
            .font: PurloryFonts.serif(14.5),
            .foregroundColor: theme.ink,
            .paragraphStyle: paragraph
        ])
        if !query.isEmpty {
            let ns = snippet as NSString
            var searchRange = NSRange(location: 0, length: ns.length)
            while searchRange.length > 0 {
                let found = ns.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
                if found.location == NSNotFound { break }
                attr.addAttributes([
                    .backgroundColor: theme.activeBg,
                    .foregroundColor: theme.selectedRowInk
                ], range: found)
                let nextLoc = found.location + max(1, found.length)
                searchRange = NSRange(location: nextLoc, length: max(0, ns.length - nextLoc))
            }
        }
        previewBody.textStorage?.setAttributedString(attr)
        previewBody.scrollToBeginningOfDocument(nil)
        WorkspaceHTMLStyle.animateInkIn(previewBody.layer)
    }

    private func reload() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        guard let project = session.activeProject else { return }
        let query = searchField.stringValue
        let typewriter = requests.spatialWorkspace?.typewriter == true
        let focus = requests.spatialWorkspace?.focusDimming == true
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let totalUTF16 = project.documents.reduce(0) { $0 + $1.source.utf16Length }

        if trimmed.isEmpty || totalUTF16 <= 32768 {
            applyItems(WorkspaceCommandSearch.items(
                in: project,
                query: query,
                typewriter: typewriter,
                focus: focus
            ))
            return
        }

        let immediate = WorkspaceCommandSearch.items(
            in: project,
            query: query,
            typewriter: typewriter,
            focus: focus,
            includeSources: false
        )
        applyItems(immediate)

        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            let resolved = WorkspaceCommandSearch.items(
                in: project,
                query: query,
                typewriter: typewriter,
                focus: focus,
                includeSources: true,
                allowCancellation: true
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, !self.closing, self.searchGeneration == generation,
                      self.inspection.isCurrent(self.token, in: self.session) else { return }
                self.searchTask = nil
                self.applyItems(resolved)
            }
        }
    }

    private func refreshScopeButtons() {
        for (index, button) in scopeButtons.enumerated() {
            let active = index == scope.rawValue
            let title = Scope.allCases[index].label
            button.layer?.backgroundColor = active ? theme.activeBg.cgColor : NSColor.clear.cgColor
            button.attributedTitle = NSAttributedString(string: "  \(title)  ", attributes: [
                .font: PurloryFonts.ui(10.5, weight: active ? .semibold : .medium),
                .foregroundColor: active ? theme.selectedRowInk : theme.ink2
            ])
        }
    }

    @objc private func selectScope(_ sender: NSButton) {
        guard let next = Scope(rawValue: sender.tag) else { return }
        scope = next
        refreshScopeButtons()
        reload()
    }

    @objc private func selectPreviousResult() {
        guard !items.isEmpty else { return }
        let row = (table.selectedRow - 1 + items.count) % items.count
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        updatePreview()
    }

    @objc private func selectNextResult() {
        guard !items.isEmpty else { return }
        let row = (table.selectedRow + 1) % items.count
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        updatePreview()
    }

    private func filterByScope(_ newItems: [WorkspaceCommandItem]) -> [WorkspaceCommandItem] {
        switch scope {
        case .project:
            guard let id = session.selectedDocumentID, !searchField.stringValue.isEmpty else { return newItems }
            func current(_ item: WorkspaceCommandItem) -> Bool {
                switch item.action {
                case .document(let key), .character(let key, _): key == id
                case .source(let reference): reference.key.documentID == id
                default: false
                }
            }
            return newItems.filter(current) + newItems.filter { !current($0) }
        case .currentDocument:
            guard let selectedID = session.selectedDocumentID else { return newItems }
            return newItems.filter { item in
                switch item.action {
                case .document(let id): id == selectedID
                case .source(let ref): ref.key.documentID == selectedID
                case .character(let id, _): id == selectedID
                default: false
                }
            }
        case .commands:
            return newItems.filter { item in
                switch item.action {
                case .typewriter, .focus, .openAll, .theme, .tool: true
                default: false
                }
            }
        }
    }

    private func applyItems(_ newItems: [WorkspaceCommandItem]) {
        let filtered = filterByScope(newItems)
        orderLabel.isHidden = scope != .project || searchField.stringValue.isEmpty
        items = filtered
        countLabel.stringValue = "\(filtered.count)건"
        table.reloadData()
        emptyLabel.isHidden = !items.isEmpty
        if !items.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        updatePreview()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        table.enumerateAvailableRowViews { [self] row, index in
            let cell = row.view(atColumn: 0) as? NSView
            let icon = cell?.subviews.first { $0 is NSImageView } as? NSImageView
            icon?.contentTintColor = index == table.selectedRow ? theme.selectedRowInk : theme.panelSecondaryInk()
        }
        updatePreview()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (searchField.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        reload()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): close()
            return true
        case #selector(NSResponder.insertNewline(_:)): activateSelected()
            return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !items.isEmpty else { return true }
            let delta = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let row = (table.selectedRow + delta + items.count) % items.count
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
            updatePreview()
            return true
        default: return false
        }
    }

    @objc private func closePanel() {
        close()
    }

    @objc private func openSideBySide() {
        guard items.indices.contains(table.selectedRow) else { return }
        switch items[table.selectedRow].action {
        case .document(let id):
            close()
            if let model = requests.spatialWorkspace {
                ProjectNavigatorActions.openBeside(id, in: session, model: model)
            }
        case .source(let ref):
            guard requests.jump(to: ref, inspection: inspection, token: token, in: session) else { return }
            close()
        default:
            activateSelected()
        }
    }

    @objc private func activateSelected() {
        if let pending = searchTask {
            pending.cancel()
            searchTask = nil
            searchGeneration &+= 1
            if let project = session.activeProject {
                applyItems(WorkspaceCommandSearch.items(
                    in: project,
                    query: searchField.stringValue,
                    typewriter: requests.spatialWorkspace?.typewriter == true,
                    focus: requests.spatialWorkspace?.focusDimming == true
                ))
            }
        }
        guard inspection.isCurrent(token, in: session), items.indices.contains(table.selectedRow),
              (searchField.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let action = items[table.selectedRow].action
        switch action {
        case .typewriter: requests.spatialWorkspace?.typewriter.toggle()
        case .focus: requests.spatialWorkspace?.toggleWritingFocus()
        case .openAll: requests.spatialWorkspace?.openAll()
        case .theme: toggleTheme()
        case .tool(let tile):
            if tile == .search { requests.spatialWorkspace?.openSearch(scope: .document) }
            else if tile == .inspector { requests.spatialWorkspace?.openPouchTools() }
            else if requests.spatialWorkspace?.layout
                .contains(tile) == false { requests.spatialWorkspace?.toggle(tile) }
        case .document(let id): session.selectDocument(id)
            requests.spatialWorkspace?.open(id)
        case .character(let id, let card):
            session.selectDocument(id)
            if let project = session.activeProject, let document = session.document(id),
               let record = try? WriterDocumentData.decode(
                   project.userData[WriterDocumentData.key(for: id)],
                   documentID: id
               ).characters.first(where: { $0.id == card }),
               !record.name.isEmpty {
                let body = document.body as NSString, match = (document.body as NSString).range(of: record.name)
                if match.location != NSNotFound {
                    let paragraph = body.paragraphRange(for: match)
                    if let reference = OriginalSourceReference.exact(
                        .init(documentID: id, quote: body.substring(with: paragraph), utf16Hint: paragraph.location),
                        in: project
                    ),
                        let current = inspection.capture() {
                        _ = requests.jump(to: reference, inspection: inspection, token: current, in: session)
                    }
                }
            }
        case .source(let reference):
            guard requests.jump(to: reference, inspection: inspection, token: token, in: session) else { return }
        }
        close()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        let title = NSTextField(labelWithString: item.title), detail = NSTextField(labelWithString: item.detail)
        let symbol = switch item.action {
        case .document, .source: "doc.text"
        case .character: "person.2"
        case .typewriter: "text.line.first.and.arrowtriangle.forward"
        case .focus: "viewfinder"
        case .openAll: "rectangle.split.2x1"
        case .theme: "circle.lefthalf.filled"
        case .tool: "sidebar.right"
        }
        let kind = WorkspaceCommandIcon()
        kind.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.kind.rawValue)
        kind.setAccessibilityLabel(item.kind.rawValue)
        kind.contentTintColor = row == tableView.selectedRow ? theme.selectedRowInk : theme.panelSecondaryInk()
        kind.imageScaling = .scaleProportionallyUpOrDown
        let secondaryInk = theme.panelSecondaryInk()
        title.font = PurloryFonts.ui(12.5, weight: .semibold)
        title.textColor = theme.ink
        detail.font = PurloryFonts.ui(11)
        detail.textColor = secondaryInk
        for field in [title, detail] {
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        let rowView = NSView()
        for view in [kind, labels] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rowView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            kind.leadingAnchor.constraint(equalTo: rowView.leadingAnchor, constant: 12),
            kind.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),
            kind.widthAnchor.constraint(equalToConstant: 16),
            kind.heightAnchor.constraint(equalToConstant: 16),
            labels.leadingAnchor.constraint(equalTo: kind.trailingAnchor, constant: 10),
            labels.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),
            labels.trailingAnchor.constraint(equalTo: rowView.trailingAnchor, constant: -10)
        ])
        return rowView
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = WorkspaceCommandRow()
        view.tint = theme.activeBg
        return view
    }

    override func close() {
        if !closing { window?.close() }
    }

    func windowWillClose(_ notification: Notification) {
        guard !closing else { return }
        closing = true
        searchGeneration &+= 1
        searchTask?.cancel()
        searchTask = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        subscriptions.removeAll()
        backdrop.close()
        if let window { window.parent?.removeChildWindow(window) }
        if Self.active === self { Self.active = nil }
        requests.focusEditor()
    }
}

@MainActor private final class WorkspaceCommandTable: NSTableView {
    var hover: ((Int) -> Void)?
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        super.updateTrackingAreas()
        addTrackingArea(.init(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 { hover?(row) }
    }
}

/// Keep every result icon in the same 16 pt box regardless of SF Symbol alignment margins.
@MainActor private final class WorkspaceCommandIcon: NSImageView {
    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsetsZero
    }
}

@MainActor private final class WorkspaceCommandRow: NSTableRowView {
    var tint = NSColor.clear
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        tint.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14)
            .fill()
    }
}
