// Logo görselini macOS uygulama simgesi ölçüsüne getirir.
//   make-icon <girdi.png> <çıktı.png>
// - Görseldeki kare alanı (tile) saydamlık yoğunluğundan bulur; dışındaki kırıntıları atar.
// - Alanı 1024'lük tuvalde Apple ölçüsüne (824 px, ortada) oturtur.
// - Kenarları temiz yuvarlatılmış köşeli bir maskeyle keser ve hafif gölge ekler.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 3 || args.count == 4 else {
    print("Kullanım: make-icon <girdi.png> <çıktı.png> [AppIcon.iconset klasörü]")
    exit(1)
}

func writePNG(_ image: CGImage, to path: String) -> Bool {
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                     UTType.png.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest)
}

guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("Görsel okunamadı: \(args[1])")
    exit(1)
}

let w = image.width, h = image.height
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

// 1) Piksel verisini oku (bellekte ilk satır = görselin üst satırı).
var pixels = [UInt8](repeating: 0, count: w * h * 4)
pixels.withUnsafeMutableBytes { buf in
    let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                        bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
}

// 2) Saydamlık istatistiği ve kare alanın sınırları.
var transparent = 0, partial = 0, opaque = 0
var rowCount = [Int](repeating: 0, count: h)
var colCount = [Int](repeating: 0, count: w)
for y in 0..<h {
    for x in 0..<w {
        let a = pixels[(y * w + x) * 4 + 3]
        if a == 0 { transparent += 1 } else if a < 200 { partial += 1 } else { opaque += 1 }
        if a >= 200 { rowCount[y] += 1; colCount[x] += 1 }
    }
}
let total = Double(w * h)
print(String(format: "Boyut %dx%d | saydam %.1f%% | yarı saydam %.1f%% | opak %.1f%%",
             w, h, Double(transparent) / total * 100, Double(partial) / total * 100, Double(opaque) / total * 100))

// Bir satır/sütun, genişliğin %30'undan fazlası opaksa kare alana aittir (kırıntılar bu eşiği geçemez).
let rows = (0..<h).filter { rowCount[$0] > w * 3 / 10 }
let cols = (0..<w).filter { colCount[$0] > h * 3 / 10 }
guard let top = rows.first, let bottom = rows.last, let left = cols.first, let right = cols.last else {
    print("Kare alan bulunamadı")
    exit(1)
}
print("Kare alan: x \(left)…\(right), y \(top)…\(bottom) (\(right - left + 1)x\(bottom - top + 1))")

// Kenardaki yumuşak saçakları da dışarıda bırakmak için birkaç piksel içeriden kırp.
let inset = 6
let cropRect = CGRect(x: left + inset, y: top + inset,
                      width: right - left + 1 - 2 * inset, height: bottom - top + 1 - 2 * inset)
guard let tile = image.cropping(to: cropRect) else {
    print("Kırpılamadı")
    exit(1)
}

// 3) 1024 tuval, Apple simge ızgarası: 824 px kare, ortada, köşe yarıçapı ~%22,4.
//    Maske kaynağın köşelerinden biraz daha yuvarlak: köşe kırıntıları da kesilir.
let canvas = 1024
let tileSize: CGFloat = 824
let origin = (CGFloat(canvas) - tileSize) / 2
let tileRect = CGRect(x: origin, y: origin, width: tileSize, height: tileSize)
let radius = tileSize * 0.235

let out = CGContext(data: nil, width: canvas, height: canvas, bitsPerComponent: 8,
                    bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo)!
out.interpolationQuality = .high
out.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: CGColor(gray: 0, alpha: 0.30))
out.beginTransparencyLayer(auxiliaryInfo: nil)
out.addPath(CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
out.clip()
out.draw(tile, in: tileRect)
out.endTransparencyLayer()

guard let result = out.makeImage(), writePNG(result, to: args[2]) else {
    print("Yazılamadı: \(args[2])")
    exit(1)
}
print("Yazıldı: \(args[2])")

// 4) İstenirse macOS'un beklediği tüm boyutlarla .iconset klasörü.
if args.count == 4 {
    let iconset = args[3]
    try? FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = base * scale
            let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                                bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo)!
            ctx.interpolationQuality = .high
            ctx.draw(result, in: CGRect(x: 0, y: 0, width: px, height: px))
            let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
            guard let img = ctx.makeImage(), writePNG(img, to: "\(iconset)/\(name)") else {
                print("Yazılamadı: \(name)")
                exit(1)
            }
        }
    }
    print("Iconset hazır: \(iconset)")
}
