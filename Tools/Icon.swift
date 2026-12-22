import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Art")
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ value: Int) -> CGColor {
    CGColor(colorSpace: rgb, components: [CGFloat(value >> 16) / 255, CGFloat((value >> 8) & 255) / 255,
                                           CGFloat(value & 255) / 255, 1])!
}

func draw(_ pixels: Int, mac: Bool, at url: URL) throws {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let unit = CGFloat(pixels) / 1024
    context.scaleBy(x: unit, y: unit)
    if mac {
        context.translateBy(x: 100, y: 100)
        context.scaleBy(x: 824/1024, y: 824/1024)
    }
    func path(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }
    func fill(_ path: CGPath, _ tint: Int) {
        context.addPath(path)
        context.setFillColor(color(tint))
        context.fillPath()
    }
    func gradient(_ path: CGPath, _ colors: [Int], _ start: CGPoint, _ end: CGPoint) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        let g = CGGradient(colorsSpace: rgb, colors: colors.map(color) as CFArray, locations: nil)!
        context.drawLinearGradient(g, start: start, end: end, options: [.drawsAfterEndLocation,.drawsBeforeStartLocation])
        context.restoreGState()
    }
    let square = path(0, 0, 1024, 1024, mac ? 224 : 0)
    if mac {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -14 * unit), blur: 32 * unit, color: CGColor(gray: 0, alpha: 0.3))
        fill(square,0x0D1726)
        context.restoreGState()
    }
    gradient(square, [0x22464D,0x112734,0x0B131F], CGPoint(x: 80,y:1030), CGPoint(x:890,y:20))
    let display = path(126, 311, 676, 488, 105)
    gradient(display,[0xF4FFF9,0x99EBD6], CGPoint(x:250,y:740), CGPoint(x:670,y:315))
    fill(path(188,374,552,363,51),0x112836)
    fill(path(289,202,320,59,30),0xAFF2E3)
    context.setLineCap(.round)
    context.setLineWidth(36)
    let lengths: [CGFloat] = [48,140,228,115,64]
    for i in 0..<lengths.count {
        let x = CGFloat(267 + i * 68)
        context.setStrokeColor(color(i < 2 ? 0x7FE9E3 : 0x83F4C7))
        context.move(to: CGPoint(x:x,y:555-lengths[i]/2))
        context.addLine(to: CGPoint(x:x,y:555+lengths[i]/2))
        context.strokePath()
    }
    fill(path(588,152,342,535,105),0x102332)
    gradient(path(626,190,266,459,72),[0xA5FFDD,0x53E4CA,0x3DC4D1], CGPoint(x:695,y:625),CGPoint(x:875,y:215))
    fill(path(685,451,148,148,74),0x113444)
    fill(path(721,487,76,76,38),0x5BC8C7)
    fill(path(721,535,31,31,16),0xD9FFF8)
    fill(path(706,231,106,21,11),0x12535F)
    let result = NSBitmapImageRep(cgImage: context.makeImage()!)
    try result.representation(using: .png, properties: [:])!.write(to: url)
}

func save(_ contents: Any, to dir: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted,.sortedKeys])
    try data.write(to: dir.appendingPathComponent("Contents.json"))
}
let info: [String: Any] = ["author": "xcode", "version": 1]
for mac in [true,false] {
    let assets = root.appendingPathComponent(mac ? "Mac.xcassets" : "Mobile.xcassets")
    let icon = assets.appendingPathComponent("AppIcon.appiconset")
    let mark = assets.appendingPathComponent("Mark.imageset")
    for dir in [icon,mark] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    try save(["info":info],to:assets)
    var icons = [[String:String]]()
    if mac {
        for size in [16,32,128,256,512] {
            for scale in 1...2 {
                let file = "\(size)-\(scale).png"
                try draw(size * scale, mac:true, at:icon.appendingPathComponent(file))
                icons.append(["size":"\(size)x\(size)","idiom":"mac","scale":"\(scale)x","filename":file])
            }
        }
    } else {
        try draw(1024, mac:false, at:icon.appendingPathComponent("Icon.png"))
        icons.append(["size":"1024x1024","idiom":"universal","platform":"ios","filename":"Icon.png"])
    }
    try save(["info":info,"images":icons],to:icon)
    try draw(192, mac:false, at:mark.appendingPathComponent("Mark.png"))
    try save(["info":info,"images":[["idiom":"universal","filename":"Mark.png","scale":"1x"]]],to:mark)
}
