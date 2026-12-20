import Foundation
import ForgeCore
import CoreGraphics
import ImageIO
import Vision
import CoreImage
import UniformTypeIdentifiers

func canvas(_ w: Int, _ h: Int, opaque: Bool) throws -> CGContext {
    guard w > 0, h > 0, w <= 32768, h <= 32768, w*h <= 60_000_000,
          let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw Failure.message("画布过大，请先拆分文档或缩小图片。")
    }
    ctx.interpolationQuality = .high
    if opaque {
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    }
    return ctx
}

func saveImage(_ image: CGImage?, _ dest: URL, _ type: UTType) throws {
    guard let image, let sink = CGImageDestinationCreateWithURL(dest as CFURL, type.identifier as CFString, 1, nil) else {
        throw Failure.message("无法创建图片。")
    }
    CGImageDestinationAddImage(sink, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
    guard CGImageDestinationFinalize(sink) else { throw Failure.message("图片保存失败。") }
}

private func foreground(_ image: CGImage) throws -> CGImage {
    let request = VNGenerateForegroundInstanceMaskRequest()
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do {
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else {
            throw Failure.message("未识别到清晰主体，请换一张背景更简单的照片。")
        }
        let buf = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
        let ci = CIImage(cvPixelBuffer: buf)
        if let out = CIContext().createCGImage(ci, from: ci.extent) { return out }
    } catch let error as Failure { throw error }
    catch { throw Failure.message("系统未能提取主体。请确认本机视觉模型可用，或尝试另一张照片。") }
    throw Failure.message("无法生成透明图片。")
}

func convertImage(_ file: URL, _ folder: URL, _ action: String) throws -> URL {
    guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString:Any],
          let width = props[kCGImagePropertyPixelWidth] as? Int,
          let height = props[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= 32768, height <= 32768, width*height <= 60_000_000 else {
        throw Failure.message("无法读取图片或尺寸超过 6000 万像素：\(file.lastPathComponent)")
    }
    let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
        kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceThumbnailMaxPixelSize:max(width,height)]
    guard let image = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) else {
        throw Failure.message("无法解码图片：\(file.lastPathComponent)")
    }
    let endings = ["jpeg":".jpg","tiff":".tif","webp":".webp","half":"-50%.png","cutout":"-透明.png"]
    guard let ending = endings[action] else { throw Failure.message("未知图片操作。") }
    let name = file.deletingPathExtension().lastPathComponent + ending
    return try Files.stage(in: folder, name: name) { temp in
        switch action {
        case "tiff": try saveImage(image, temp, .tiff)
        case "cutout": try saveImage(foreground(image), temp, .png)
        case "webp":
            let png = temp.appendingPathExtension("png")
            try saveImage(image, png, .png)
            let result = try run(base.appendingPathComponent("cwebp"), ["-quiet","-q","92",png.path,"-o",temp.path])
            guard result.0 == 0 else { throw Failure.message("WebP 编码失败。") }
        default:
            let ratio = action == "half" ? 2 : 1
            let w = max(1, image.width/ratio), h = max(1, image.height/ratio)
            let ctx = try canvas(w,h,opaque: action == "jpeg")
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            try saveImage(ctx.makeImage(),temp,action == "half" ? .png : .jpeg)
        }
    }
}
