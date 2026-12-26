import AppKit
import Foundation
import SwiftUI

public enum MenuBarIconState: Sendable, Equatable {
    case watching
    case paused
    case recording
    case callDetected
}

/// Centralized Pulsee brand identity: Warm Graphite + Amber / Solar Coral palette,
/// category hues, custom Sculpted Pulse Wave menu bar vector, duration formatting,
/// and semantic surface tokens tuned for both Light and Dark macOS appearances.
public enum PulseeTheme {
    // MARK: - Brand Palette

    public static let brandAmber = Color(red: 0.96, green: 0.52, blue: 0.20)       // #F58533
    public static let brandCoral = Color(red: 0.96, green: 0.36, blue: 0.24)       // #F55C3D
    public static let graphiteDark = Color(red: 0.14, green: 0.13, blue: 0.13)
    public static let graphiteMid = Color(red: 0.24, green: 0.22, blue: 0.21)

    public static let speakerMe = brandAmber
    public static let speakerThem = Color(red: 0.24, green: 0.62, blue: 0.68)      // #3D9EAD

    public static let brandGradient = LinearGradient(
        colors: [brandAmber, brandCoral],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // MARK: - Semantic Surfaces

    public static let cardSurface = Color(NSColor.controlBackgroundColor)
    public static let elevatedSurface = Color(NSColor.textBackgroundColor)
    public static let hairline = Color.primary.opacity(0.08)
    public static let subtleFill = Color.primary.opacity(0.045)

    // MARK: - Activity Category Colors

    public static func categoryColor(for category: ActivityCategory) -> Color {
        switch category {
        case .meeting: return brandAmber
        case .communication: return brandCoral
        case .coding: return Color(red: 0.18, green: 0.67, blue: 0.78)
        case .writing: return Color(red: 0.56, green: 0.41, blue: 0.87)
        case .browsing: return Color(red: 0.45, green: 0.53, blue: 0.62)
        case .planning: return Color(red: 0.20, green: 0.70, blue: 0.48)
        case .other: return .secondary
        }
    }

    // MARK: - Duration Formatting (Unit-Testable)

    public static func formatDuration(from start: Date, to end: Date) -> String {
        let totalSeconds = max(0, Int(end.timeIntervalSince(start).rounded()))
        if totalSeconds < 60 {
            return "<1m"
        }
        let totalMinutes = totalSeconds / 60
        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        }
        let hours = totalMinutes / 60
        let remainingMinutes = totalMinutes % 60
        if remainingMinutes == 0 {
            return "\(hours)h"
        }
        return "\(hours)h \(remainingMinutes)m"
    }

    // MARK: - Custom Sculpted Pulse Wave Menu Bar Icon

    public static func menuBarImage(state: MenuBarIconState) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let wave = NSBezierPath()
            // Sculpted horizontal pulse matching Concept 1 (lead-in -> dip -> crest -> trough -> secondary crest -> lead-out)
            wave.move(to: NSPoint(x: 1.2, y: 9.0))
            wave.line(to: NSPoint(x: 4.1, y: 9.0))
            wave.curve(
                to: NSPoint(x: 6.2, y: 6.2),
                controlPoint1: NSPoint(x: 4.9, y: 9.0),
                controlPoint2: NSPoint(x: 5.5, y: 6.2)
            )
            wave.curve(
                to: NSPoint(x: 8.6, y: 14.8),
                controlPoint1: NSPoint(x: 7.0, y: 6.2),
                controlPoint2: NSPoint(x: 7.6, y: 14.8)
            )
            wave.curve(
                to: NSPoint(x: 11.2, y: 3.3),
                controlPoint1: NSPoint(x: 9.6, y: 14.8),
                controlPoint2: NSPoint(x: 10.2, y: 3.3)
            )
            wave.curve(
                to: NSPoint(x: 13.4, y: 11.4),
                controlPoint1: NSPoint(x: 12.1, y: 3.3),
                controlPoint2: NSPoint(x: 12.7, y: 11.4)
            )
            wave.curve(
                to: NSPoint(x: 15.0, y: 9.0),
                controlPoint1: NSPoint(x: 14.0, y: 11.4),
                controlPoint2: NSPoint(x: 14.4, y: 9.0)
            )
            wave.line(to: NSPoint(x: 16.8, y: 9.0))

            wave.lineWidth = 1.75
            wave.lineCapStyle = .round
            wave.lineJoinStyle = .round

            switch state {
            case .watching:
                NSColor.black.setStroke()
                wave.stroke()
            case .paused:
                NSColor.black.withAlphaComponent(0.45).setStroke()
                wave.stroke()
            case .recording:
                NSColor(red: 1.0, green: 0.39, blue: 0.23, alpha: 1.0).setStroke()
                wave.stroke()
                NSColor(red: 1.0, green: 0.34, blue: 0.20, alpha: 1.0).setFill()
                NSBezierPath(ovalIn: NSRect(x: 13.6, y: 13.2, width: 3.6, height: 3.6)).fill()
            case .callDetected:
                NSColor(red: 0.16, green: 0.77, blue: 0.40, alpha: 1.0).setStroke()
                wave.stroke()
                NSColor(red: 0.16, green: 0.77, blue: 0.40, alpha: 1.0).setFill()
                NSBezierPath(ovalIn: NSRect(x: 13.6, y: 13.2, width: 3.6, height: 3.6)).fill()
            }
            return true
        }

        switch state {
        case .watching, .paused:
            image.isTemplate = true
        case .recording, .callDetected:
            image.isTemplate = false
        }
        return image
    }
}

