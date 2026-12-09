import SwiftUI

/// A provider's mark, shown in front of its section title in the popover.
struct ProviderLogoView: View {
    let logo: ProviderLogo

    var body: some View {
        Group {
            switch logo {
            case .claude:
                LogoArt.claude
                    .fill(Color(hex: 0xD97757))
            case .antigravity:
                AntigravityMark()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Antigravity's arch: soft color blobs clipped to the arch outline, as in the official mark.
private struct AntigravityMark: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / LogoArt.gridSize
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            context.clip(to: LogoArt.antigravityArch.path.applying(transform))
            for blob in LogoArt.antigravityBlobs {
                var layer = context
                layer.addFilter(.blur(radius: blob.blur * scale))
                layer.fill(blob.path.applying(transform), with: .color(blob.color))
            }
        }
    }
}

/// A path on the logos' 24 × 24 design grid, scaled to fit the view.
private struct LogoShape: Shape {
    let path: Path

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / LogoArt.gridSize
        return path.applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale)
        )
    }
}

/// Vector data for the logos, in SVG path syntax on a 24 × 24 grid.
private enum LogoArt {
    static let gridSize: CGFloat = 24

    struct Blob {
        let color: Color
        let blur: CGFloat
        let path: Path

        init(color: UInt32, blur: CGFloat, path: String) {
            self.color = Color(hex: color)
            self.blur = blur
            self.path = Path(svg: path)
        }
    }

    static let claude = LogoShape(path: Path(svg: "m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z"))

    static let antigravityArch = LogoShape(path: Path(svg: "M21.751 22.607c1.34 1.005 3.35.335 1.508-1.508C17.73 15.74 18.904 1 12.037 1 5.17 1 6.342 15.74.815 21.1c-2.01 2.009.167 2.511 1.507 1.506 5.192-3.517 4.857-9.714 9.715-9.714 4.857 0 4.522 6.197 9.714 9.715z"))

    /// Back to front; each is blurred by `blur` grid units.
    static let antigravityBlobs: [Blob] = [
        Blob(color: 0xFFE432, blur: 1.117, path: "M-1.018-3.992c-.408 3.591 2.686 6.89 6.91 7.37 4.225.48 7.98-2.043 8.387-5.633.408-3.59-2.686-6.89-6.91-7.37-4.225-.479-7.98 2.043-8.387 5.633z"),
        Blob(color: 0xFC413D, blur: 5.4, path: "M15.269 7.747c1.058 4.557 5.691 7.374 10.348 6.293 4.657-1.082 7.575-5.653 6.516-10.21-1.058-4.556-5.691-7.374-10.348-6.292-4.657 1.082-7.575 5.653-6.516 10.21z"),
        Blob(color: 0x00B95C, blur: 4.591, path: "M-12.443 10.804c1.338 4.703 7.36 7.11 13.453 5.378 6.092-1.733 9.947-6.95 8.61-11.652C8.282-.173 2.26-2.58-3.833-.848-9.925.884-13.78 6.1-12.443 10.804z"),
        Blob(color: 0x00B95C, blur: 4.591, path: "M-12.443 10.804c1.338 4.703 7.36 7.11 13.453 5.378 6.092-1.733 9.947-6.95 8.61-11.652C8.282-.173 2.26-2.58-3.833-.848-9.925.884-13.78 6.1-12.443 10.804z"),
        Blob(color: 0x00B95C, blur: 4.591, path: "M-7.608 14.703c3.352 3.424 9.126 3.208 12.896-.483 3.77-3.69 4.108-9.459.756-12.883C2.69-2.087-3.083-1.871-6.853 1.82c-3.77 3.69-4.108 9.458-.755 12.883z"),
        Blob(color: 0x3186FF, blur: 4.363, path: "M9.932 27.617c1.04 4.482 5.384 7.303 9.7 6.3 4.316-1.002 6.971-5.448 5.93-9.93-1.04-4.483-5.384-7.304-9.7-6.301-4.316 1.002-6.971 5.448-5.93 9.93z"),
        Blob(color: 0xFBBC04, blur: 3.954, path: "M2.572-8.185C.392-3.329 2.778 2.472 7.9 4.771c5.122 2.3 11.042.227 13.222-4.63 2.18-4.855-.205-10.656-5.327-12.955-5.122-2.3-11.042-.227-13.222 4.63z"),
        Blob(color: 0x3186FF, blur: 3.531, path: "M-3.267 38.686c-5.277-2.072 3.742-19.117 5.984-24.83 2.243-5.712 8.34-8.664 13.616-6.592 5.278 2.071 11.533 13.482 9.29 19.195-2.242 5.713-23.613 14.298-28.89 12.227z"),
        Blob(color: 0x749BFF, blur: 3.159, path: "M28.71 17.471c-1.413 1.649-5.1.808-8.236-1.878-3.135-2.687-4.531-6.201-3.118-7.85 1.412-1.649 5.1-.808 8.235 1.878s4.532 6.2 3.119 7.85z"),
        Blob(color: 0xFC413D, blur: 2.669, path: "M18.163 9.077c5.81 3.93 12.502 4.19 14.946.577 2.443-3.612-.287-9.727-6.098-13.658-5.81-3.931-12.502-4.19-14.946-.577-2.443 3.612.287 9.727 6.098 13.658z"),
        Blob(color: 0xFFEE48, blur: 3.303, path: "M-.915 2.684c-1.44 3.473-.97 6.967 1.05 7.804 2.02.837 4.824-1.3 6.264-4.772 1.44-3.473.97-6.967-1.05-7.804-2.02-.837-4.824 1.3-6.264 4.772z"),
    ]
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

private extension Path {
    /// Parses the subset of SVG path data the logos use: M, L, H, V, C, S and Z,
    /// absolute or relative.
    init(svg data: String) {
        self.init()
        var command: Character = "M"
        var args: [CGFloat] = []
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastCurveControl: CGPoint?

        for token in data.matches(of: #/[A-Za-z]|-?(?:\d+\.\d+|\.\d+|\d+)/#) {
            if let number = Double(token.output) {
                args.append(number)
            } else if let letter = token.output.first {
                command = letter
                args.removeAll()
                if letter == "Z" || letter == "z" {
                    closeSubpath()
                    current = subpathStart
                    lastCurveControl = nil
                }
            }

            let kind = Character(command.uppercased())
            guard let arity = ["M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4][kind],
                  args.count == arity else { continue }
            let origin = command.isLowercase ? current : .zero
            func point(_ index: Int) -> CGPoint {
                CGPoint(x: origin.x + args[index], y: origin.y + args[index + 1])
            }
            var curveControl: CGPoint?

            switch kind {
            case "M":
                current = point(0)
                subpathStart = current
                move(to: current)
                // Further coordinate pairs after a move are line segments.
                command = command.isLowercase ? "l" : "L"
            case "L":
                current = point(0)
                addLine(to: current)
            case "H":
                current.x = origin.x + args[0]
                addLine(to: current)
            case "V":
                current.y = origin.y + args[0]
                addLine(to: current)
            case "C":
                let end = point(4)
                addCurve(to: end, control1: point(0), control2: point(2))
                curveControl = point(2)
                current = end
            case "S":
                // The first control point mirrors the previous curve's last one.
                let mirrored = lastCurveControl.map {
                    CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y)
                } ?? current
                let end = point(2)
                addCurve(to: end, control1: mirrored, control2: point(0))
                curveControl = point(0)
                current = end
            default:
                break
            }
            lastCurveControl = curveControl
            args.removeAll()
        }
    }
}
