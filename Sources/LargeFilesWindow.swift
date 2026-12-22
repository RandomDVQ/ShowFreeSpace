import AppKit

@MainActor
final class LargeFilesWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "Поиск ещё не запущен.")
    private let filter = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rescan = NSButton(title: "Повторить поиск", target: nil, action: nil)
    private let stop = NSButton(title: "Отменить поиск", target: nil, action: nil)
    private let reveal = NSButton(title: "Показать в Finder", target: nil, action: nil)
    private let trash = NSButton(title: "В Корзину…", target: nil, action: nil)
    private var allRows: [LargeFile] = []
    private var rows: [LargeFile] = []
    private var worker: Task<LargeFileInventory, Error>?
    private var generation = UUID()
    private var moving = false

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 500),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Крупные файлы · ShowFreeSpace"
        window.minSize = NSSize(width: 720, height: 330)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        configure(window)
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ window: NSWindow) {
        for (button, action) in [(rescan, #selector(scanAgain)),
                                 (stop, #selector(cancelScan)), (reveal, #selector(revealSelection)),
                                 (trash, #selector(confirmTrash))] {
            button.target = self
            button.action = action
        }
        filter.addItems(withTitles: ["Все типы"] + FileKind.allCases.map(\.rawValue))
        filter.target = self
        filter.action = #selector(applyFilter)
        filter.setAccessibilityLabel("Фильтр по типу")
        trash.hasDestructiveAction = true
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.doubleAction = #selector(revealSelection)
        table.target = self
        table.setAccessibilityLabel("Крупные файлы")
        for (id, name, width) in [("name", "Имя", 235.0), ("type", "Тип", 140.0), ("size", "На диске", 98.0),
                                  ("date", "Изменён", 110.0), ("path", "Папка", 430.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = name
            column.width = width
            column.minWidth = min(75, width)
            table.addTableColumn(column)
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        let header = NSStackView(views: [rescan, stop, filter])
        let hint = NSTextField(labelWithString: "Домашняя папка и подключённые локальные диски. От 100 МБ на диске; тип определяется по имени и пути.")
        hint.textColor = .secondaryLabelColor
        let footer = NSStackView(views: [reveal, trash])
        let content = NSView()
        window.contentView = content
        for v in [header, hint, scroll, status, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        status.lineBreakMode = .byTruncatingTail
        hint.lineBreakMode = .byTruncatingTail
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            hint.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            hint.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 9),
            status.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            footer.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 10),
            footer.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
        updateButtons()
    }

    func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if worker == nil && allRows.isEmpty && !moving { scanAgain() }
    }

    @objc private func scanAgain() {
        cancelScan()
        allRows = []
        applyFilter()
        let current = UUID()
        generation = current
        status.stringValue = "Поиск крупных файлов…"
        status.toolTip = nil
        let task = Task.detached(priority: .utility) { try LargeFileScanner.inventory() }
        worker = task
        updateButtons()
        Task { [weak self] in
            let result = await task.result
            guard let self, self.generation == current else { return }
            self.worker = nil
            switch result {
            case .success(let found): self.display(found)
            case .failure(let error):
                self.status.stringValue = (error as? CancellationError) != nil ? "Поиск отменён." : error.localizedDescription
            }
            self.updateButtons()
        }
    }

    private func display(_ found: LargeFileInventory) {
        allRows = found.files
        applyFilter()
        let count = found.matches == allRows.count ? "Найдено: \(found.matches)" : "В списке \(allRows.count) самых крупных из \(found.matches)"
        let errors = found.unreadable > 0 ? " · Нет доступа / ошибки: \(found.unreadable)" : ""
        status.stringValue = "\(count) · Областей поиска: \(found.folders)\(errors)"
        status.toolTip = "Сетевые диски, системные тома и содержимое пакетов не сканируются. Облачные и служебные файлы доступны только для просмотра."
    }

    @objc private func applyFilter() {
        table.deselectAll(nil)
        let at = filter.indexOfSelectedItem
        rows = (at > 0 && at <= FileKind.allCases.count)
            ? allRows.filter { $0.kind == FileKind.allCases[at - 1] } : allRows
        table.reloadData()
        updateButtons()
    }

    @objc private func cancelScan() {
        if let worker {
            generation = UUID()
            worker.cancel()
            self.worker = nil
            status.stringValue = "Поиск отменён."
        }
        updateButtons()
    }

    private func updateButtons() {
        filter.isEnabled = !moving && worker == nil && !allRows.isEmpty
        rescan.isEnabled = worker == nil && !moving
        stop.isEnabled = worker != nil
        reveal.isEnabled = !table.selectedRowIndexes.isEmpty && !moving
        trash.isEnabled = reveal.isEnabled && worker == nil && selection().allSatisfy { $0.trashScope != nil }
        trash.toolTip = reveal.isEnabled && !trash.isEnabled ? "В выборе есть файлы, доступные только для просмотра." : nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let id = column?.identifier.rawValue else { return nil }
        let file = rows[row]
        let value: String
        switch id {
        case "name": value = file.url.lastPathComponent
        case "type": value = file.kind.rawValue
        case "size": value = ByteCountFormatter.string(fromByteCount: Int64(clamping: file.allocatedBytes), countStyle: .file)
        case "date": value = DateFormatter.localizedString(from: file.modified, dateStyle: .short, timeStyle: .none)
        default: value = file.url.deletingLastPathComponent().path
        }
        let cell = NSTextField(labelWithString: value)
        cell.lineBreakMode = .byTruncatingMiddle
        cell.toolTip = value
        return cell
    }

    private func selection() -> [LargeFile] {
        table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
    }

    @objc private func revealSelection() {
        let items = selection()
        if !items.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url)) }
    }

    @objc private func confirmTrash() {
        let items = selection()
        guard let window, !items.isEmpty, items.allSatisfy({ $0.trashScope != nil }), worker == nil, !moving else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Перенести выбранные файлы в Корзину?"
        let sample = items.prefix(5).map { $0.url.path }.joined(separator: "\n")
        let rest = items.count > 5 ? "\nИ ещё: \(items.count - 5)" : ""
        alert.informativeText = "Выбрано: \(items.count).\n\(sample)\(rest)\n\nКорзина не будет очищена."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "В Корзину").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.trash(items) }
        }
    }

    private func trash(_ items: [LargeFile]) {
        moving = true
        status.stringValue = "Перенос выбранных файлов…"
        updateButtons()
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                var done: Set<URL> = []
                var denied: [String] = []
                for item in items {
                    do {
                        guard let scope = item.trashScope else { throw ScanError.changed }
                        try LargeFileScanner.moveToTrash(item, in: scope)
                        done.insert(item.url)
                    }
                    catch { denied.append("\(item.url.lastPathComponent): \(error.localizedDescription)") }
                }
                return (done, denied)
            }.value
            guard let self else { return }
            self.moving = false
            self.allRows.removeAll { result.0.contains($0.url) }
            self.applyFilter()
            self.status.stringValue = "В Корзине: \(result.0.count) · Пропущено: \(result.1.count). Корзина не очищена."
            self.status.toolTip = result.1.isEmpty ? self.status.stringValue : result.1.joined(separator: "\n")
            self.updateButtons()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !moving }

    func windowWillClose(_ notification: Notification) {
        cancelScan()
        allRows = []
        filter.selectItem(at: 0)
        applyFilter()
        status.stringValue = "Поиск ещё не запущен."
        status.toolTip = nil
        updateButtons()
    }
}
