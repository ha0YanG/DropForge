import Foundation
import AppKit
import ForgeCore
import PDFKit
import CoreText

private func pandoc(_ source: URL, _ input: String, _ format: String, _ out: URL) -> Bool {
    let paths = ["/opt/homebrew/bin/pandoc", "/usr/local/bin/pandoc"]
    guard let path = paths.first(where:{ fm.isExecutableFile(atPath:$0) }) else { return false }
    // Constrain the reader to the explicitly supplied file and Pandoc's own data.
    let args = ["--sandbox","--wrap=none","--from="+input,"--to="+format,"--output="+out.path,source.path]
    let result = try? run(URL(fileURLWithPath:path),format == "rtf" ? ["--standalone"]+args : args,cwd:out.deletingLastPathComponent())
    return result?.0 == 0 && fm.fileExists(atPath:out.path)
}

@MainActor
private func loadWord(_ file: URL) throws -> NSAttributedString {
    let kind: NSAttributedString.DocumentType = file.pathExtension.lowercased() == "doc" ? .docFormat : .officeOpenXML
    guard let text = try? NSAttributedString(url:file,options:[.documentType:kind],documentAttributes:nil),
          text.length > 0 else { throw Failure.message("无法读取 Word 文档，请确认文件完整且未加密。") }
    return text
}

@MainActor
private func basicMarkdown(_ file: URL) throws -> NSAttributedString {
    let source = try String(contentsOf:file,encoding:.utf8)
    let text = NSMutableAttributedString()
    var code = false
    for raw in source.components(separatedBy:.newlines) {
        if raw.hasPrefix("```") || raw.hasPrefix("~~~") { code.toggle(); continue }
        let hashes = raw.prefix(while: { $0 == "#" }).count
        let heading = !code && (1...6).contains(hashes) && raw.dropFirst(hashes).first == " "
        let bullet = !code && ["- ","* ","+ "].contains(String(raw.prefix(2)))
        var line = heading ? String(raw.dropFirst(hashes+1)) : (bullet ? "• " + raw.dropFirst(2) : raw)
        if !code, let parsed = try? AttributedString(markdown:line,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace)) {
            line = String(parsed.characters)
        }
        let font: NSFont = code ? .monospacedSystemFont(ofSize:10.5,weight:.regular)
            : heading ? .boldSystemFont(ofSize:CGFloat(max(13,25-hashes*3))) : .systemFont(ofSize:12)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.paragraphSpacing = heading ? 9 : 3
        style.headIndent = bullet ? 14 : 0
        text.append(NSAttributedString(string:line+"\n",attributes:[.font:font,.paragraphStyle:style,.foregroundColor:NSColor.black]))
    }
    return text
}

@MainActor
private func renderPDF(_ text: NSAttributedString, _ file: URL) throws {
    let storage = NSTextStorage(attributedString:text)
    let layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    var page = CGRect(x:0,y:0,width:595.28,height:841.89)
    guard text.length > 0, let context = CGContext(file as CFURL,mediaBox:&page,nil) else {
        throw Failure.message("文档为空或无法写入 PDF。")
    }
    defer { context.closePDF() }
    let total = layout.numberOfGlyphs
    var done = 0
    while done < total {
        let box = NSTextContainer(size:NSSize(width:page.width-100,height:page.height-100))
        box.lineFragmentPadding = 0
        layout.addTextContainer(box)
        let range = layout.glyphRange(for:box)
        guard NSMaxRange(range) > done, layout.textContainers.count <= 2000 else {
            throw Failure.message("文档过长或有超出页面范围的内容。")
        }
        context.beginPDFPage(nil)
        context.saveGState()
        context.setFillColor(gray:1,alpha:1)
        context.fill(page)
        context.translateBy(x:0,y:page.height)
        context.scaleBy(x:1,y:-1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:context,flipped:true)
        NSAppearance(named:.aqua)?.performAsCurrentDrawingAppearance {
            layout.drawBackground(forGlyphRange:range,at:NSPoint(x:50,y:50))
            layout.drawGlyphs(forGlyphRange:range,at:NSPoint(x:50,y:50))
        }
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
        context.endPDFPage()
        done = NSMaxRange(range)
    }
}

