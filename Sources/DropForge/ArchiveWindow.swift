import AppKit
import ForgeCore
import QuickLookUI

@MainActor
final class ArchiveNode: NSObject {
    let url:URL
    let folder:Bool
    let size:Int
    init(_ url:URL) {
        self.url = url
        let keys:Set<URLResourceKey> = [.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey]
        let info = try? url.resourceValues(forKeys:keys)
        folder = info?.isDirectory == true && info?.isSymbolicLink != true
        size = info?.fileSize ?? 0
    }
    lazy var children: [ArchiveNode] = {
        guard folder else { return [] }
        let list = (try? FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:[.isDirectoryKey,.fileSizeKey,.isSymbolicLinkKey])) ?? []
        return list.map { ArchiveNode($0) }.sorted {
            if $0.folder != $1.folder { return $0.folder }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
    }()
}

@MainActor
final class ArchiveTable:NSOutlineView {
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var box = super.frameOfOutlineCell(atRow:row)
        if !box.isEmpty {
            box.origin.y = (rect(ofRow:row).midY - box.height/2).rounded()
        }
        return box
    }
    var previewAction: (() -> Void)?
    var copyAction: (() -> Void)?
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 49 { previewAction?(); return }
        super.keyDown(with:event)
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "c" {
            copyAction?()
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
}

