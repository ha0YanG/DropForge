import AppKit
import ForgeCore

// Only file identities travel back to the menu bar. Forms, passwords and
// parameters are never part of a suspended session.
struct ShelfEntry: Codable, Sendable {
    let url: URL
    let inode: UInt64?
    static func identity(_ url:URL) -> UInt64? {
        var info = stat()
        return lstat(url.path,&info) == 0 ? UInt64(info.st_ino) : nil
    }
}

struct PanelCommand: Codable, Sendable {
    enum Action:String,Codable { case toggle, drag, enter, receive, reopen }
    let action: Action
    var anchor: CGRect?
    var files: [URL] = []
    var initialChange: Int = -1
    var sequence: Int = 0
    var restore: [ShelfEntry]?
    var note: String?
}

struct PanelUpdate: Codable, Sendable {
    let sequence: Int
    var count = 0
    var blink = false
    var quit = false
    var shelf: [ShelfEntry]?
    var note: String?
    func send() {
        if let data = try? JSONEncoder().encode(self) {
            try? FileHandle.standardOutput.write(contentsOf:data+Data([10]))
        }
    }
}

// A private pair of pipes is created by the resident process. Each endpoint
// reads off the main thread. EOF is also the shutdown signal.
private func listen<Message:Decodable & Sendable>(_ handle:FileHandle,
            receive:@escaping @MainActor @Sendable (Message?) -> Void) {
    DispatchQueue.global(qos:.userInitiated).async {
        var buffer = Data()
        let decoder = JSONDecoder()
        while true {
            let bytes = handle.availableData
            if bytes.isEmpty { break }
            buffer.append(bytes)
            while let index = buffer.firstIndex(of:10) {
                let line = buffer.prefix(upTo:index)
                if let message = try? decoder.decode(Message.self,from:line) {
                    DispatchQueue.main.async { receive(message) }
                }
                buffer.removeFirst(line.count+1)
            }
        }
        DispatchQueue.main.async { receive(nil) }
    }
}

@MainActor
final class PanelBridge {
    private var process:Process?
    private var input:FileHandle?
    private var sequence = 0
    private var shelf = [ShelfEntry]()
    private var note:String?
    private let sending = DispatchQueue(label:"DropForge.panel.commands")
    var running:Bool { process != nil }
    var changed: ((Int,Bool)->Void)?

    func send(_ action:PanelCommand.Action, anchor:CGRect?, files:[URL] = [], initialChange:Int = -1) {
        sequence += 1
        var command = PanelCommand(action:action,anchor:anchor,files:files,initialChange:initialChange,sequence:sequence)
        do {
            if process == nil || process?.isRunning != true {
                let child = Process(), stdin = Pipe(), stdout = Pipe()
                child.executableURL = Bundle.main.executableURL
                child.arguments = ["--panel"]
                child.standardInput = stdin
                child.standardOutput = stdout
                child.standardError = FileHandle.nullDevice
                try child.run()
                process = child
                input = stdin.fileHandleForWriting
                _ = fcntl(stdin.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
                command.restore = shelf
                command.note = note
                listen(stdout.fileHandleForReading) { [weak self,weak child] (event:PanelUpdate?) in
                    guard let self, let child, self.process === child else { return }
                    guard let event else { self.disconnect(); return }
                    self.changed?(event.count,event.blink)
                    if event.quit { NSApp.terminate(nil); return }
                    // A click sent during the idle handshake keeps this session alive.
                    if let entries = event.shelf, event.sequence == self.sequence {
                        self.shelf = entries
                        self.note = event.note
                        self.disconnect()
                    }
                }
            }
            let data = try JSONEncoder().encode(command)+Data([10])
            if let input { sending.async { try? input.write(contentsOf:data) } }
        } catch {
            let alert = NSAlert(error:error)
            alert.runModal()
        }
    }

    func disconnect() {
        let handle = input
        sending.async { try? handle?.close() }
        input = nil
        process = nil
        changed?(0,false)
    }
}

extension Controller {
    func startPanelListener() {
        _ = fcntl(STDOUT_FILENO,F_SETNOSIGPIPE,1)
        listen(FileHandle.standardInput) { [weak self] (command:PanelCommand?) in
            guard let self else { return }
            guard let command else { if !self.terminating { NSApp.terminate(nil) }; return }
            self.handle(command)
        }
    }

    func reportPanelState() {
        let seq = panelSequence
        PanelUpdate(sequence:seq,count:jobs.count,blink:busy && page == nil && (canHide || hiddenProgress)).send()
        parkTimer?.cancel()
        guard page == nil && !busy else { return }
        parkTimer = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(8)) } catch { return }
            guard let self, self.panelSequence == seq, self.page == nil, !self.busy else { return }
            guard self.tools.isEmpty, self.sharing == nil, !self.pickingFolder, !self.exporting, NSApp.modalWindow == nil,
                  !NSApp.windows.contains(where:{ $0.isVisible && $0.isKeyWindow }),
                  NSEvent.pressedMouseButtons == 0 else {
                self.reportPanelState()
                return
            }
            let entries = self.results.map { url in
                ShelfEntry(url:url,inode:self.missing.contains(url) ? nil : ShelfEntry.identity(url))
            }
            PanelUpdate(sequence:seq,shelf:entries,note:self.resultNote).send()
        }
    }

    func quit() {
        if isPanelProcess { PanelUpdate(sequence:panelSequence,quit:true).send() }
        NSApp.terminate(nil)
    }
}