@MainActor
private func plainWordMarkdown(_ text: NSAttributedString) -> String {
    let body = text.string as NSString
    var lines = [String]()
    var start = 0
    while start < body.length {
        let range = body.paragraphRange(for:NSRange(location:start,length:0))
        let line = body.substring(with:range).trimmingCharacters(in:.whitespacesAndNewlines)
        let attrs = text.attributes(at:start,effectiveRange:nil)
        let font = attrs[.font] as? NSFont
        let style = attrs[.paragraphStyle] as? NSParagraphStyle
        var prefix = ""
        if let style, (1...6).contains(style.headerLevel) {
            prefix = String(repeating:"#",count:style.headerLevel)+" "
        } else if let font, font.pointSize >= 16 {
            prefix = font.pointSize >= 20 ? "# " : "## "
        } else if let style, !style.textLists.isEmpty { prefix = "- " }
        lines.append(prefix+line)
        start = NSMaxRange(range)
    }
    return lines.joined(separator:"\n\n")
}

@MainActor
func convertDocument(_ file:URL, _ folder:URL, _ action:String, _ notes: inout Set<String>, useOffice:Bool) throws -> URL {
    let stem = file.deletingPathExtension().lastPathComponent
    let ext = ["md_docx":"docx","md_txt":"txt","md_pdf":"pdf","word_md":"md","word_pdf":"pdf","word_long":"png"][action]!
    let name = stem + (action == "word_long" ? "-长图" : "") + "." + ext
    return try Files.stage(in:folder,name:name) { dest in
        let dir = dest.deletingLastPathComponent()
        let docx = dir.appendingPathComponent("source.docx")
        let pdf = dir.appendingPathComponent("render.pdf")
        let whole: (NSAttributedString) -> NSRange = { NSRange(location:0,length:$0.length) }
        if action.hasPrefix("md_") {
            let md = "gfm-raw_html"
            if action == "md_txt" {
                if !pandoc(file,md,"plain",dest) {
                    try basicMarkdown(file).string.write(to:dest,atomically:true,encoding:.utf8)
                    notes.insert("已使用系统简版排版。")
                }
                return
            }
            if action == "md_docx" {
                if !pandoc(file,md,"docx",dest) {
                    let text = try basicMarkdown(file)
                    try text.data(from:whole(text),documentAttributes:[.documentType:NSAttributedString.DocumentType.officeOpenXML]).write(to:dest)
                    notes.insert("已使用系统简版排版。")
                }
                return
            }
            let rtf = dir.appendingPathComponent("content.rtf")
            let text: NSAttributedString
            if pandoc(file,md,"rtf",rtf),
               let rich = try? NSAttributedString(url:rtf,options:[.documentType:NSAttributedString.DocumentType.rtf],documentAttributes:nil),
               rich.length > 0 {
                text = rich
            } else {
                text = try basicMarkdown(file)
                notes.insert("已使用系统简版排版。")
            }
            try renderPDF(text,pdf)
        } else if action == "word_md" {
            let legacy = file.pathExtension.lowercased() == "doc"
            if legacy {
                let text = try loadWord(file)
                try text.data(from:whole(text),documentAttributes:[.documentType:NSAttributedString.DocumentType.officeOpenXML]).write(to:docx)
            }
            if !pandoc(legacy ? docx : file,"docx","gfm",dest) {
                try plainWordMarkdown(loadWord(file)).write(to:dest,atomically:true,encoding:.utf8)
                notes.insert("已使用系统简版排版。")
            }
            return
        } else {
            if !useOffice || !officeExport(file,pdf) {
                try renderPDF(loadWord(file),pdf)
                notes.insert("已用系统排版，请核对分页和表格。")
            }
        }
        _ = try document(pdf)
        if action == "word_long" {
            let png = try longImage(pdf,dir)
            try fm.moveItem(at:png,to:dest)
        } else { try fm.moveItem(at:pdf,to:dest) }
    }
}
