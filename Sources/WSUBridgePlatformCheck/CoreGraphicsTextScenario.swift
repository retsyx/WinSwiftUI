// Text measured by Core Graphics (WSUCoreGraphics's DirectWrite layout, for
// AppKit's string drawing into a bitmap) against the same text measured by
// the bridge (XAML's TextBlock): they must agree within a point. And the
// runs' backgrounds, which both fill by the same rules (version 14's T1 to
// T3): they must fill the same pixels. Nothing is shown: both sides only
// measure, and draw into an image.
import Foundation
import WSUBridgePlatform
import WSUCoreGraphics
import WSUPlatform

private struct TextCase {
    var name: String
    var runs: [(String, FontDescription)]
    var options = TextLayoutOptions()
    var proposed = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
    var tracking: Double = 0
}

private func cgFont(_ font: FontDescription) -> CGTextFont {
    let design: CGTextFont.Design
    switch font.design {
    case .default: design = .default
    case .monospaced: design = .monospaced
    case .rounded: design = .rounded
    case .serif: design = .serif
    }
    return CGTextFont(family: font.family, size: CGFloat(font.size), weight: font.weight, isItalic: font.isItalic,
                      design: design, hasMonospacedDigits: font.hasMonospacedDigits)
}

private func cgOptions(_ options: TextLayoutOptions) -> CGTextOptions {
    let alignment: CGTextOptions.Alignment
    switch options.alignment {
    case .leading: alignment = .leading
    case .center: alignment = .center
    case .trailing: alignment = .trailing
    }
    let truncation: CGTextOptions.Truncation
    switch options.truncation {
    case .tail: truncation = .tail
    case .head: truncation = .head
    case .middle: truncation = .middle
    case .clip: truncation = .clip
    }
    return CGTextOptions(alignment: alignment, lineLimit: options.lineLimit, truncation: truncation,
                         lineSpacing: CGFloat(options.lineSpacing))
}