// MARK: - Brand Icon & Pulse Wave Shape

struct PulseePulseWaveShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let midY = rect.midY
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: midY))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.18, y: midY))
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.32, y: midY + h * 0.18),
            control1: CGPoint(x: rect.minX + w * 0.23, y: midY),
            control2: CGPoint(x: rect.minX + w * 0.27, y: midY + h * 0.18)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.48, y: midY - h * 0.36),
            control1: CGPoint(x: rect.minX + w * 0.38, y: midY + h * 0.18),
            control2: CGPoint(x: rect.minX + w * 0.42, y: midY - h * 0.36)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.65, y: midY + h * 0.34),
            control1: CGPoint(x: rect.minX + w * 0.54, y: midY - h * 0.36),
            control2: CGPoint(x: rect.minX + w * 0.58, y: midY + h * 0.34)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.79, y: midY - h * 0.15),
            control1: CGPoint(x: rect.minX + w * 0.71, y: midY + h * 0.34),
            control2: CGPoint(x: rect.minX + w * 0.74, y: midY - h * 0.15)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.89, y: midY),
            control1: CGPoint(x: rect.minX + w * 0.83, y: midY - h * 0.15),
            control2: CGPoint(x: rect.minX + w * 0.86, y: midY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: midY))
        return path
    }
}

struct PulseeBrandIconView: View {
    let size: CGFloat

    @MainActor
    private static let bundledIcon: NSImage? = {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return nil
    }()

    var body: some View {
        if let bundled = Self.bundledIcon {
            Image(nsImage: bundled)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [PulseeTheme.graphiteMid, PulseeTheme.graphiteDark],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
                            .stroke(Color.white.opacity(0.14), lineWidth: max(0.5, size * 0.02))
                    )

                PulseePulseWaveShape()
                    .stroke(
                        PulseeTheme.brandGradient,
                        style: StrokeStyle(lineWidth: max(1.4, size * 0.085), lineCap: .round, lineJoin: .round)
                    )
                    .shadow(color: PulseeTheme.brandCoral.opacity(0.55), radius: size * 0.08)
                    .padding(.horizontal, size * 0.08)
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Markdown Meeting Notes Parser & Renderer

public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case bullet(text: String)
    case paragraph(text: String)
}

public enum MarkdownNoteParser {
    public static func parseBlocks(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = markdown.components(separatedBy: .newlines)

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if trimmed.hasPrefix("### ") {
                let text = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(.heading(level: 3, text: text)) }
            } else if trimmed.hasPrefix("## ") {
                let text = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(.heading(level: 2, text: text)) }
            } else if trimmed.hasPrefix("# ") {
                let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(.heading(level: 1, text: text)) }
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                let text = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(.bullet(text: text)) }
            } else if trimmed.hasPrefix("•") {
                let text = String(trimmed.dropFirst(1)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(.bullet(text: text)) }
            } else {
                blocks.append(.paragraph(text: trimmed))
            }
        }
        return blocks
    }
}

struct RenderedMarkdownNotesView: View {
    let markdown: String

    var body: some View {
        let blocks = MarkdownNoteParser.parseBlocks(markdown)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                switch block {
                case .heading(let level, let text):
                    VStack(alignment: .leading, spacing: 3) {
                        Text(inlineMarkdown(text))
                            .font(level <= 2 ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
                            .foregroundColor(.primary)
                        if level <= 2 {
                            Rectangle()
                                .fill(PulseeTheme.brandAmber.opacity(0.35))
                                .frame(height: 1)
                        }
                    }
                    .padding(.top, idx == 0 ? 0 : 8)

                case .bullet(let text):
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(PulseeTheme.brandAmber)
                            .frame(width: 5, height: 5)
                            .padding(.top, 6)
                        Text(inlineMarkdown(text))
                            .font(.callout)
                            .foregroundColor(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                case .paragraph(let text):
                    Text(inlineMarkdown(text))
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let parsed = try? AttributedString(markdown: text, options: options) {
            return parsed
        }
        return AttributedString(text)
    }
}

// MARK: - Smooth 12-Bar Audio Level Visualizer

struct PulseAudioVisualizerRow: View {
    let label: String
    let level: Float
    let color: Color

    private static let weights: [CGFloat] = [0.35, 0.55, 0.80, 1.0, 0.85, 0.95, 0.72, 0.90, 0.68, 0.82, 0.50, 0.30]

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundColor(color)
                .frame(width: 36, alignment: .leading)

            HStack(spacing: 3) {
                ForEach(0..<Self.weights.count, id: \.self) { index in
                    let clamped = CGFloat(max(0.0, min(1.0, level)))
                    let barHeight = max(3, 16 * clamped * Self.weights[index])
                    Capsule()
                        .fill(clamped > 0.03 ? color.opacity(0.45 + 0.55 * Double(clamped)) : Color.secondary.opacity(0.2))
                        .frame(width: 3, height: barHeight)
                        .animation(.easeOut(duration: 0.12), value: level)
                }
            }
            .frame(height: 16, alignment: .center)
            Spacer(minLength: 0)
        }
    }
}
