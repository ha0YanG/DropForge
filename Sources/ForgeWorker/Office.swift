import Foundation
import AppKit
import PDFKit

// Only a private copy is opened. The script receives paths as typed arguments.
@MainActor
func officeExport(_ file:URL, _ pdf:URL) -> Bool {
    let word = """
    on renderDocument(srcPath, dstPath, fileNameOnly)
        set src to srcPath
        set dst to dstPath
        set docName to fileNameOnly
        with timeout of 120 seconds
            tell application id "com.microsoft.Word"
                open file name src confirm conversions false read only true add to recent files false
                try
                    set workDoc to document docName
                    save as workDoc file name dst file format format PDF add to recent files false
                    close workDoc saving no
                    return true
                on error
                    try
                        close document docName saving no
                    end try
                    return false
                end try
            end tell
        end timeout
    end renderDocument
    """
    let pages = """
    on renderDocument(srcPath, dstPath, fileNameOnly)
        set src to POSIX file (srcPath)
        set dst to POSIX file (dstPath)
        with timeout of 120 seconds
            tell application id "com.apple.iWork.Pages"
                set workDoc to open src
                try
                    export workDoc to dst as PDF
                on error
                    close workDoc saving no
                    return false
                end try
                close workDoc saving no
                return true
            end tell
        end timeout
    end renderDocument
    """
    let copy = pdf.deletingLastPathComponent().appendingPathComponent("DropForge-"+UUID().uuidString).appendingPathExtension(file.pathExtension)
    guard (try? fm.copyItem(at:file,to:copy)) != nil else { return false }
    for (bundle,code) in [("com.microsoft.Word",word),("com.apple.iWork.Pages",pages)] {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle) != nil,
              let script = NSAppleScript(source:code) else { continue }
        let output = pdf.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".pdf")
        // AppleScript subroutine event codes ascr, psbr and snam.
        let event = NSAppleEventDescriptor(eventClass:0x61736372,eventID:0x70736272,targetDescriptor:nil,returnID:AEReturnID(kAutoGenerateReturnID),transactionID:AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string:"renderdocument"),forKeyword:0x736E616D)
        let args = NSAppleEventDescriptor.list()
        for (i,value) in [copy.path,output.path,copy.lastPathComponent].enumerated() {
            args.insert(NSAppleEventDescriptor(string:value),at:i+1)
        }
        event.setParam(args,forKeyword:AEKeyword(keyDirectObject))
        var err: NSDictionary?
        _ = script.executeAppleEvent(event,error:&err)
        if err == nil, fm.fileExists(atPath:output.path), (try? document(output)) != nil,
           (try? fm.moveItem(at:output,to:pdf)) != nil { return true }
    }
    return false
}