@MainActor
func coreGraphicsTextScenario(_ h: Harness, _ runner: Runner) async {
    guard !h.isHeadless else {
        h.skip("Core Graphics text is compared with the bridge's measurement, which the headless platform does not make")
        return
    }
    let body = FontDescription(size: 13)
    let quick = "The quick brown fox jumps over the lazy dog"
    let cases: [TextCase] = [
        TextCase(name: "system 13", runs: [("Hello", body)]),
        TextCase(name: "system 9 semibold (LAD's cube label)", runs: [("Front", FontDescription(size: 9, weight: 600))]),
        TextCase(name: "system 11", runs: [("Settings", FontDescription(size: 11))]),
        TextCase(name: "system 12 italic", runs: [("Italic words", FontDescription(size: 12, isItalic: true))]),
        TextCase(name: "system 20 (display face)", runs: [("Title", FontDescription(size: 20))]),
        TextCase(name: "system 28 bold", runs: [("Large Title", FontDescription(size: 28, weight: 700))]),
        TextCase(name: "system 13 light", runs: [("Light text", FontDescription(size: 13, weight: 300))]),
        TextCase(name: "monospaced 13", runs: [("let x = 42", FontDescription(size: 13, design: .monospaced))]),
        TextCase(name: "serif 15", runs: [("Serif text", FontDescription(size: 15, design: .serif))]),
        TextCase(name: "named Arial 15", runs: [("Arial text", FontDescription(family: "Arial", size: 15))]),
        TextCase(name: "unknown family", runs: [("Fallback", FontDescription(family: "No Such Family WSU", size: 14))]),
        TextCase(name: "monospaced digits", runs: [("0123456789", FontDescription(size: 13, hasMonospacedDigits: true))]),
        TextCase(name: "trailing space", runs: [("Hello world ", body)]),
        TextCase(name: "two lines by a line break", runs: [("First line\nSecond", body)]),
        TextCase(name: "a trailing line break", runs: [("abc\n", body)]),
        TextCase(name: "an empty line between", runs: [("a\n\nb", body)]),
        TextCase(name: "wrapped at 100", runs: [(quick, body)], proposed: CGSize(width: 100, height: CGFloat.infinity)),
        TextCase(name: "wrapped at 100, 40 high", runs: [(quick, body)], proposed: CGSize(width: 100, height: 40)),
        TextCase(name: "wrapped at 100, two lines", runs: [(quick, body)], options: TextLayoutOptions(lineLimit: 2),
                 proposed: CGSize(width: 100, height: CGFloat.infinity)),
        TextCase(name: "a long word broken", runs: [("Supercalifragilisticexpialidocious", body)],
                 proposed: CGSize(width: 80, height: CGFloat.infinity)),
        TextCase(name: "tail truncation at 80", runs: [(quick, body)],
                 options: TextLayoutOptions(lineLimit: 1, truncation: .tail), proposed: CGSize(width: 80, height: 100)),
        TextCase(name: "head truncation at 80", runs: [(quick, body)],
                 options: TextLayoutOptions(lineLimit: 1, truncation: .head), proposed: CGSize(width: 80, height: 100)),
        TextCase(name: "middle truncation at 80", runs: [(quick, body)],
                 options: TextLayoutOptions(lineLimit: 1, truncation: .middle), proposed: CGSize(width: 80, height: 100)),
        TextCase(name: "clipping at 80", runs: [(quick, body)],
                 options: TextLayoutOptions(lineLimit: 1, truncation: .clip), proposed: CGSize(width: 80, height: 100)),
        TextCase(name: "centred at 200", runs: [("Centred", body)], options: TextLayoutOptions(alignment: .center),
                 proposed: CGSize(width: 200, height: CGFloat.infinity)),
        TextCase(name: "two fonts", runs: [("The quick brown fox ", FontDescription(size: 15)),
                                           ("jumps", FontDescription(size: 15, weight: 700, isItalic: true))]),
        TextCase(name: "two sizes", runs: [("small ", FontDescription(size: 11)), ("LARGE", FontDescription(size: 22))]),
        TextCase(name: "two sizes wrapped", runs: [("small text that wraps ", FontDescription(size: 11)),
                                                   ("LARGE", FontDescription(size: 22))],
                 proposed: CGSize(width: 90, height: CGFloat.infinity)),
        TextCase(name: "line spacing 4", runs: [("One\nTwo\nThree", body)], options: TextLayoutOptions(lineSpacing: 4)),
        TextCase(name: "line spacing 3, wrapped", runs: [(quick, body)], options: TextLayoutOptions(lineSpacing: 3),
                 proposed: CGSize(width: 120, height: CGFloat.infinity)),
        TextCase(name: "tracking 2", runs: [("Spaced", body)], tracking: 2),
    ]
    var worst: CGFloat = 0
    for item in cases {
        let runs = item.runs.map { TextRun($0.0, font: $0.1, color: .black, tracking: item.tracking) }
        let bridge = h.platform.measureText(runs, options: item.options, proposed: item.proposed)
        let baselines = h.platform.textBaselines(runs, options: item.options, proposed: item.proposed)
        let cgRuns = item.runs.map {
            CGTextRun($0.0, font: cgFont($0.1), color: CGColor(gray: 0, alpha: 1), tracking: CGFloat(item.tracking))
        }
        let measured = CGContext.measureText(cgRuns, options: cgOptions(item.options), proposed: item.proposed)
        let baseline = CGContext.textFirstBaseline(cgRuns, options: cgOptions(item.options), proposed: item.proposed)
        let difference = max(abs(measured.width - bridge.width), abs(measured.height - bridge.height),
                             abs(baseline - CGFloat(baselines.first)))
        worst = max(worst, difference)
        let font = item.runs[0].1
        let metrics = h.platform.metrics(for: font)
        h.check(difference <= 1, "\(item.name): Core Graphics \(measured.width) x \(measured.height), baseline \(baseline);"
            + " the bridge \(bridge.width) x \(bridge.height), baseline \(baselines.first)"
            + " (ascent \(metrics.ascent), descent \(metrics.descent), gap \(metrics.leading))")
    }
    Harness.log("  the largest difference: \(worst) points")
    compareBackgrounds(h)
}

