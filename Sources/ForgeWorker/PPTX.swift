import Foundation
import ForgeCore
import PDFKit

// A picture-only slide per page, with a single blank master and layout.
func slides(_ file: URL, _ folder: URL, _ job:Request?) throws -> URL {
    let pdf = try document(file)
    let first = try RenderPage(pdf.page(at:0))
    let ratio = max(0.25, min(4, first.w/first.h))
    let cx = Int(12_192_000 * min(1,ratio)), cy = Int(12_192_000 / max(1,ratio))
    let rootNS = "http://schemas.openxmlformats.org/"
    let rel = rootNS+"officeDocument/2006/relationships"
    let ns = "xmlns:p=\"\(rootNS)presentationml/2006/main\" xmlns:a=\"\(rootNS)drawingml/2006/main\" xmlns:r=\"\(rel)\""
    let group = "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>"
    func relations(_ items: [(String,String)]) -> String {
        let rows = items.enumerated().map { i,pair in
            "<Relationship Id=\"rId\(i+1)\" Type=\"\(rel)/\(pair.0)\" Target=\"\(pair.1)\"/>"
        }.joined()
        return "<Relationships xmlns=\"\(rootNS)package/2006/relationships\">\(rows)</Relationships>"
    }
    return try Files.stage(in:folder,name:file.deletingPathExtension().lastPathComponent+".pptx") { dest in
        let root = dest.deletingLastPathComponent().appendingPathComponent("parts")
        func write(_ path:String, _ xml:String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try xml.write(to:url,atomically:false,encoding:.utf8)
        }
        var types = "<Types xmlns=\"\(rootNS)package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>"
        func part(_ name:String, _ kind:String, _ xml:String) throws {
            types += "<Override PartName=\"/ppt/\(name).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.\(kind)+xml\"/>"
            try write("ppt/"+name+".xml",xml)
        }
        try write("_rels/.rels",relations([("officeDocument","ppt/presentation.xml")]))
        try write("ppt/theme/theme1.xml",String(contentsOf:resources.appendingPathComponent("theme1.xml"),encoding:.utf8))
        try part("slideMasters/slideMaster1","slideMaster","""
        <p:sldMaster \(ns)><p:cSld><p:spTree>\(group)</p:spTree></p:cSld>
        <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
        <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst></p:sldMaster>
        """)
        try write("ppt/slideMasters/_rels/slideMaster1.xml.rels",relations([("slideLayout","../slideLayouts/slideLayout1.xml"),("theme","../theme/theme1.xml")]))
        try part("slideLayouts/slideLayout1","slideLayout","""
        <p:sldLayout \(ns) type="blank"><p:cSld name="Blank"><p:spTree>\(group)</p:spTree></p:cSld></p:sldLayout>
        """)
        try write("ppt/slideLayouts/_rels/slideLayout1.xml.rels",relations([("slideMaster","../slideMasters/slideMaster1.xml")]))
        try fm.createDirectory(at:root.appendingPathComponent("ppt/media"),withIntermediateDirectories:true)
        var refs = [("slideMaster","slideMasters/slideMaster1.xml")]
        var ids = ""
        for i in 1...pdf.pageCount {
            if let job { try progress(job,i-1,pdf.pageCount,"正在生成 · 第 \(i) / \(pdf.pageCount) 页") }
            try autoreleasepool {
                let page = try RenderPage(pdf.page(at:i-1))
                let scale = min(CGFloat(cx)/page.w,CGFloat(cy)/page.h)
                let w = Int(page.w*scale), h = Int(page.h*scale)
                let res = 2560/max(page.w,page.h)
                let pw = max(1, Int(page.w*res)), ph = max(1,Int(page.h*res))
                let ctx = try canvas(pw,ph,opaque:true)
                page.draw(ctx,in:CGRect(x:0,y:0,width:pw,height:ph))
                try saveImage(ctx.makeImage(),root.appendingPathComponent("ppt/media/page\(i).png"),.png)
                try part("slides/slide\(i)","slide","""
                <p:sld \(ns)><p:cSld><p:spTree>\(group)<p:pic><p:nvPicPr><p:cNvPr id="2" name="Page \(i)"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>
                <p:blipFill><a:blip r:embed="rId2"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
                <p:spPr><a:xfrm><a:off x="\((cx-w)/2)" y="\((cy-h)/2)"/><a:ext cx="\(w)" cy="\(h)"/></a:xfrm>
                <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic></p:spTree></p:cSld></p:sld>
                """)
                try write("ppt/slides/_rels/slide\(i).xml.rels",relations([("slideLayout","../slideLayouts/slideLayout1.xml"),("image","../media/page\(i).png")]))
            }
            ids += "<p:sldId id=\"\(255+i)\" r:id=\"rId\(i+1)\"/>"
            refs.append(("slide","slides/slide\(i).xml"))
        }
        try part("presentation","presentation.main","""
        <p:presentation \(ns)><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>
        <p:sldIdLst>\(ids)</p:sldIdLst><p:sldSz cx="\(cx)" cy="\(cy)"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """)
        try write("ppt/_rels/presentation.xml.rels",relations(refs))
        try write("[Content_Types].xml",types+"</Types>")
        let zip = dest.appendingPathExtension("zip")
        guard try run(URL(fileURLWithPath:"/usr/bin/zip"),["-q","-0","-r",zip.path,"."],cwd:root).0 == 0 else { throw Failure.message("生成 PPTX 失败。") }
        try fm.moveItem(at:zip,to:dest)
    }
}
