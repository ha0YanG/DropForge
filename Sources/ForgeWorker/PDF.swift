import Foundation
import PDFKit
import ForgeCore
import CoreGraphics

func document(_ url: URL) throws -> PDFDocument {
    guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
        throw Failure.message("PDF 已锁定、损坏或没有页面：\(url.lastPathComponent)")
    }
    guard doc.allowsCopying else { throw Failure.message("该 PDF 不允许复制内容。") }
    return doc
}

func writePDF(_ doc: PDFDocument, folder: URL, name: String) throws -> URL {
    try Files.stage(in: folder, name: name) { temp in
        guard doc.write(to: temp), PDFDocument(url: temp)?.pageCount == doc.pageCount else {
            throw Failure.message("保存 PDF 失败。")
        }
    }
}

func mergePDF(_ files: [URL], _ folder: URL, _ job:Request) throws -> URL {
    let merged = PDFDocument()
    for (index,file) in files.enumerated() {
        try progress(job,index,files.count,"正在合并 · "+file.lastPathComponent)
        let doc = try document(file)
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { throw Failure.message("读取 PDF 页面失败。") }
            merged.insert(page, at: merged.pageCount)
        }
    }
    return try writePDF(merged,folder: folder,name: files[0].deletingPathExtension().lastPathComponent+"-合并.pdf")
}

func splitPDF(_ file: URL, _ folder: URL, _ spec: String, _ outputs: inout [URL], _ job:Request) throws {
    let doc = try document(file)
    let cuts = try splitPoints(spec,pageCount:doc.pageCount) + [doc.pageCount]
    var start = 0
    for end in cuts {
        try progress(job,start,doc.pageCount,"正在拆分 · 第 \(start+1)–\(end) 页")
        let part = PDFDocument()
        for i in start..<end {
            guard let page = doc.page(at:i)?.copy() as? PDFPage else { throw Failure.message("读取 PDF 页面失败。") }
            part.insert(page, at:part.pageCount)
        }
        let name = file.deletingPathExtension().lastPathComponent+"-第\(start+1)-\(end)页.pdf"
        outputs.append(try writePDF(part,folder:folder,name:name))
        start = end
    }
}

struct RenderPage {
    let page: CGPDFPage
    let w,h: CGFloat
    init(_ page: PDFPage?) throws {
        guard let ref = page?.pageRef else { throw Failure.message("PDF 页面无法渲染。") }
        self.page = ref
        let box = ref.getBoxRect(.cropBox)
        let rotated = ref.rotationAngle % 180 != 0
        w = rotated ? box.height : box.width
        h = rotated ? box.width : box.height
        guard w >= 1, h >= 1, w <= 1_000_000, h <= 1_000_000 else { throw Failure.message("PDF 页面尺寸异常。") }
    }
    func draw(_ ctx: CGContext, in rect: CGRect) {
        ctx.saveGState()
        ctx.clip(to:rect)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect:rect, rotate:0, preserveAspectRatio:true))
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }
}

func longImage(_ file: URL, _ folder: URL, _ job:Request? = nil) throws -> URL {
    let doc = try document(file)
    guard doc.pageCount <= 500 else { throw Failure.message("请先拆分 PDF，再导出长图。") }
    let pages = try (0..<doc.pageCount).map { try RenderPage(doc.page(at:$0)) }
    let w = pages.map(\.w).max()!, h = pages.reduce(CGFloat(0)) { $0 + $1.h }
    let scale = min(2, 8192/w, 32000/h, sqrt(55_000_000/(w*h)))
    guard w*scale >= min(240,w), pages.allSatisfy({ $0.h*scale >= 1 }) else {
        throw Failure.message("长图过长会导致文字难以辨认，请先拆分 PDF。")
    }
    let width = Int(ceil(w*scale)), height = Int(ceil(h*scale))
    let ctx = try canvas(width,height,opaque:true)
    var y = CGFloat(height)
    for (index,page) in pages.enumerated() {
        if let job { try progress(job,index,pages.count,"正在渲染 · 第 \(index+1) / \(pages.count) 页") }
        y -= page.h*scale
        page.draw(ctx,in:CGRect(x:(CGFloat(width)-page.w*scale)/2,y:y,width:page.w*scale,height:page.h*scale))
    }
    return try Files.stage(in:folder,name:file.deletingPathExtension().lastPathComponent+"-长图.png") {
        try saveImage(ctx.makeImage(),$0,.png)
    }
}
