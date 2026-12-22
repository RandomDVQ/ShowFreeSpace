import AppKit

@main
struct LargeFilesWindowTests {
    @MainActor static func main() {
        _ = NSApplication.shared
        let controller = LargeFilesWindow()
        guard let window = controller.window, let root = window.contentView else {
            preconditionFailure("Window did not initialize")
        }
        root.layoutSubtreeIfNeeded()
        let buttons = root.subviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
        for title in ["Повторить поиск", "Отменить поиск", "Показать в Finder", "В Корзину…"] {
            precondition(buttons.filter { $0.title == title }.count == 1, title)
        }
        precondition(buttons.first { $0.title == "Повторить поиск" }?.isEnabled == true)
        precondition(buttons.first { $0.title == "В Корзину…" }?.isEnabled == false)
        guard let scroll = root.subviews.compactMap({ $0 as? NSScrollView }).first,
              let table = scroll.documentView as? NSTableView else {
            preconditionFailure("Missing result table")
        }
        precondition(table.tableColumns.map(\.title) == ["Имя", "Тип", "На диске", "Изменён", "Папка"])
        precondition(table.numberOfRows == 0 && scroll.frame.height > 100)
        print("OK: окно, таблица и кнопки; перенос заблокирован без выбора файла")
    }
}
