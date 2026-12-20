import AppKit
import ForgeCore

@MainActor
final class HexWindow: ToolWindow, NSTableViewDataSource, NSTableViewDelegate {
    private let reader: HexReader
    private let table = NSTableView()
    private let address = NSTextField()
    private let searchField = NSSearchField()
    private let kind = NSPopUpButton()
    private var highlight: Range<UInt64>?
    private var lastQuery = Data()
    private var search: Task<UInt64?,Error>?
    private var serial = 0
    private var pageBase: UInt64 = 0
    private let pageRows = 262144
    private let previous = NSButton()
    private let next = NSButton()
    private var totalRows: UInt64 { (reader.size+15)/16 }

    init(file:URL) throws {
        reader = try HexReader(file)
        super.init(title:"只读十六进制 · "+file.lastPathComponent,width:875,height:555)
        panel.representedURL = file
        if totalRows > UInt64(pageRows) { panel.contentMinSize.width = 815 }
        address.placeholderString = "偏移量或 0x…"
        address.widthAnchor.constraint(equalToConstant:137).isActive = true
        address.target = self
        address.action = #selector(jump)
        let jumpButton = NSButton(title:"跳转",target:self,action:#selector(jump))
        kind.addItems(withTitles:["十六进制","UTF-8 文本"])
        searchField.placeholderString = "查找字节或文本"
        searchField.sendsWholeSearchString = true
        searchField.target = self
        searchField.action = #selector(findNext)
        let find = NSButton(title:"查找下一个",target:self,action:#selector(findNext))
        previous.title = "上一段"
        next.title = "下一段"
        for button in [previous,next] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(changePage(_:))
            button.isHidden = totalRows <= UInt64(pageRows)
        }
        let bar = NSStackView(views:[previous,next,address,jumpButton,kind,searchField,find])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.detachesHiddenViews = true
        searchField.setContentHuggingPriority(.defaultLow,for:.horizontal)
        for (name,width) in [("Offset",128),("Hex",474),("ASCII",176)] {
            let c = NSTableColumn(identifier:.init(name))
            c.title = name
            c.minWidth = CGFloat(width)
            c.width = CGFloat(width)
            c.isEditable = false
            table.addTableColumn(c)
        }
        table.rowHeight = 21
        table.dataSource = self
        table.delegate = self
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsColumnReordering = false
        arrange(bar,table)
        loadPage(0)
    }
    required init?(coder:NSCoder) { nil }

    private func loadPage(_ base:UInt64) {
        pageBase = base
        previous.isEnabled = pageBase > 0
        next.isEnabled = pageBase + UInt64(pageRows) < totalRows
        highlight = nil
        table.deselectAll(nil)
        table.reloadData()
        if reader.size > 0 { table.scrollRowToVisible(0) }
        let end = min(reader.size,(pageBase+UInt64(pageRows))*16)
        status.stringValue = reader.size == 0 ? "空文件 · 只读" :
            String(format:"只读   ·   %llu 字节   ·   当前范围 0x%08llX – 0x%08llX",reader.size,pageBase*16,end-1)
    }

    func numberOfRows(in tableView:NSTableView) -> Int { Int(min(UInt64(pageRows),totalRows-pageBase)) }
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int) -> NSView? {
        guard let col = tableColumn else { return nil }
        let cell = tableView.makeView(withIdentifier:col.identifier,owner:nil) as? NSTextField ?? NSTextField(labelWithString:"")
        cell.identifier = col.identifier
        cell.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        cell.textColor = col.identifier.rawValue == "Offset" ? .secondaryLabelColor : .labelColor
        let index = Int(pageBase)+row
        let offset = UInt64(index)*16
        if col.identifier.rawValue == "Offset" {
            cell.stringValue = String(format:"%08llX",offset)
            return cell
        }
        do {
            let bytes = try reader.bytes(row:index)
            let hex = col.identifier.rawValue == "Hex"
            let string = hex ? bytes.map { String(format:"%02X",$0) }.joined(separator:" ")
                : String(bytes.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "." })
            let value = NSMutableAttributedString(string:string,attributes:[.font:NSFont.monospacedSystemFont(ofSize:13,weight:.regular)])
            if let highlight {
                let lo = max(highlight.lowerBound,offset), hi = min(highlight.upperBound,offset+UInt64(bytes.count))
                if hi > lo {
                    let range = NSRange(location:Int(lo-offset)*(hex ? 3 : 1),length:Int(hi-lo)*(hex ? 3 : 1)-(hex ? 1 : 0))
                    value.addAttributes([.backgroundColor:NSColor.systemYellow,.foregroundColor:NSColor.black],range:range)
                }
            }
            cell.attributedStringValue = value
        } catch { cell.stringValue = "无法读取" }
        return cell
    }
    private func focus(_ offset: UInt64, count:Int) {
        let row = offset/16
        let base = row / UInt64(pageRows) * UInt64(pageRows)
        if base != pageBase { loadPage(base) }
        highlight = offset..<(offset+UInt64(count))
        table.reloadData()
        table.scrollRowToVisible(Int(row-pageBase))
        status.stringValue = String(format:"只读   ·   %llu 字节   ·   偏移 0x%08llX（%llu）",reader.size,offset,offset)
    }
    private func stop() {
        serial += 1
        search?.cancel()
        search = nil
    }
    @objc private func changePage(_ sender:NSButton) {
        stop()
        loadPage(sender === previous ? pageBase-UInt64(pageRows) : pageBase+UInt64(pageRows))
    }
    @objc private func jump() {
        stop()
        lastQuery = Data()
        do { focus(try HexReader.offset(address.stringValue,size:reader.size),count:1) }
        catch { status.stringValue = error.localizedDescription }
    }
    @objc private func findNext() {
        stop()
        guard !searchField.stringValue.isEmpty else { loadPage(pageBase); return }
        do {
            let query = try HexReader.pattern(searchField.stringValue,hex:kind.indexOfSelectedItem==0)
            let offset = highlight?.lowerBound ?? pageBase*16
            let start = offset + (lastQuery == query && highlight != nil ? 1 : 0)
            let file = reader.file
            let token = serial
            status.stringValue = "正在查找…"
            let task = Task.detached(priority:.userInitiated) { try HexReader.search(file,for:query,start:start) }
            search = task
            Task { [weak self] in
                let result = await task.result
                guard let self, token == self.serial else { return }
                switch result {
                case .success(let match?):
                    self.lastQuery = query
                    self.focus(match,count:query.count)
                case .success(nil): self.status.stringValue = "未找到匹配内容。"
                case .failure(let error): self.status.stringValue = error.localizedDescription
                }
            }
        } catch { status.stringValue = error.localizedDescription }
    }
    override func windowWillClose(_ notification:Notification) {
        stop()
        super.windowWillClose(notification)
    }
}
