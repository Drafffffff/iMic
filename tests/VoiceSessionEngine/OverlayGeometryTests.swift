import AppKit
import Foundation

func runOverlayGeometryTests() {
    let check = { (passed: Bool, message: String) in expect(passed, message) }

    // Typography and compact card metrics.
    check(CursorOverlayMetrics.width == 224, "Overlay expanded width is 224 pt")
    check(CursorOverlayMetrics.headerFontSize == 10 &&
           CursorOverlayMetrics.bodyFontSize == 12.5 &&
           CursorOverlayMetrics.bodyLineHeight == 16,
           "Overlay uses 10 pt header and 12.5 pt body on 16 pt lines")
    check(CursorOverlayMetrics.horizontalPadding == 9 &&
           CursorOverlayMetrics.verticalPadding == 6 &&
           CursorOverlayMetrics.cornerRadius == 8,
           "Overlay uses 9/6 pt padding and 8 pt corner radius")
    check(CursorOverlayMetrics.maxVisibleRows == 2 && CursorOverlayMetrics.maxHeight == 64,
           "Overlay body is capped at two rows and 64 pt height")

    // Empty REC capsule.
    let capsule = CursorOverlayMetrics.capsuleSize
    check(capsule == CGSize(width: 112, height: 24), "Empty REC capsule is 112 x 24 pt")
    check(CursorOverlayMetrics.presentation(status: "REC", previous: "", text: "",
                                            compact: false, secure: false) == .capsule,
           "REC without previous or streaming text uses the capsule")
    check(CursorOverlayMetrics.presentation(status: "REC", previous: "", text: "字",
                                            compact: false, secure: false) == .expanded,
           "Streaming text expands the capsule into the card")
    check(CursorOverlayMetrics.presentation(status: "REC", previous: "旧稿", text: "",
                                            compact: false, secure: false) == .expanded,
           "Previous text expands the capsule into the card")
    check(CursorOverlayMetrics.presentation(status: "POLISHING", previous: "", text: "",
                                            compact: false, secure: false) == .expanded,
           "Polishing uses the expanded card even before text arrives")

    // Expanded card dynamic height.
    let oneLine = CursorOverlayMetrics.expandedSize(previous: "", text: "短句")
    check(oneLine.width == 224 && oneLine.height == 48,
           "One-line expanded card is 224 x 48 pt (got \(oneLine))")
    check(oneLine.height >= 46 && oneLine.height <= 48,
           "One-line expanded height sits within 46-48 pt")
    let longNative = "这是一段比较长的中文测试文本用来确认两行高度限制是否生效"
    check(CursorOverlayMetrics.wrappedLineCount(longNative) >= 2,
           "Long CJK sample wraps to at least two lines")
    let twoLines = CursorOverlayMetrics.expandedSize(previous: "", text: longNative)
    check(twoLines.width == 224 && twoLines.height == 64 && twoLines.height <= 64,
           "Two-line expanded card is 224 x 64 pt (got \(twoLines))")
    let veryLong = String(repeating: "测", count: 200)
    let capped = CursorOverlayMetrics.expandedSize(previous: "", text: veryLong)
    check(capped.width == 224 && capped.height == 64,
           "Long streaming text stays capped at 224 x 64 pt (got \(capped))")
    let previousAndCurrent = CursorOverlayMetrics.expandedSize(previous: "上一段灰淡前文",
                                                               text: "当前正文")
    check(previousAndCurrent.width == 224 && previousAndCurrent.height == 64,
           "Previous + current rows cap at 224 x 64 pt (got \(previousAndCurrent))")
    let streamingEmpty = CursorOverlayMetrics.expandedSize(previous: "", text: "",
                                                           showsCursor: true)
    check(streamingEmpty == CGSize(width: 224, height: 48),
           "Expanded REC with only a cursor remains 224 x 48 pt")

    // Compact companion tag.
    let secureTag = CursorOverlayMetrics.tagSize(label: "SECURE", showsDot: true)
    check(secureTag.height == 22 && secureTag.width > 0 && secureTag.width <= 184,
           "Compact SECURE tag fits within 184 x 22 pt (got \(secureTag))")
    let pastedTag = CursorOverlayMetrics.tagSize(label: "✓ PASTED · Notes", showsDot: false)
    check(pastedTag.height == 22 && pastedTag.width > 0 && pastedTag.width <= 184,
           "Compact PASTED tag fits within 184 x 22 pt (got \(pastedTag))")
    let longTag = CursorOverlayMetrics.tagSize(label: String(repeating: "LONG ", count: 20),
                                               showsDot: true)
    check(longTag.height == 22 && longTag.width == 184,
           "Long compact tag clamps to 184 pt width (got \(longTag))")
    check(CursorOverlayMetrics.presentation(status: "READY", previous: "", text: "稿",
                                            compact: true, secure: false) == .tag,
           "Moved-away READY uses the compact tag")
    check(CursorOverlayMetrics.presentation(status: "READY", previous: "", text: "稿",
                                            compact: false, secure: true) == .tag,
           "SECURE uses the compact tag")
    check(CursorOverlayMetrics.presentation(status: "✓ PASTED · Notes", previous: "", text: "",
                                            compact: false, secure: false) == .tag,
           "PASTED uses the compact tag")

    // Shrink interpolation starts from the actual expanded size, never a hardcoded 320 x 96.
    let tagTarget = CGSize(width: 128, height: 22)
    for expanded in [oneLine, twoLines] {
        let start = CursorOverlayMetrics.interpolatedSize(from: expanded, to: tagTarget, progress: 0)
        let end = CursorOverlayMetrics.interpolatedSize(from: expanded, to: tagTarget, progress: 1)
        let mid = CursorOverlayMetrics.interpolatedSize(from: expanded, to: tagTarget, progress: 0.5)
        check(start == expanded,
               "Shrink interpolation starts at actual expanded size \(expanded) (got \(start))")
        check(end == tagTarget,
               "Shrink interpolation ends at compact tag size \(tagTarget) (got \(end))")
        check(mid.width > tagTarget.width && mid.width < expanded.width &&
               mid.height > tagTarget.height && mid.height < expanded.height,
               "Shrink interpolation moves smoothly between \(expanded) and \(tagTarget) (mid \(mid))")
    }
    check(CursorOverlayMetrics.interpolatedSize(from: twoLines, to: tagTarget, progress: 0).height == 64,
           "Two-line shrink starts at 64 pt, not the old 96 pt card height")

    // Screen-edge clamping for every overlay size, including negative-origin screens.
    let screen = CGRect(x: -1400, y: 100, width: 1400, height: 900)
    let points = [
        CGPoint(x: screen.minX + 1, y: screen.minY + 1),
        CGPoint(x: screen.maxX - 1, y: screen.minY + 1),
        CGPoint(x: screen.minX + 1, y: screen.maxY - 1),
        CGPoint(x: screen.maxX - 1, y: screen.maxY - 1),
        CGPoint(x: screen.midX, y: screen.midY),
    ]
    let sizes = [capsule, oneLine, twoLines, secureTag, tagTarget]
    let nearEdge = CGPoint(x: screen.maxX - 160, y: screen.maxY - 60)
    let frames = sizes.map { CursorOverlayPanel.position(nearEdge, size: $0, screen: screen) }
    check(frames.allSatisfy { $0.maxX == nearEdge.x - 16 && $0.maxY == nearEdge.y - 20 },
          "Transitions keep the same side of the pointer near an edge")
    for size in sizes {
        for point in points {
            let frame = CursorOverlayPanel.position(point, size: size, screen: screen)
            check(frame.size == size &&
                   frame.minX >= screen.minX && frame.maxX <= screen.maxX &&
                   frame.minY >= screen.minY && frame.maxY <= screen.maxY &&
                   !frame.contains(point),
                   "Overlay \(Int(size.width))x\(Int(size.height)) stays inside screen next to \(point)")
        }
    }
}
