import AppKit

@MainActor func render(_ pixels: Int, name: String) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    g.cgContext.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
    func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat(rgb >> 8 & 255)/255, blue: CGFloat(rgb & 255)/255, alpha: 1)
    }
    func path(_ vertices: [(CGFloat,CGFloat)]) -> NSBezierPath {
        let p = NSBezierPath()
        for (i,v) in vertices.enumerated() {
            let point = NSPoint(x:v.0,y:v.1)
            if i == 0 { p.move(to:point) } else { p.line(to:point) }
        }
        p.close()
        p.lineJoinStyle = .round
        return p
    }
    let tile = NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824), xRadius:190,yRadius:190)
    NSGradient(colors:[color(0x55E6F7),color(0x127BEE),color(0x3134BC)])!.draw(in:tile,angle:-72)
    NSColor.white.withAlphaComponent(0.40).setStroke()
    tile.lineWidth = 6
    tile.stroke()
    let tray = path([(249,409),(410,409),(436,345),(588,345),(614,409),(775,409),(753,257),(271,257)])
    NSGradient(starting:color(0xFFFFFF),ending:color(0xA3D9FF))!.draw(in:tray,angle:-90)
    color(0xC6E9FF).setStroke()
    tray.lineWidth=23
    tray.stroke()
    let arrow = path([(450,750),(574,750),(574,595),(686,595),(512,427),(338,595),(450,595)])
    NSColor.white.setFill()
    NSColor.white.setStroke()
    arrow.lineWidth=26
    arrow.fill()
    arrow.stroke()
    g.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using:.png,properties:[:])!.write(to: URL(fileURLWithPath:"DropForge.iconset/"+name+".png"))
}
for s in [16,32,128,256,512] {
    try render(s,name:"icon_\(s)x\(s)")
    try render(s*2,name:"icon_\(s)x\(s)@2x")
}