/// The runs' backgrounds by themselves, their text in no colour, drawn by the
/// bridge and by Core Graphics. Where an edge is inside a pixel the two may
/// differ by an eighth of it: one draws with the graphics processor, the other
/// does not.
@MainActor
private func compareBackgrounds(_ h: Harness) {
    struct Case {
        var name: String
        /// Runs with and without a background, in turn, beginning without.
        var texts: [String]
        var options = TextLayoutOptions()
        var width: Double
        var sizes: [Double] = [13]
    }
    let quick = ["The quick ", "brown fox jumps", " over the lazy ", "dog"]
    // Just enough for two words and the ellipsis beside them.
    let words = ["The quick", "\u{2026}"].map {
        h.platform.measureText([TextRun($0, font: FontDescription(size: 13), color: .black)], options: TextLayoutOptions(),
                               proposed: CGSize(width: CGFloat.infinity, height: .infinity)).width
    }
    let room = Double((words[0] + words[1]).rounded(.up)) + 1
    let cases: [Case] = [
        Case(name: "on one line", texts: quick, width: 300),
        Case(name: "wrapped, line spacing 6", texts: quick, options: TextLayoutOptions(lineSpacing: 6), width: 90),
        Case(name: "white space at the ends of lines", texts: ["", "one  \ntwo  "], width: 200),
        Case(name: "centred", texts: quick, options: TextLayoutOptions(alignment: .center), width: 120),
        Case(name: "two sizes", texts: ["small ", "LARGE and", " small ", "again"], width: 110, sizes: [11, 20]),
        Case(name: "cut in a marked run", texts: quick, options: TextLayoutOptions(lineLimit: 1, truncation: .tail), width: 120),
        Case(name: "cut after a marked run", texts: quick, options: TextLayoutOptions(lineLimit: 1, truncation: .tail), width: 200),
        Case(name: "cut where a marked run ends", texts: ["", "The quick", " brown fox"],
             options: TextLayoutOptions(lineLimit: 1, truncation: .tail), width: room),
        Case(name: "cut where a marked run begins", texts: ["The quick", " brown fox"],
             options: TextLayoutOptions(lineLimit: 1, truncation: .tail), width: room),
        Case(name: "cut at the head where a marked run begins", texts: ["jumps over the ", "The quick"],
             options: TextLayoutOptions(lineLimit: 1, truncation: .head), width: room),
        Case(name: "cut at the head", texts: quick, options: TextLayoutOptions(lineLimit: 1, truncation: .head), width: 120),
        Case(name: "cut in the middle", texts: quick, options: TextLayoutOptions(lineLimit: 1, truncation: .middle), width: 120),
        Case(name: "clipped", texts: quick, options: TextLayoutOptions(lineLimit: 1, truncation: .clip), width: 100),
        Case(name: "Hebrew", texts: ["\u{5D0}\u{5D1}\u{5D2} ", "\u{5D3}\u{5D4} two", " \u{5D5}\u{5D6}"], width: 200),
    ]
    let marked = PlatformColor(red: 0, green: 0, blue: 1)
    for item in cases {
        let runs = item.texts.enumerated().map { index, text in
            TextRun(text, font: FontDescription(size: item.sizes[index % item.sizes.count]), color: .clear,
                    backgroundColor: index % 2 == 1 ? marked : nil)
        }
        let height = Int(h.platform.measureText(runs, options: item.options, proposed: CGSize(width: item.width, height: .infinity)).height.rounded(.up))
        let frame = CGRect(x: 0, y: 0, width: item.width, height: Double(height))
        let text = h.platform.makeText()
        text.frame = frame
        text.setText(runs, options: item.options)
        let width = Int(item.width)
        guard let bridge = text.renderImage(scale: 1)?.pixels, bridge.width == width, bridge.height == height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = context.data else {
            h.check(false, "backgrounds, \(item.name): pictures of \(width) by \(height) pixels")
            continue
        }
        context.drawText(runs.map { run in
            CGTextRun(run.text, font: cgFont(run.font), color: CGColor(gray: 0, alpha: 0),
                      backgroundColor: run.backgroundColor.map { _ in CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1) })
        }, options: cgOptions(item.options), in: frame, flipped: false)
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var filled = 0, worst = 0
        for y in 0..<height {
            for x in 0..<width {
                let alpha = Int(bytes[y * context.bytesPerRow + x * 4 + 3])
                if alpha > 128 { filled += 1 }
                worst = max(worst, abs(alpha - Int(bridge.pixel(x: x, y: y).alpha)))
            }
        }
        h.check(filled > 0 && worst <= 32, "backgrounds, \(item.name): \(filled) pixels filled, the largest difference \(worst) of 255")
    }
}
