import AppKit

struct MicStatusBarPresentation: Equatable {
    enum Phase: Equatable { case offline, pairing, ready, listening, processing }

    let phase: Phase
    var activeSource: VoiceInputSource? = nil
    var readySourceCount: Int = 0
    var keyBatteryPercent: Int? = nil
    var keyCharging: Bool = false

    var label: String {
        switch phase {
        case .offline:
            return L10n.text("VoxChord · No active source")
        case .pairing:
            return L10n.text("VoxChord awaiting pairing")
        case .ready:
            if readySourceCount > 1 {
                return L10n.text("VoxChord ready · %@ sources", L10n.argument(readySourceCount))
            }
            return L10n.text("VoxChord ready")
        case .listening:
            if let activeSource {
                return L10n.text("VoxChord listening (%@)", L10n.argument(activeSource.displayName))
            }
            return L10n.text("VoxChord listening")
        case .processing:
            return L10n.text("VoxChord recognizing")
        }
    }

    var menuTitle: String {
        switch phase {
        case .pairing: return "PAIR"
        case .listening: return "REC"
        case .processing: return "..."
        default: return ""
        }
    }

    func tooltip(connectedPhone: String?, keySlot: Int?, macHotkey: String?) -> String {
        var lines = [label]
        if let keySlot {
            let bat: String
            if let pct = keyBatteryPercent {
                bat = keyCharging ? " · \(pct)% ⚡" : " · \(pct)%"
            } else if keyCharging {
                bat = " · ⚡"
            } else {
                bat = ""
            }
            lines.append("VoxChord Key · Slot \(keySlot)\(bat)")
        }
        if let connectedPhone {
            lines.append("iPhone · \(connectedPhone)")
        }
        if let macHotkey {
            lines.append(L10n.text("Mac Mic · %@ ready", L10n.argument(macHotkey)))
        }
        return lines.joined(separator: "\n")
    }
}

enum MicStatusBarIcons {
    static func image(_ presentation: MicStatusBarPresentation) -> NSImage {
        let width: CGFloat = 20
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            MicBrand.drawMenuMark(in: NSRect(x: 1, y: 0, width: 18, height: 18))
            switch presentation.phase {
            case .offline:
                // 右下角的小斜线表示无就绪音源。
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 15.5, y: 1.5))
                slash.line(to: NSPoint(x: 19.5, y: 5.5))
                slash.lineWidth = 1.6
                slash.stroke()
            case .pairing:
                NSBezierPath(ovalIn: NSRect(x: 16.5, y: 1.5, width: 3.5, height: 3.5)).fill()
            case .ready:
                NSBezierPath(ovalIn: NSRect(x: 16.5, y: 1.5, width: 3.5, height: 3.5)).fill()
            case .listening:
                for x in stride(from: 16.0, through: 20.0, by: 2.0) {
                    NSBezierPath(rect: NSRect(x: x, y: 2, width: 1, height: 3)).fill()
                }
            case .processing:
                for x in stride(from: 16.0, through: 20.0, by: 2.0) {
                    NSBezierPath(ovalIn: NSRect(x: x, y: 2.5, width: 1.5, height: 1.5)).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = presentation.label
        return image
    }
}
