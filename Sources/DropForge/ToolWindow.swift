import AppKit
import ForgeCore

@MainActor
class ToolWindow: NSWindowController, NSWindowDelegate {
    let panel: ForgePanel
    var onDismiss: (() -> Void)?
    let status = NSTextField(labelWithString:"")
    let column = NSStackView()
    init(title: String, width: CGFloat, height: CGFloat) {
        panel = ForgePanel(toolTitle:title)
        super.init(window:panel)
        panel.setContentSize(.init(width:width,height:height))
        panel.contentMinSize = .init(width:min(width,660),height:320)
        panel.delegate = self
        panel.center()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 12
        column.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        panel.contentView = content
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo:content.topAnchor,constant:16),
            column.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),
            column.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-16),
            column.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-14)
        ])
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize:12)
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
    }
    required init?(coder:NSCoder) { nil }
    func arrange(_ bar:NSStackView, _ table:NSTableView) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        scroll.borderType = .bezelBorder
        table.usesAlternatingRowBackgroundColors = true
        table.style = .fullWidth
        for view in [bar as NSView,scroll,status] {
            column.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo:column.widthAnchor).isActive = true
        }
        scroll.setContentHuggingPriority(.defaultLow,for:.vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow,for:.vertical)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:120).isActive = true
    }
    func present() {
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        panel.endPreview()
        onDismiss?()
    }
}
