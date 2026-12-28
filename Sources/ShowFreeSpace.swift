import AppKit
import Darwin
import Dispatch
import ServiceManagement
import UserNotifications
import OSLog

@MainActor
final class ShowFreeSpace: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private static let refreshInterval: TimeInterval = 30
    private var item: NSStatusItem!
    private let menu = NSMenu()
    private static let showUnitsKey = "showCapacityUnits"
    private var showUnits: Bool { UserDefaults.standard.bool(forKey: Self.showUnitsKey) }
    private lazy var refreshItem = action("Обновить", #selector(refreshNow), tip: "Обновить данные о доступном месте на диске и оперативной памяти.")
    private lazy var unitsItem = action("Показывать размерность", #selector(toggleUnits), tip: "Показывать обозначение «ГБ» рядом с обоими показателями.")
    private lazy var updateItem = action("Проверить обновления", #selector(checkForUpdates), tip: "Проверить наличие новой версии на GitHub и предложить её скачать.")
    private var checkingUpdates = false
    private lazy var purgeItem = action("Запустить Purge", #selector(openPurge), tip: "Открыть Purge для очистки диска.")
    private var displayedDiskPressure: DiskPressure?
    private var lastReading: StatusReading?
    private var lastPressure: MemoryPressure?
    private let login = NSMenuItem(title: "Запускать при входе", action: nil, keyEquivalent: "")
    private var timer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var lastPressureEvent: MemoryPressure?
    private var wakeObserver: NSObjectProtocol?
    private var loginError: String?
    private let service = SMAppService.mainApp
    private var largeFiles: LargeFilesWindow?
    private var restartingMonitor = false
    private let displaySleep = DisplaySleepController()
    private var idleDisplayPolicy = IdleDisplayPolicy()
    private var foregroundVideoGuard = ForegroundVideoGuard()
    private var idleDisplayTimer: Timer?
    private let idleDisplayItem = NSMenuItem(title: "Гасить экран через: Отключено", action: nil, keyEquivalent: "")
    private var relievingMemory = false
    private lazy var memoryReliefItem = action("Освободить память", #selector(relieveMemory),
        tip: "Освободить файловый кэш в оперативной памяти. Не завершает приложения и не принуждает систему к свопу; может потребоваться подтверждение администратора.")
    private var externalState = ExternalDiskMenuState()
    // v1 could be polluted by repeated ejects of already-unmounted enclosures.
    private static let ejectAverageKey = "externalDiskEjectionAverageSecondsV2"
    private let ejectLogger = Logger(subsystem: "local.ShowFreeSpace", category: "ExternalDisks")
    private var ejectAverage: TimeInterval? {
        EjectionTiming.valid(UserDefaults.standard.object(forKey: Self.ejectAverageKey) as? Double)
    }
    private var ejectionTimer: Timer?
    private var externalMenuItems: [NSMenuItem] = []
    private var diskObservers: [NSObjectProtocol] = []
    private var diskScanGeneration = 0
    private let diskScanQueue = DispatchQueue(label: "local.ShowFreeSpace.disk-scan", qos: .userInitiated)
    private let diskEjectQueue = DispatchQueue(label: "local.ShowFreeSpace.disk-eject", qos: .userInitiated, attributes: .concurrent)

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = DiskPressure.diskIcon(for: nil)
            button.imagePosition = .imageLeft
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        configureMenu()
        item.menu = menu
        configureIdleDisplayTimer()
        UNUserNotificationCenter.current().delegate = self
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            diskObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.scanExternalDisks() }
            })
        }
        scanExternalDisks()

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical],
                                                             queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let event = self.pressureSource?.data else { return }
            if event.contains(.critical) { self.lastPressureEvent = .critical }
            else if event.contains(.warning) { self.lastPressureEvent = .warning }
            else if event.contains(.normal) { self.lastPressureEvent = .normal }
            self.refresh()
        }
        pressureSource = source
        source.resume()
        refresh()
        let timer = Timer(timeInterval: Self.refreshInterval, target: self,
                          selector: #selector(refreshNow), userInfo: nil, repeats: true)
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }

        // Explicit one-time setup; ordinary launches never reenable a disabled login item.
        if CommandLine.arguments.contains("--enable-login"),
           service.status == .notRegistered || service.status == .notFound {
            do { try service.register() }
            catch { loginError = error.localizedDescription }
        }
        updateLoginMenu()
        audit("login=\(service.status.rawValue) error=\(loginError ?? "none")")
        if CommandLine.arguments.contains("--restart-activity-monitor") { restartActivityMonitor() }
    }

    private func configureMenu() {
        menu.delegate = self
        menu.autoenablesItems = false
        UserDefaults.standard.register(defaults: [Self.showUnitsKey: false, IdleDisplayDelay.defaultsKey: 0])
        menu.addItem(refreshItem)
        menu.addItem(action("Крупные файлы…", #selector(showLargeFiles), tip: "Найти крупные локальные файлы и посмотреть, что занимает место на диске."))
        let displayOff = action("Выключить монитор (работа продолжается)", #selector(turnOffDisplay),
                                tip: "Погасить экран, оставив Mac активным. Клавиша или движение мыши включает экран.")
        menu.addItem(displayOff)
        menu.addItem(memoryReliefItem)
        menu.addItem(.separator())
        menu.addItem(purgeItem)
        updatePurgeMenu()
        menu.addItem(action("Перезапустить Мониторинг системы", #selector(restartActivityMonitor), tip: "Закрыть текущий экземпляр Мониторинга системы, запустить новый и показать его окно."))
        menu.addItem(.separator())
        // Preferences: standard UserDefaults for presentation, SMAppService for login.
        menu.addItem(unitsItem)
        login.action = #selector(toggleLogin)
        login.target = self
        menu.addItem(login)
        configureIdleDisplayMenu()
        menu.addItem(idleDisplayItem)
        menu.addItem(updateItem)
        menu.addItem(.separator())
        menu.addItem(action("Закрыть (\(UpdateChecker.currentVersion))", #selector(quit), key: "q", tip: "Закрыть программу (версия \(UpdateChecker.currentVersion))"))
        updateLoginMenu()
    }

    // Read-only diagnostic of the actual AppKit menu, without invoking any actions.
    func printMenuTooltips() -> Bool {
        configureMenu()
        if let disks = try? ExternalDisks.connected() {
            externalState.update(disks)
            rebuildExternalMenu()
        }
        let entries = menu.items.filter { !$0.isSeparatorItem }
        var all = entries
        for entry in entries {
            print("\(entry.title)\t\(entry.toolTip ?? "")")
            if let submenu = entry.submenu {
                for child in submenu.items {
                    print("  \(child.state == .on ? "✓ " : "")\(child.title)\t\(child.toolTip ?? "")")
                    all.append(child)
                }
            }
        }
        return entries.count >= 11 && idleDisplayItem.submenu?.items.count == IdleDisplayDelay.allCases.count
            && all.allSatisfy { !($0.toolTip ?? "").isEmpty }
    }

    private func audit(_ message: String) {
        guard CommandLine.arguments.contains("--diagnostics") else { return }
        print("\(Date().timeIntervalSince1970) \(message)")
        fflush(stdout)
    }

    private func action(_ title: String, _ selector: Selector, key: String = "", tip: String) -> NSMenuItem {
        let result = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        result.target = self
        result.toolTip = tip
        return result
    }

    @objc private func refreshNow() { refresh() }

    @objc private func toggleUnits() {
        UserDefaults.standard.set(!showUnits, forKey: Self.showUnitsKey)
        updateDisplayTitle()
    }

    private func updateDisplayTitle() {
        unitsItem.state = showUnits ? .on : .off
        if let lastReading, let button = item.button {
            button.attributedTitle = lastReading.attributedTitle(
                pressure: lastPressure,
                font: .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                showUnits: showUnits)
        }
    }

    @objc private func restartActivityMonitor() {
        guard !restartingMonitor else { return }
        restartingMonitor = true
        Task { @MainActor in
            defer { restartingMonitor = false }
            do {
                let report = try await ActivityMonitor.restart()
                audit("activity-monitor previous=\(report.old) current=\(report.new)")
            } catch {
                audit("activity-monitor error=\(error.localizedDescription)")
                let alert = NSAlert(error: error)
                alert.messageText = "Не удалось перезапустить Мониторинг системы"
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    private func configureIdleDisplayMenu() {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for delay in IdleDisplayDelay.allCases {
            let child = action(delay.title, #selector(selectIdleDisplayDelay(_:)),
                tip: delay == .disabled ? "Не выключать экран автоматически через ShowFreeSpace."
                    : "Выключать экран через \(delay.title) бездействия, оставляя Mac активным.")
            child.tag = delay.rawValue
            submenu.addItem(child)
        }
        idleDisplayItem.submenu = submenu
        idleDisplayItem.toolTip = "Автоматически гасить только экран после выбранного времени бездействия. Подтверждённое видео на переднем плане учитывается; фоновое воспроизведение не мешает таймеру. Mac продолжит работу."
        updateIdleDisplayMenu()
    }

    private func updateIdleDisplayMenu() {
        let delay = IdleDisplayDelay.saved()
        idleDisplayItem.title = "Гасить экран через: \(delay.title)"
        for child in idleDisplayItem.submenu?.items ?? [] {
            child.state = child.tag == delay.rawValue ? .on : .off
        }
    }

    @objc private func selectIdleDisplayDelay(_ sender: NSMenuItem) {
        guard let delay = IdleDisplayDelay(rawValue: sender.tag) else { return }
        UserDefaults.standard.set(delay.rawValue, forKey: IdleDisplayDelay.defaultsKey)
        updateIdleDisplayMenu()
        configureIdleDisplayTimer()
    }

    private func configureIdleDisplayTimer() {
        idleDisplayTimer?.invalidate()
        idleDisplayTimer = nil
        idleDisplayPolicy.reset()
        foregroundVideoGuard.reset()
        guard IdleDisplayDelay.saved() != .disabled else { return }
        _ = foregroundVideoGuard.update(front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            requests: VideoPlaybackSystem.videoRequests(), idle: IdleDisplaySystem.idleSeconds(),
            uptime: ProcessInfo.processInfo.systemUptime)
        let timer = Timer(timeInterval: 3, target: self, selector: #selector(checkIdleDisplay),
                          userInfo: nil, repeats: true)
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        idleDisplayTimer = timer
    }

    @objc private func checkIdleDisplay() {
        let idle = IdleDisplaySystem.idleSeconds()
        let visibleVideo = foregroundVideoGuard.update(
            front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            requests: VideoPlaybackSystem.videoRequests(), idle: idle,
            uptime: ProcessInfo.processInfo.systemUptime)
        guard idleDisplayPolicy.shouldSleep(delay: .saved(), idle: idle,
                  allDisplaysAsleep: IdleDisplaySystem.allDisplaysAsleep(),
                  sessionActive: displaySleep.isActive, visibleVideoPlaying: visibleVideo) else { return }
        do {
            try displaySleep.activate { [weak self] error in
                self?.audit("automatic display-sleep error=\(error.localizedDescription)")
            }
        } catch { audit("automatic display-sleep error=\(error.localizedDescription)") }
    }

    @objc private func relieveMemory() {
        guard !relievingMemory else { return }
        relievingMemory = true
        memoryReliefItem.title = "Освобождение памяти…"
        memoryReliefItem.isEnabled = false
        Task { @MainActor in
            defer {
                relievingMemory = false
                memoryReliefItem.title = "Освободить память"
                memoryReliefItem.isEnabled = true
                refresh()
            }
            do {
                let outcome = try await Task.detached(priority: .utility) { try MemoryRelief.run() }.value
                if outcome == .completed {
                    audit("memory-relief completed")
                    memoryReliefItem.toolTip = "Файловый кэш освобождён. Не завершает приложения, объём освобождённой памяти определяет macOS."
                }
            } catch {
                audit("memory-relief error=\(error.localizedDescription)")
                showUpdateMessage("Не удалось освободить память", detail: error.localizedDescription)
            }
        }
    }

    @objc private func turnOffDisplay() {
        // Wait for the menu click to finish before sending the display to sleep.
        Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) }
            catch { return }
            guard let self else { return }
            do {
                try displaySleep.activate { [weak self] error in self?.showDisplayError(error) }
            } catch {
                showDisplayError(error)
            }
        }
    }

    private func showDisplayError(_ error: Error) {
        audit("display-sleep error=\(error.localizedDescription)")
        let alert = NSAlert(error: error)
        alert.messageText = "Не удалось выключить монитор"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func showLargeFiles() {
        let controller = largeFiles ?? LargeFilesWindow()
        largeFiles = controller
        controller.present()
    }

    @objc private func openPurge() {
        let app = PurgeApplication.installedURL()
        PurgeApplication.updateMenuItem(purgeItem, installed: app)
        if let app { NSWorkspace.shared.open(app) }
    }


    private func refresh() {
        let reading = StatusReading.current()
        let pressure = MemoryPressure.current() ?? lastPressureEvent
        let description = "\(reading.details) · Нагрузка на память: \(pressure?.label ?? "нет данных")"
        lastReading = reading
        lastPressure = pressure
        updateDisplayTitle()
        if let button = item.button {
            if displayedDiskPressure != reading.diskPressure {
                displayedDiskPressure = reading.diskPressure
                button.image = DiskPressure.diskIcon(for: reading.diskPressure)
            }
            button.toolTip = description
            button.setAccessibilityLabel(description)
        }
        let timestamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        refreshItem.title = "Обновить (Последнее обновление: \(timestamp))"
        if CommandLine.arguments.contains("--diagnostics") {
            audit("refresh=\(item.button?.attributedTitle.string ?? reading.title) disk-pressure=\(String(describing: reading.diskPressure)) pressure=\(pressure?.rawValue.description ?? "unknown") menu=\(menu.items.map { $0.isSeparatorItem ? "|" : $0.title }) units=\(showUnits) icon-template=\(item.button?.image?.isTemplate ?? true)")
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        updatePurgeMenu()
        updateLoginMenu()
        updateIdleDisplayMenu()
        tickEjectionCountdown()
        scanExternalDisks()
    }

    private func scanExternalDisks() {
        diskScanGeneration += 1
        let generation = diskScanGeneration
        diskScanQueue.async { [weak self] in
            let result = Result { try ExternalDisks.connected() }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.diskScanGeneration == generation else { return }
                switch result {
                case .success(let disks): self.externalState.update(disks)
                case .failure(let error):
                    self.audit("external-disks error=\(error.localizedDescription)")
                    self.externalState.update([])
                }
                self.rebuildExternalMenu()
                self.audit("external-disks menu=\(self.externalState.rows.map { $0.identifier + ": " + $0.name })")
            }
        }
    }

    private func rebuildExternalMenu() {
        for entry in externalMenuItems { menu.removeItem(entry) }
        externalMenuItems.removeAll()
        let rows = externalState.rows
        guard !rows.isEmpty else { return }
        var index = menu.index(of: unitsItem)
        guard index >= 0 else { return }
        for disk in rows {
            let entry = action(externalState.title(for: disk), #selector(ejectExternalDisk(_:)), tip: externalState.toolTip(for: disk))
            entry.representedObject = disk
            entry.isEnabled = externalState.ejecting[disk.registryID] == nil
            menu.insertItem(entry, at: index)
            index += 1
            externalMenuItems.append(entry)
        }
        let separator = NSMenuItem.separator()
        menu.insertItem(separator, at: index)
        externalMenuItems.append(separator)
    }

    @objc private func tickEjectionCountdown() {
        let now = ProcessInfo.processInfo.systemUptime
        for entry in externalMenuItems {
            guard let disk = entry.representedObject as? ExternalDisk,
                  externalState.ejecting[disk.registryID] != nil else { continue }
            let title = externalState.title(for: disk, now: now)
            if entry.title != title { entry.title = title }
        }
    }

    private func updateEjectionTimer() {
        if externalState.ejecting.isEmpty {
            ejectionTimer?.invalidate()
            ejectionTimer = nil
        } else if ejectionTimer == nil {
            let timer = Timer(timeInterval: 1, target: self,
                              selector: #selector(tickEjectionCountdown), userInfo: nil, repeats: true)
            timer.tolerance = 0.05
            RunLoop.main.add(timer, forMode: .common)
            // AppKit runs a separate loop while the status-bar menu is open.
            RunLoop.main.add(timer, forMode: .eventTracking)
            ejectionTimer = timer
        }
    }

    @objc private func ejectExternalDisk(_ sender: NSMenuItem) {
        guard let disk = sender.representedObject as? ExternalDisk,
              externalState.begin(disk, estimate: ejectAverage) else { return }
        sender.isEnabled = false
        ejectLogger.info("Started eject of \(disk.identifier, privacy: .public)")
        rebuildExternalMenu()
        updateEjectionTimer()
        diskEjectQueue.async { [weak self] in
            let result = ExternalDisks.eject(disk)
            let completedAt = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let duration = self.externalState.finish(disk, success: result.success, now: completedAt),
                   let average = EjectionTiming.updatedAverage(previous: self.ejectAverage, duration: duration) {
                    UserDefaults.standard.set(average, forKey: Self.ejectAverageKey)
                    self.audit("ejection duration=\(duration) average=\(average)")
                }
                self.updateEjectionTimer()
                self.rebuildExternalMenu()
                self.scanExternalDisks()
                self.ejectLogger.info("Finished eject of \(disk.identifier, privacy: .public), success=\(result.success, privacy: .public)")
                self.audit("eject \(disk.identifier) success=\(result.success) \(result.details)")
                if !result.success { self.showEjectionFailure(disk, result: result) }
            }
        }
    }

    private func showEjectionFailure(_ disk: ExternalDisk, result: ExternalDisks.EjectionResult) {
        let app = result.blockerPID.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
        let reportedName = result.blockerName.map { ($0 as NSString).lastPathComponent }
        var names: [String] = []
        if let name = app ?? reportedName, !name.isEmpty { names.append(name) }
        if names.isEmpty {
            for holder in result.holders {
                let name = NSRunningApplication(processIdentifier: holder.pid)?.localizedName ?? holder.name
                if !names.contains(name) { names.append(name) }
            }
        }
        let title: String
        if names.count == 1 {
            title = "\(names[0]) занимает диск \(disk.name)"
        } else if names.count > 1 {
            title = "Диск \(disk.name) занимают: \(names.joined(separator: ", "))"
        } else {
            title = "Не удалось отключить диск \(disk.name)"
        }
        let body = names.isEmpty ? (result.details.isEmpty ? "Проверьте, не занят ли диск другим приложением." : result.details) :
            "Завершите работу с диском в указанных программах и повторите попытку."
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard granted else { self.ejectionAlert(title: title, body: body); return }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                ) { [weak self] error in
                    if let error {
                        DispatchQueue.main.async { [weak self] in
                            self?.audit("notification error=\(error.localizedDescription)")
                            self?.ejectionAlert(title: title, body: body)
                        }
                    }
                }
            }
        }
    }

    private func ejectionAlert(title: String, body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
         willPresent notification: UNNotification,
         withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    private func updatePurgeMenu() {
        PurgeApplication.updateMenuItem(purgeItem, installed: PurgeApplication.installedURL())
    }

    private func updateLoginMenu() {
        let status = service.status
        login.isEnabled = true
        login.title = "Запускать при входе"
        login.state = status == .enabled ? .on : .off
        let message: String?
        switch status {
        case .enabled: message = "Отключить автоматический запуск ShowFreeSpace при входе в macOS."
        case .notRegistered: message = loginError ?? "Автоматически запускать ShowFreeSpace при входе в macOS."
        case .requiresApproval:
            login.title = "Разрешить автозапуск в настройках…"
            message = "Открыть системные настройки, чтобы разрешить автоматический запуск ShowFreeSpace."
        case .notFound: message = loginError ?? "macOS не нашла приложение для автозапуска"
        @unknown default:
            login.isEnabled = false
            message = "Не удалось определить состояние автозапуска"
        }
        login.toolTip = message
    }

    @objc private func toggleLogin() {
        loginError = nil
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            case .notRegistered, .notFound: try service.register()
            @unknown default: break
            }
        } catch { loginError = error.localizedDescription }
        updateLoginMenu()
    }

    @objc private func checkForUpdates() {
        guard !checkingUpdates else { return }
        guard let repo = UpdateChecker.repository else {
            showUpdateMessage("Обновления не настроены", detail: UpdateError.repositoryNotConfigured.localizedDescription)
            return
        }
        checkingUpdates = true
        updateItem.title = "Проверка обновлений…"
        updateItem.isEnabled = false
        updateItem.toolTip = "Проверяется наличие новой версии на GitHub…"
        Task { @MainActor in
            defer {
                checkingUpdates = false
                updateItem.title = "Проверить обновления"
                updateItem.isEnabled = true
                updateItem.toolTip = "Проверить наличие новой версии на GitHub и предложить её скачать."
            }
            do {
                if let update = try await UpdateChecker.latest(repository: repo, current: UpdateChecker.currentVersion) {
                    let alert = NSAlert()
                    alert.messageText = "Доступно обновление ShowFreeSpace \(update.version)"
                    alert.informativeText = "Установлена версия \(UpdateChecker.currentVersion). Скачать новый релиз с GitHub? После загрузки закройте ShowFreeSpace и замените приложение в «Программах»."
                    alert.addButton(withTitle: "Скачать")
                    alert.addButton(withTitle: "Позже")
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(update.download) }
                } else {
                    showUpdateMessage("Установлена последняя версия", detail: "ShowFreeSpace \(UpdateChecker.currentVersion)")
                }
            } catch {
                showUpdateMessage("Не удалось проверить обновления", detail: error.localizedDescription)
            }
        }
    }

    private func showUpdateMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        displaySleep.stop()
        idleDisplayTimer?.invalidate()
        timer?.invalidate()
        ejectionTimer?.invalidate()
        pressureSource?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        for observer in diskObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}

@main
struct Main {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--print-menu-tooltips") {
            _ = NSApplication.shared
            let delegate = ShowFreeSpace()
            let result = delegate.printMenuTooltips()
            withExtendedLifetime(delegate) {}
            exit(result ? 0 : 1)
        }
        if CommandLine.arguments.contains("--purge-status") {
            if let url = PurgeApplication.installedURL() { print("enabled: \(url.path)") }
            else { print("disabled: Purge не установлен") }
            return
        }
        if CommandLine.arguments.contains("--print-external-menu") {
            do {
                var state = ExternalDiskMenuState()
                state.update(try ExternalDisks.connected())
                for disk in state.rows { print(state.title(for: disk)) }
            } catch { fputs("\(error.localizedDescription)\\n", stderr); exit(1) }
            return
        }
        if CommandLine.arguments.contains("--print-external-disks") {
            do {
                for disk in try ExternalDisks.connected() { print("\(disk.identifier)\t\(disk.name)") }
            } catch { fputs("\(error.localizedDescription)\\n", stderr); exit(1) }
            return
        }
        if CommandLine.arguments.contains("--print-display") {
            print(StatusReading.current().title)
            return
        }
        if CommandLine.arguments.contains("--print-free-ram") || CommandLine.arguments.contains("--print-available-ram") {
            do {
                let ram = try MemorySpace.read()
                print(CommandLine.arguments.contains("--print-free-ram") ? ram.free : ram.available)
                return
            }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--print-free") {
            do { print(try DiskSpace.freeBytes()); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--login-status") {
            switch SMAppService.mainApp.status {
            case .enabled: print("enabled")
            case .notRegistered: print("notRegistered")
            case .requiresApproval: print("requiresApproval")
            case .notFound: print("notFound")
            @unknown default: print("unknown")
            }
            return
        }
        let app = NSApplication.shared
        let delegate = ShowFreeSpace()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