@MainActor
final class ArchiveWindow: ToolWindow, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let session:PreviewSession
    private let roots:[ArchiveNode]
    let outline = ArchiveTable()
    private let copyButton = NSButton()
    private let previewButton = NSButton()
    private var copying = false
    private var selection:[ArchiveNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow:$0) as? ArchiveNode }
    }

    init(session:PreviewSession, outputs:[URL]) {
        self.session = session
        let nodes = outputs.map { ArchiveNode($0) }
        roots = nodes.count == 1 && nodes[0].folder ? nodes[0].children : nodes
        let title = nodes.count == 1 ? nodes[0].url.lastPathComponent : "\(nodes.count) 个压缩包"
        super.init(title:"临时解压 · "+title,width:680,height:470)
        let caption = NSTextField(labelWithString:"关闭窗口后清除临时文件")
        caption.textColor = .secondaryLabelColor
        caption.setContentHuggingPriority(.defaultHigh,for:.horizontal)
        for button in [copyButton,previewButton] {
            button.target = self
            button.bezelStyle = .rounded
        }
        copyButton.title = "拷贝到…"
        copyButton.action = #selector(copyOut)
        previewButton.title = "预览"
        previewButton.action = #selector(preview)
        let bar = NSStackView(views:[caption,NSView(),previewButton,copyButton])
        bar.orientation = .horizontal
        let titleColumn = NSTableColumn(identifier:.init("name"))
        titleColumn.title = "名称"
        titleColumn.width = 475
        titleColumn.minWidth = 300
        let sizeColumn = NSTableColumn(identifier:.init("size"))
        sizeColumn.title = "大小"
        sizeColumn.width = 120
        sizeColumn.minWidth = 100
        sizeColumn.resizingMask = []
        outline.addTableColumn(titleColumn)
        outline.addTableColumn(sizeColumn)
        outline.outlineTableColumn = titleColumn
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.rowHeight = 29
        outline.allowsMultipleSelection = true
        outline.allowsColumnReordering = false
        outline.dataSource = self
        outline.delegate = self
        outline.setDraggingSourceOperationMask(.copy,forLocal:false)
        outline.setDraggingSourceOperationMask([],forLocal:true)
        outline.target = self
        outline.doubleAction = #selector(openRow)
        outline.previewAction = { [weak self] in self?.preview() }
        outline.copyAction = { [weak self] in self?.copyToPasteboard() }
        arrange(bar,outline)
        outline.reloadData()
        if outline.numberOfRows > 0 { outline.selectRowIndexes([0],byExtendingSelection:false) }
        updateStatus()
        panel.initialFirstResponder = outline
    }
    required init?(coder:NSCoder) { nil }
    private func children(_ item:Any?) -> [ArchiveNode] { (item as? ArchiveNode)?.children ?? roots }
    func outlineView(_ outlineView:NSOutlineView,numberOfChildrenOfItem item:Any?) -> Int { children(item).count }
    func outlineView(_ outlineView:NSOutlineView,isItemExpandable item:Any) -> Bool { (item as? ArchiveNode)?.folder == true }
    func outlineView(_ outlineView:NSOutlineView,child index:Int,ofItem item:Any?) -> Any { children(item)[index] }
    func outlineView(_ outlineView:NSOutlineView,pasteboardWriterForItem item:Any) -> (any NSPasteboardWriting)? {
        guard let node = item as? ArchiveNode else { return nil }
        return node.url as NSURL
    }
    func outlineView(_ outlineView:NSOutlineView,viewFor column:NSTableColumn?,item:Any) -> NSView? {
        guard let node = item as? ArchiveNode,let col = column else { return nil }
        let label = NSTextField(labelWithString:"")
        label.lineBreakMode = .byTruncatingMiddle
        if col.identifier.rawValue == "size" {
            label.stringValue = node.folder ? "—" : ByteCountFormatter.string(fromByteCount:Int64(node.size),countStyle:.file)
            label.textColor = .secondaryLabelColor
            return label
        }
        label.stringValue = node.url.lastPathComponent
        label.toolTip = node.url.lastPathComponent
        let icon = NSImageView(image:NSWorkspace.shared.icon(forFile:node.url.path))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant:19).isActive = true
        icon.heightAnchor.constraint(equalToConstant:19).isActive = true
        let row = NSStackView(views:[icon,label])
        row.orientation = .horizontal
        row.spacing = 7
        return row
    }
    private func updateStatus() {
        let count = outline.numberOfSelectedRows
        copyButton.isEnabled = count > 0 && !copying
        previewButton.isEnabled = count == 1
        status.stringValue = roots.isEmpty ? "此压缩包中没有可浏览的文件。" : "已选 \(count) 项   ·   按空格预览，拖到访达可保留副本。"
    }
    func outlineViewSelectionDidChange(_ notification:Notification) { updateStatus() }
    @objc func preview() {
        guard selection.count == 1, let node = selection.first else { return }
        panel.preview(node.url)
    }
    @objc private func openRow() {
        guard outline.clickedRow >= 0, let item = outline.item(atRow:outline.clickedRow) as? ArchiveNode else { return }
        if item.folder {
            if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
        } else { preview() }
    }
    private func copyToPasteboard() {
        let urls = selection.map { $0.url as NSURL }
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.writeObjects(urls) { status.stringValue = "已拷贝 \(urls.count) 项，请在关闭窗口前粘贴。" }
    }
    @objc private func copyOut() {
        let files = selection.map(\.url)
        guard !files.isEmpty, !copying else { return }
        let chooser = NSOpenPanel()
        chooser.canChooseFiles = false
        chooser.canChooseDirectories = true
        chooser.canCreateDirectories = true
        chooser.prompt = "拷贝到这里"
        chooser.beginSheetModal(for:panel) { [weak self] response in
            guard response == .OK, let dest = chooser.url, let self else { return }
            let target = dest.resolvingSymlinksInPath().path + "/"
            guard !target.hasPrefix(PreviewSession.root.resolvingSymlinksInPath().path + "/") else {
                self.status.stringValue = "请选临时目录以外的位置。"; return
            }
            self.copying = true
            self.copyButton.isEnabled = false
            self.status.stringValue = "正在拷贝…"
            Task {
                let message = await Task.detached(priority:.userInitiated) {
                    var count = 0
                    do {
                        for file in files {
                            _ = try Files.copyExtracted(file,to:dest)
                            count += 1
                        }
                        return "已将 \(count) 项拷贝到 " + dest.path
                    } catch { return "已完成 \(count) 项。" + error.localizedDescription }
                }.value
                self.copying = false
                self.updateStatus()
                self.status.stringValue = message
            }
        }
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        if copying { status.stringValue = "文件仍在拷贝，请稍后关闭。" }
        return !copying
    }
    override func windowWillClose(_ notification:Notification) {
        super.windowWillClose(notification)
        session.clear()
    }
}
