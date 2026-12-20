import AppKit
import QuickLookUI
import SwiftUI

@MainActor
final class ForgePanel: NSPanel, @MainActor QLPreviewPanelDataSource {
    var previewURL: URL?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { styleMask.contains(.titled) }

    init(toolTitle: String? = nil) {
        let style: NSWindow.StyleMask = toolTitle == nil ? [.borderless,.nonactivatingPanel] : [.titled,.closable,.miniaturizable,.resizable]
        super.init(contentRect: .zero, styleMask: style,
                   backing: .buffered, defer: false)
        if let toolTitle {
            title = toolTitle
            isReleasedWhenClosed = false
            hidesOnDeactivate = false
            isFloatingPanel = false
            level = .normal
            return
        }
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        animationBehavior = .none
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if canBecomeMain, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let field = firstResponder as? NSTextView {
            switch event.charactersIgnoringModifiers {
            case "v": field.paste(nil); return true
            case "a": field.selectAll(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with:event)
    }

    func preview(_ file: URL) {
        previewURL = file
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        guard let quick = QLPreviewPanel.shared() else { return }
        quick.updateController()
        quick.level = canBecomeMain ? .floating : .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        quick.makeKeyAndOrderFront(nil)
        quick.reloadData()
    }

    func endPreview() {
        if previewURL != nil, QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared()?.orderOut(nil)
        }
        previewURL = nil
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { previewURL != nil } }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panel.dataSource = self } }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panel.dataSource = nil } }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURL as NSURL?
    }
}

@MainActor
final class DropTarget: NSView {
    weak var owner: Controller?
    var isIcon = false
    init(owner: Controller, frame: NSRect, icon: Bool) {
        self.owner = owner
        isIcon = icon
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if isIcon { owner?.toggle() } }
    override func rightMouseDown(with event: NSEvent) { if isIcon { owner?.toggle() } }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard owner?.canReceive == true, sender.draggingPasteboard.types?.contains(.fileURL) == true else { return [] }
        owner?.enterTarget()
        return sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        owner?.canReceive == true && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard owner?.canReceive == true,
              let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                   options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty else { return false }
        owner?.receive(files)
        return true
    }
}

// Give the real file URL to Finder. Only the destination may move the file.
@MainActor
final class FileHandleView: NSView, NSDraggingSource {
    var file: URL?
    weak var owner: Controller?
    private var start: NSPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow
        if let file { owner?.selected = file }
    }
    override func mouseUp(with event: NSEvent) {
        start = nil
        if event.clickCount == 2, let file { owner?.preview(file) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let file, FileManager.default.fileExists(atPath: file.path) else { return }
        let p = event.locationInWindow
        guard hypot(start.x - p.x, start.y - p.y) > 3 else { return }
        self.start = nil
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: file.path)
        let origin = convert(p, from: nil)
        item.setDraggingFrame(NSRect(x: origin.x - 22, y: origin.y - 22, width: 44, height: 44), contents: icon)
        owner?.exporting = true
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.move, .copy] : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        owner?.exporting = false
        if let file { owner?.exportFinished(file, operation: operation) }
    }
}

struct DragHandle: NSViewRepresentable {
    let file: URL
    let owner: Controller
    func makeNSView(context: Context) -> FileHandleView { FileHandleView() }
    func updateNSView(_ view: FileHandleView, context: Context) {
        view.file = file
        view.owner = owner
    }
}

// Track the row inside our panel without starting a system-wide file drag.
struct RowGrip: NSViewRepresentable {
    let update: (CGFloat, Bool) -> Void
    final class Tracker: NSView {
        var onChange: ((CGFloat, Bool) -> Void)?
        private var startY: CGFloat?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds,cursor:.openHand) }
        override func mouseDown(with event:NSEvent) {
            startY = event.locationInWindow.y
        }
        override func mouseDragged(with event:NSEvent) {
            if let startY { onChange?(startY - event.locationInWindow.y, false) }
        }
        override func mouseUp(with event:NSEvent) {
            if let startY { onChange?(startY - event.locationInWindow.y, true) }
            startY = nil
        }
    }
    func makeNSView(context:Context) -> Tracker { Tracker() }
    func updateNSView(_ view:Tracker, context:Context) { view.onChange = update }
}
