import SwiftUI

enum Ink {
    static let background = Color(red: 0.048, green: 0.064, blue: 0.082)
    static let panel = Color(red: 0.091, green: 0.112, blue: 0.137)
    static let mint = Color(red: 0.45, green: 0.93, blue: 0.79)
    static let ice = Color(red: 0.49, green: 0.76, blue: 1)
    static let amber = Color(red: 1, green: 0.77, blue: 0.46)
    static let muted = Color(red: 0.64, green: 0.69, blue: 0.74)
    static let rule = Color.white.opacity(0.085)
}

struct Identity: View {
    var size: CGFloat = 34
    var body: some View {
        HStack(spacing: 10) {
            Image("Mark").resizable().frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).stroke(Ink.rule))
            Text("映伴").font(.system(size: size * 0.62, weight: .semibold, design: .rounded))
                .tracking(0.6)
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}

struct ConnectionBadge: View {
    let label: String
    let active: Bool
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(active ? Ink.mint : Ink.muted).frame(width: 6, height: 6)
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(active ? Ink.mint : Ink.muted)
        }
        .padding(.vertical, 6).padding(.horizontal, 11)
        .background((active ? Ink.mint : Color.white).opacity(0.075), in: Capsule())
    }
}

struct TransportChoice: View {
    @Binding var value: Transport
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Transport.allCases) { item in
                Button { value = item } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item == .usb ? "cable.connector" : "wifi")
                        Text(item.rawValue)
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(value == item ? Ink.mint : Ink.muted)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(value == item ? Ink.mint.opacity(0.12) : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.white.opacity(0.055), in: Capsule())
        .overlay(Capsule().stroke(Ink.rule))
        .animation(.easeOut(duration: 0.2), value: value)
    }
}

/// A single continuous wave crosses both displays.
struct PairingDiagram: View {
    var wireless: Bool
    var body: some View {
        Canvas { ctx, size in
            let factor = min(size.width / 310, size.height / 166)
            ctx.translateBy(x: (size.width - 310 * factor) / 2, y: (size.height - 166 * factor) / 2)
            ctx.scaleBy(x: factor, y: factor)
            func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
                Path(roundedRect: CGRect(x:x, y:y, width:w, height:h), cornerRadius: r)
            }
            let metal = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color(red:0.59,green:0.72,blue:0.76), Color(red:0.17,green:0.25,blue:0.29)]),
                startPoint: CGPoint(x:80,y:10), endPoint:CGPoint(x:160,y:140))
            ctx.fill(rounded(115,106,33,42,6), with: metal)
            ctx.fill(rounded(86,144,90,5,2.5), with: metal)
            let monitor = rounded(25,9,211,122,13)
            let phone = rounded(208,36,60,119,15)
            for (outer, inner) in [(monitor,rounded(30,14,201,112,9)), (phone,rounded(212,40,52,111,12))] {
                ctx.fill(outer, with: .color(Color(red:0.075,green:0.11,blue:0.15)))
                ctx.stroke(outer, with: metal, lineWidth: 1.8)
                ctx.fill(inner, with: .linearGradient(Gradient(colors: [
                    Color(red:0.11,green:0.28,blue:0.32), Color(red:0.05,green:0.13,blue:0.2)]),
                    startPoint: CGPoint(x:90,y:15),endPoint:CGPoint(x:165,y:120)))
                ctx.drawLayer { layer in
                    layer.clip(to: inner)
                    for i in 0...17 {
                        var path = Path()
                        let t = CGFloat(i)
                        path.move(to: CGPoint(x:23, y:86 + t * 1.9))
                        path.addCurve(to: CGPoint(x:155, y:69 + t * 1.9),
                                      control1: CGPoint(x:92,y:15 + t * 4),control2: CGPoint(x:96,y:127 - t * 0.8))
                        path.addCurve(to: CGPoint(x:276, y:70 + t * 3.0),
                                      control1:CGPoint(x:218,y:5 + t * 2.9),control2:CGPoint(x:228,y:107 - t))
                        layer.stroke(path, with: .linearGradient(Gradient(colors: [Ink.ice, Ink.mint, .cyan]),
                                     startPoint:CGPoint(x:28,y:45),endPoint:CGPoint(x:266,y:111)),
                                     style: StrokeStyle(lineWidth: 1.05))
                        layer.opacity *= 0.925
                    }
                }
            }
            ctx.fill(rounded(227,43,22,6,3), with: .color(.black))
            ctx.fill(rounded(227,146,22,1.6,1), with: .color(.white.opacity(0.65)))
            if wireless {
                ctx.draw(Image(systemName:"wifi").symbolRenderingMode(.monochrome)
                    .resizable(), in: CGRect(x:241,y:7,width:25,height:20))
            } else {
                var cord = Path()
                cord.move(to: CGPoint(x:238,y:155))
                cord.addCurve(to:CGPoint(x:189,y:132),control1:CGPoint(x:242,y:170),control2:CGPoint(x:189,y:167))
                ctx.stroke(cord, with:.color(Ink.mint.opacity(0.72)),lineWidth:2.6)
            }
        }
        .aspectRatio(310/166, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct LevelBar: View {
    let value: Double
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.13))
                Capsule().fill(LinearGradient(colors: [Ink.mint, value > 0.87 ? Ink.amber : Ink.mint],
                                             startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, min(1, value)) * proxy.size.width)
            }
        }
        .frame(height: 4)
        .accessibilityLabel("麦克风电平")
        .accessibilityValue("\(Int(value * 100))%")
    }
}
