import AppKit

/// Share a directory descriptor for large batches. The inode check also
/// catches a replacement at the original path before the event is delivered.
@MainActor
final class DirectoryWatch {
    private let source: DispatchSourceFileSystemObject
    private var pending:Task<Void,Never>?
    var entries = [URL:UInt64]()
    init?(folder:URL, changed:@escaping @MainActor ([URL])->Void) {
        let fd = open(folder.path,O_EVTONLY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,
            eventMask:[.write,.delete,.rename,.revoke],queue:.main)
        source.setCancelHandler { Darwin.close(fd) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pending == nil else { return }
                self.pending = Task { [weak self] in
                    try? await Task.sleep(for:.milliseconds(90))
                    guard let self else { return }
                    let snapshot = self.entries
                    self.pending = nil
                    let removed = await Task.detached(priority:.utility) {
                        snapshot.compactMap { url,inode in ShelfEntry.identity(url) != inode ? url : nil }
                    }.value
                    changed(removed.filter { self.entries[$0] == snapshot[$0] })
                }
            }
        }
        source.resume()
    }
    func stop() { source.cancel(); pending?.cancel() }
}
