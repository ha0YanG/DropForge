import AppKit
import SwiftUI
import ForgeCore
import QuickLookUI

enum Page { case home, drop, actions, results, message, working, parameters, preferences, extensions }

@MainActor
final class Controller: NSObject, NSApplicationDelegate, ObservableObject {
    let isPanelProcess = CommandLine.arguments.contains("--panel")
    var resident: Bool {
        return !isPanelProcess
    }
    var panelSequence = 0
    var parkTimer: Task<Void,Never>?
    let bridge = PanelBridge()
    private var remoteAnchor: CGRect?
    private var iconScreen:NSScreen? {
        if !isPanelProcess { return status.button?.window?.screen }
        guard let remoteAnchor else { return NSScreen.main }
        return NSScreen.screens.first { $0.frame.intersects(remoteAnchor) }
    }
    private lazy var status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    lazy var panel = ForgePanel()
    private var catalogLoaded = false
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var ticker: Timer?
    private var releaseTask: Task<Void, Never>?
    private var gate = DragGate()
    private var initialChange = -1
    private var screen: NSScreen?
    private var dismissTask: Task<Void, Never>?
    private var directories = [URL:DirectoryWatch]()
    private var sources: [URL: DispatchSourceFileSystemObject] = [:]
    @Published var jobs = [WorkItem]()
    var promptTask: WorkItem?
    var batchOrigin: WorkItem?
    var batchHasResults = false
    var batchError: String?
    var terminating = false
    var hiddenProgress = false
    private let indicator = CALayer()
    var installed = [InstalledPlugin]()
    var issues = [String]()
    var builtins = [Plugin]()
    var grants = UserDefaults.standard.dictionary(forKey:"trustedPlugins") as? [String:String] ?? [:]
    @Published var allowPluginRequests = UserDefaults.standard.object(forKey:"allowPluginRequests") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(allowPluginRequests,forKey:"allowPluginRequests")
            if !allowPluginRequests {
                for job in jobs where job.external != nil { job.runner.transfers.block() }
            }
        }
    }
    var pickingFolder = false
    private(set) var tools = [ToolWindow]()
    var resultNote: String?
    @Published var useOffice = UserDefaults.standard.object(forKey:"useOffice") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useOffice,forKey:"useOffice") }
    }

    func present(_ tool:ToolWindow) {
        tools.append(tool)
        tool.onDismiss = { [weak self,weak tool] in
            self?.tools.removeAll { $0 === tool }
        }
        tool.present()
    }

    func openHex() {
        guard files.count == 1, let file = files.first else { return }
        do {
            let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            close()
            if size > Int(HexReader.warningSize) {
                let alert = NSAlert()
                alert.messageText = "打开超过 10 MB 的文件？"
                let formatted = ByteCountFormatter.string(fromByteCount:Int64(size),countStyle:.file)
                alert.informativeText = "「" + file.lastPathComponent + "」大小为 " + formatted + "。将按需分段读取，全文查找可能需要一些时间。"
                alert.addButton(withTitle:"只读打开")
                alert.addButton(withTitle:"取消")
                NSApp.activate()
                guard alert.runModal() == .alertFirstButtonReturn else { show(.actions); return }
            }
            let window = try HexWindow(file:file)
            present(window)
            record("十六进制查看", outputs:[file])
        } catch { message(error.localizedDescription,error:true) }
    }

    func applicationWillTerminate(_ notification:Notification) {
        if resident { bridge.disconnect() }
        for tool in tools { (tool as? ArchiveWindow)?.session.clear() }
    }

    var sharing: NSSharingService?
    var exporting = false
    var page: Page?
    private var resultsOrigin: Page = .home
    var splitInput = ""

    func showResults(from origin: Page) {
        leaveRecent()
        resultsOrigin = origin
        show(.results)
    }

    func backFromResults() {
        guard page == .results else { return }
        show(resultsOrigin == .working && !busy ? .home : resultsOrigin)
    }

    var files = [URL]()
    var results = [URL]()
    @Published var missing = Set<URL>()
    @Published var selected: URL?
    var recent = [RecentTask]()
    private(set) var recentPage: RecentTask?
    private var shelfSelection: URL?
    private var historyCheck: Task<Void,Never>?
    @Published private(set) var unavailable = Set<RecentFile>()
    var notice = ""
    var failed = false
    var canReceive: Bool { !exporting && !pickingFolder && gate.state != .suppressed }
    var iconFrame: NSRect? {
        if isPanelProcess { return remoteAnchor }
        guard let button = status.button, let window = button.window else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard let display = window.screen, rect.midY > display.frame.maxY - 64 else { return nil }
        return rect
    }
    var plugins: [Plugin] { builtins + installed.filter { trusted($0) }.map(\.plugin) }
    var pendingAction: Plugin.Action?
    var pendingFolder: URL?
    private var pluginFailure: String?
    @Published var hiddenActions: Set<String> = Set(UserDefaults.standard.stringArray(forKey:"hiddenActions") ?? [])
    @Published var actionOrder = UserDefaults.standard.stringArray(forKey:"actionOrder") ?? []

    var commands: [Plugin.Action] {
        let items = plugins.flatMap(\.actions).filter { $0.category == "specialized" }
        guard !actionOrder.isEmpty else { return items }
        let ranks = Dictionary(actionOrder.enumerated().map { ($1,$0) },uniquingKeysWith:min)
        return items.sorted { (ranks[$0.id] ?? Int.max) < (ranks[$1.id] ?? Int.max) }
    }
    var matches: [Plugin.Action] {
        let sameType = Set(files.map { $0.pathExtension.lowercased() }).count == 1 ||
            builtins.contains { $0.actions.contains { $0.category == "specialized" && $0.match.accepts(files) } }
        return commands.filter { action in
            !hiddenActions.contains(action.id) && action.match.accepts(files) &&
            (sameType || !installed.contains { $0.plugin.actions.contains { $0.id == action.id } })
        }
    }
    func changeVisibility(_ id:String, enabled:Bool) {
        if enabled { hiddenActions.remove(id) } else { hiddenActions.insert(id) }
        UserDefaults.standard.set(Array(hiddenActions),forKey:"hiddenActions")
    }
    func moveAction(_ indexes:IndexSet, to position:Int) {
        var ids = commands.map(\.id)
        ids.move(fromOffsets:indexes,toOffset:position)
        actionOrder = ids
        UserDefaults.standard.set(ids,forKey:"actionOrder")
    }
    func pack7() {
        guard let action = plugins.flatMap(\.actions).first(where:{ $0.id == "pack7" }) else {
            message(pluginFailure ?? "未找到打包工具。",error:true)
            return
        }
        selectAction(action)
    }
    func selectAction(_ action: Plugin.Action) {
        pendingAction = action
        splitInput = ""
        pendingFolder = Files.folder(files,desktop:.desktopDirectory)
        if externalSelection != nil && !(action.paramsUI ?? []).isEmpty { show(.parameters); return }
        switch action.paramsUI?.first?.type {
        case "reorder_list", "page_split":
            show(.parameters)
        case "directory_picker":
            let chooser = NSOpenPanel()
            chooser.canChooseFiles = false
            chooser.canChooseDirectories = true
            chooser.canCreateDirectories = true
            chooser.prompt = "解压到这里"
            close()
            NSApp.activate()
            pickingFolder = true
            let original = files
            chooser.begin { [weak self] response in
                guard let self else { return }
                self.pickingFolder = false
                guard self.files == original else { return }
                guard response == .OK, let folder = chooser.url else {
                    self.show(.actions); return
                }
                self.pendingFolder = folder
                self.execute()
            }
        default: execute()
        }
    }

    private func loadCatalog() {
        guard !catalogLoaded else { return }
        catalogLoaded = true
        do {
            let root = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Plugins")
            builtins = try Plugin.load(from:root)
            reloadPlugins()
        } catch { pluginFailure = "无法加载内置插件。" + error.localizedDescription }
        if let data = UserDefaults.standard.data(forKey: "recent"),
           let stored = try? JSONDecoder().decode([RecentTask].self, from: data) {
            recent = Array(stored.prefix(5))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !isPanelProcess { PreviewSession.reap(); setupStatus() }
        if resident {
            bridge.changed = { [weak self] count,blink in self?.updateIndicator(count:count,blink:blink) }
        }
        if isPanelProcess { startPanelListener() }
        installMonitors()
    }

    private func setupStatus() {
        guard let button = status.button else { return }
        let mark = NSImage(size:NSSize(width:18,height:18),flipped:false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setStrokeColor(CGColor(gray:0,alpha:1))
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.setLineWidth(1.9)
            ctx.move(to:CGPoint(x:9,y:16.5))
            ctx.addLine(to:CGPoint(x:9,y:7.8))
            ctx.move(to:CGPoint(x:5.6,y:11.2))
            ctx.addLine(to:CGPoint(x:9,y:7.8))
            ctx.addLine(to:CGPoint(x:12.4,y:11.2))
            ctx.strokePath()
            ctx.setFillColor(CGColor(gray:0,alpha:1))
            ctx.move(to:CGPoint(x:1,y:7.5))
            ctx.addLine(to:CGPoint(x:5,y:7.5))
            ctx.addCurve(to:CGPoint(x:13,y:7.5),control1:CGPoint(x:6,y:3.3),control2:CGPoint(x:12,y:3.3))
            ctx.addLine(to:CGPoint(x:17,y:7.5))
            ctx.addLine(to:CGPoint(x:17,y:4))
            ctx.addQuadCurve(to:CGPoint(x:14.5,y:1.5),control:CGPoint(x:17,y:1.5))
            ctx.addLine(to:CGPoint(x:3.5,y:1.5))
            ctx.addQuadCurve(to:CGPoint(x:1,y:4),control:CGPoint(x:1,y:1.5))
            ctx.closePath()
            ctx.fillPath()
            return true
        }
        mark.isTemplate = true
        mark.accessibilityDescription = "DropForge"
        button.image = mark
        button.wantsLayer = true
        indicator.frame = CGRect(x:button.bounds.width-8,y:2,width:7,height:7)
        indicator.cornerRadius = 3.5
        indicator.backgroundColor = NSColor.systemBlue.cgColor
        indicator.isHidden = true
        button.layer?.addSublayer(indicator)
        button.toolTip = "DropForge · 拖入文件或点按选择"
        button.action = #selector(toggle)
        button.target = self
        button.addSubview(DropTarget(owner: self, frame: button.bounds, icon: true))
    }

    private func installMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.mouse(event)
        }
        if resident { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, !self.pickingFolder, self.page != nil, self.panel.isVisible else { return event }
            if event.type == .keyDown, event.window == self.panel {
                if event.keyCode == 53 { self.close(); return nil }
                if event.keyCode == 49, self.page == .results, let url = self.selected {
                    self.preview(url); return nil
                }
            } else if event.type != .keyDown, event.window != self.panel,
                        (self.isPanelProcess || event.window != self.status.button?.window), !(event.window is QLPreviewPanel) {
                self.close()
            }
            return event
        }

    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if resident { bridge.send(.reopen,anchor:iconFrame) }
        else if page == nil { toggle() }
        return false
    }

    func refreshStatus() {
        if isPanelProcess { reportPanelState(); return }
        updateIndicator(count:jobs.count,blink:busy && page == nil && (canHide || hiddenProgress))
    }
    private func updateIndicator(count:Int,blink:Bool) {
        indicator.isHidden = count == 0
        if blink {
            if indicator.animation(forKey:"blink") == nil {
                let blink = CABasicAnimation(keyPath:"opacity")
                blink.fromValue = 1
                blink.toValue = 0.15
                blink.duration = 0.65
                blink.autoreverses = true
                blink.repeatCount = .infinity
                indicator.add(blink,forKey:"blink")
            }
        } else { indicator.removeAnimation(forKey:"blink") }
        status.button?.toolTip = count > 0 ? "DropForge · \(count) 个任务" : "DropForge · 拖入文件或点按选择"
    }

    func handle(_ command:PanelCommand) {
        panelSequence = command.sequence
        remoteAnchor = command.anchor
        if let saved = command.restore, !saved.isEmpty {
            addResults(saved.map(\.url))
            for item in saved where item.inode == nil || item.inode != ShelfEntry.identity(item.url) {
                markMissing(item.url)
            }
            resultNote = command.note
        }
        switch command.action {
        case .toggle: toggle()
        case .reopen: if page == nil { toggle() }
        case .enter: if canReceive { enterTarget() }
        case .receive: if canReceive { screen = iconScreen; receive(command.files) }
        case .drag:
            initialChange = command.initialChange
            startTimer()
            tick()
        }
        reportPanelState()
    }

    @objc func toggle() {
        if resident { bridge.send(.toggle,anchor:iconFrame); return }
        guard !pickingFolder else { return }
        if panel.isVisible && page != .drop { close(); return }
        screen = iconScreen
        show(busy ? .working : .home)
    }

    private func mouse(_ event: NSEvent) {
        if resident && bridge.running { return }
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            finishDrag()
            if isPanelProcess && iconFrame?.insetBy(dx:-2,dy:-2).contains(NSEvent.mouseLocation) == true { return }
            if page != nil && !pickingFolder { close() }
            if event.type == .leftMouseDown {
                initialChange = NSPasteboard(name:.drag).changeCount
                // Finder may take over the drag before another global event arrives.
                startTimer(delayed:true)
            }
        case .leftMouseDragged:
            if ticker == nil { startTimer() }
            tick()
        case .leftMouseUp: mouseReleased()
        default: break
        }
    }

    private func startTimer(delayed:Bool = false) {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1.0/30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if delayed { timer.fireDate = Date(timeIntervalSinceNow:0.14) }
        timer.tolerance = 0.004
        ticker = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        guard NSEvent.pressedMouseButtons & 1 == 1 else { mouseReleased(); return }
        if resident && bridge.running { finishDrag(); return }
        guard canReceive else { return }
        let p = NSEvent.mouseLocation
        guard let display = NSScreen.screens.first(where: { $0.frame.contains(p) }) else { return }
        let atTop = p.y >= display.frame.maxY - 32 && (page != .drop || screen == display)
        if gate.state == .idle {
            guard atTop || (resident && p.y >= display.frame.maxY - 180) else { return }
            let pb = NSPasteboard(name: .drag)
            guard pb.changeCount != initialChange, pb.types?.contains(.fileURL) == true else { return }
            if resident {
                finishDrag()
                bridge.send(.drag,anchor:iconFrame,initialChange:initialChange)
                return
            }
            screen = display
        }
        let within = page == .drop && panel.frame.insetBy(dx: -6, dy: -10).contains(p)
        gate.update(atTop: atTop, inside: within)
        if gate.state == .suppressed && page == .drop {
            close()
        }
        if gate.state == .showing && page != .drop { show(.drop) }
    }

    func enterTarget() {
        if resident { bridge.send(.enter,anchor:iconFrame); return }
        if gate.state == .idle {
            screen = iconScreen
            gate.update(atTop: true, inside: true)
            startTimer()
            show(.drop)
        }
    }

    // AppKit may dispatch the global mouse-up before performDragOperation.
    private func mouseReleased() {
        ticker?.invalidate()
        ticker = nil
        guard page == .drop else { finishDrag(); return }
        guard releaseTask == nil else { return }
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            if !Task.isCancelled { self?.finishDrag() }
        }
    }

    private func finishDrag() {
        releaseTask?.cancel()
        releaseTask = nil
        ticker?.invalidate()
        ticker = nil
        gate.reset()
        if page == .drop { close() }
    }

    func receive(_ urls: [URL]) {
        if resident { bridge.send(.receive,anchor:iconFrame,files:urls); return }
        releaseTask?.cancel()
        releaseTask = nil
        ticker?.invalidate()
        ticker = nil
        gate.reset()
        pendingAction = nil
        files = urls
        do { try Files.validate(urls) }
        catch { message(error.localizedDescription, error: true); return }
        show(.actions)
    }

    func choose() {
        close()
        let chooser = NSOpenPanel()
        pickingFolder = true
        chooser.allowsMultipleSelection = true
        chooser.canChooseDirectories = false
        chooser.prompt = "选择文件"
        NSApp.activate()
        chooser.begin { [weak self] response in
            self?.pickingFolder = false
            if response == .OK { self?.receive(chooser.urls) }
            else if self?.busy == true { self?.show(.working) }
            else { self?.show(.home) }
        }
    }

    func show(_ next: Page) {
        if next != .drop { loadCatalog() }
        dismissTask?.cancel()
        if next != .results { panel.endPreview() }
        if next != .parameters { promptTask = nil }
        if next == .working { hiddenProgress = false }
        if next != .results { leaveRecent() }
        page = next
        observeRecent()
        refreshStatus()
        let view = NSHostingView(rootView: ForgeCard(owner: self, page: next))
        let size = view.fittingSize
        // The card fills the borderless window. Keep the measured frame stable
        // when AppKit subsequently resolves control metrics on the target screen.
        view.sizingOptions = []
        let bounds = NSRect(origin: .zero, size: size)
        let display = screen ?? iconScreen ?? NSScreen.main!
        let menuBottom = min(display.visibleFrame.maxY, display.frame.maxY - NSStatusBar.system.thickness)
        let top = menuBottom - 7
        let mid = display == iconScreen ? (iconFrame?.midX ?? display.frame.midX) : display.frame.midX
        let x = max(display.frame.minX + 6, min(mid - size.width/2, display.frame.maxX - size.width - 6))
        panel.contentView = nil
        panel.setFrame(NSRect(x: round(x), y: top - size.height, width: size.width, height: size.height), display: false)
        view.frame = bounds
        panel.contentView = view
        if next == .drop {
            view.addSubview(DropTarget(owner: self, frame: bounds, icon: false))
            panel.orderFrontRegardless()
        } else if [.actions,.results,.home,.parameters,.preferences,.extensions,.working].contains(next) {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        panel.invalidateShadow()
    }

    func close() {
        dismissTask?.cancel()
        panel.endPreview()
        panel.orderOut(nil)
        panel.contentView = nil
        promptTask = nil
        leaveRecent()
        page = nil
        observeRecent()
        refreshStatus()
    }

    func message(_ text: String, error: Bool = false) {
        notice = text
        failed = error
        show(.message)
        if !error {
            dismissTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1800))
                if !Task.isCancelled { self?.close() }
            }
        }
    }

    func record(_ title: String, success: Bool = true, inputs:[URL]? = nil, cancelled:Bool = false,
                outputs:[URL] = [], temporary:Bool = false) {
        let task = RecentTask(title:title, inputs:inputs ?? files, outputs:outputs,
                              success:success, cancelled:cancelled, temporary:temporary)
        recent = [task] + recent.prefix(4)
        UserDefaults.standard.set(try? JSONEncoder().encode(recent), forKey:"recent")
    }

    var displayedResults: [URL] {
        if let task = recentPage { return task.outputs?.map(\.url) ?? [] }
        return results
    }

    func openRecent(_ task: RecentTask) {
        shelfSelection = selected
        recentPage = task
        resultsOrigin = .home
        selected = task.outputs?.first(where: { !unavailable.contains($0) })?.url
        show(.results)
    }

    private func leaveRecent() {
        guard recentPage != nil else { return }
        recentPage = nil
        selected = shelfSelection.flatMap { results.contains($0) && !missing.contains($0) ? $0 : nil }
            ?? results.first { !missing.contains($0) }
        shelfSelection = nil
    }

    // Recheck only while a relevant panel is visible. History can refer to a
    // previous app session, or to a different file now occupying a shelf URL.
    private func observeRecent() {
        historyCheck?.cancel()
        historyCheck = nil
        guard page == .home || recentPage != nil else { return }
        let entries = recentPage?.outputs ?? recent.flatMap { $0.outputs ?? [] }
        guard !entries.isEmpty else { return }
        // Keep the other rows' strike marks intact while viewing one task.
        let otherMissing = recentPage == nil ? Set<RecentFile>() : unavailable.subtracting(entries)
        historyCheck = Task { [weak self] in
            while !Task.isCancelled {
                let gone = await Task.detached(priority:.utility) {
                    otherMissing.union(entries.filter { !$0.available })
                }.value
                guard !Task.isCancelled else { return }
                self?.applyRecentStatus(gone)
                do { try await Task.sleep(for:.seconds(entries.count > 256 ? 4 : 1)) }
                catch { return }
            }
        }
    }

    private func applyRecentStatus(_ gone: Set<RecentFile>) {
        if unavailable != gone { unavailable = gone }
        guard let entries = recentPage?.outputs else { return }
        if let url = panel.previewURL, isUnavailable(url) { panel.endPreview() }
        if selected.map(isUnavailable) ?? true {
            let first = entries.first(where:{ !gone.contains($0) })?.url
            if selected != first { selected = first }
        }
    }

    func isUnavailable(_ file: URL) -> Bool {
        guard let task = recentPage else { return missing.contains(file) }
        guard let entry = task.outputs?.first(where:{ $0.url == file }) else { return true }
        return unavailable.contains(entry)
    }

    // Check again at point of use, even between two background refreshes.
    func canUseResult(_ file: URL) -> Bool {
        if let task = recentPage {
            guard let entry = task.outputs?.first(where:{ $0.url == file }) else { return false }
            guard entry.available else {
                applyRecentStatus(unavailable.union([entry]))
                return false
            }
            return true
        }
        guard !missing.contains(file), FileManager.default.fileExists(atPath:file.path) else {
            markMissing(file)
            return false
        }
        return true
    }

    func reveal(_ file: URL) {
        guard canUseResult(file) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
        close()
    }

    func copyPaths() {
        let board = NSPasteboard.general
        board.clearContents()
        let ok = board.setString(Files.paths(files), forType: .string)
        record("拷贝路径", success: ok)
        message(ok ? "已拷贝 \(files.count) 条路径" : "写入剪贴板失败", error: !ok)
    }

    func airDrop() {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: files) else {
            message("当前无法使用隔空投送，请检查系统设置。", error: true)
            return
        }
        sharing = service
        service.delegate = self
        close()
        service.perform(withItems: files)
        record("打开隔空投送")
    }

    func addResults(_ urls: [URL]) {
        resultNote = nil
        let incoming = Set(urls)
        results.removeAll { incoming.contains($0) }
        results.insert(contentsOf: urls, at: 0)
        selected = results.first
        missing.subtract(incoming)
        for url in urls {
            unwatch(url)
            let parent = url.deletingLastPathComponent()
            if urls.count >= 32 || sources.count >= 64 || directories[parent] != nil {
                if directories[parent] == nil {
                    directories[parent] = DirectoryWatch(folder:parent) { [weak self] deleted in
                        guard let self, !deleted.isEmpty else { return }
                        self.missing.formUnion(deleted)
                        for file in deleted { self.markMissing(file) }
                    }
                }
                if let watcher = directories[parent], let inode = ShelfEntry.identity(url) {
                    watcher.entries[url] = inode
                    continue
                }
            }
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else {
                if !FileManager.default.fileExists(atPath:url.path) { missing.insert(url) }
                continue
            }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.delete, .rename, .revoke], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.markMissing(url) }
            }
            source.setCancelHandler { Darwin.close(fd) }
            sources[url] = source
            source.resume()
        }
    }

    private func unwatch(_ file:URL) {
        sources.removeValue(forKey:file)?.cancel()
        let parent = file.deletingLastPathComponent()
        if let watcher = directories[parent] {
            watcher.entries[file] = nil
            if watcher.entries.isEmpty { watcher.stop(); directories[parent] = nil }
        }
    }

    private func markMissing(_ file: URL) {
        if !missing.contains(file) { missing.insert(file) }
        unwatch(file)
        guard recentPage == nil else { return }
        if panel.previewURL == file { panel.endPreview() }
        if selected == file { selected = results.first { !missing.contains($0) } }
    }

    func preview(_ file: URL) {
        guard canUseResult(file) else { return }
        selected = file
        panel.preview(file)
    }

    func remove(_ file: URL) {
        if panel.previewURL == file { panel.endPreview() }
        if recentPage != nil {
            recentPage?.outputs?.removeAll { $0.url == file }
            if displayedResults.isEmpty { backFromResults(); return }
            if selected == file { selected = displayedResults.first { !isUnavailable($0) } }
            show(.results)
            return
        }
        unwatch(file)
        missing.remove(file)
        results.removeAll { $0 == file }
        if selected == file { selected = results.first { !missing.contains($0) } }
        if results.isEmpty { close() }
        else { show(.results) }
    }

    func exportFinished(_ file: URL, operation: NSDragOperation) {
        if operation.contains(.move), !FileManager.default.fileExists(atPath: file.path) {
            if recentPage != nil { _ = canUseResult(file) }
            else { remove(file) }
        } else if operation.contains(.copy) {
            message("目标应用接收了副本，原文件已保留")
        }
    }
}

extension Controller: NSSharingServiceDelegate {
    func sharingService(_ sharingService:NSSharingService,didShareItems items:[Any]) { sharing = nil }
    func sharingService(_ sharingService:NSSharingService,didFailToShareItems items:[Any],error:Error) { sharing = nil }
}
