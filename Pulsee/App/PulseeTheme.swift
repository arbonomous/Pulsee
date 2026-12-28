import AppKit
import Foundation
import SwiftUI

public enum MenuBarIconState: Sendable, Equatable {
    case watching
    case paused
    case recording
    case callDetected
}

/// Centralized Pulsee brand identity: Vibrant Multi-Hue Studio palette inspired by the
/// Prismatic Glass "P" app icon, semantic category/tab/bucket/priority colors, custom
/// "P" + spark menu bar vector, Markdown notes renderer, and reusable Studio UI primitives.
public enum PulseeTheme {
    // MARK: - Brand Palette (Vibrant Multi-Hue Studio)

    public static let brandIndigo = Color(red: 0.36, green: 0.35, blue: 0.92)      // #5C59EB
    public static let brandViolet = Color(red: 0.54, green: 0.36, blue: 0.94)      // #8A5CF0
    public static let brandRose = Color(red: 0.96, green: 0.31, blue: 0.45)        // #F54F73
    public static let brandCoral = Color(red: 0.98, green: 0.40, blue: 0.27)       // #FA6645
    public static let brandAmber = Color(red: 0.96, green: 0.60, blue: 0.14)       // #F59924
    public static let brandEmerald = Color(red: 0.09, green: 0.72, blue: 0.50)     // #17B880
    public static let brandCyan = Color(red: 0.08, green: 0.68, blue: 0.85)        // #14ADD9
    public static let brandTeal = Color(red: 0.08, green: 0.70, blue: 0.67)        // #14B3AB

    public static let indigoDeep = Color(red: 0.14, green: 0.12, blue: 0.27)       // #231E45
    public static let indigoMid = Color(red: 0.24, green: 0.19, blue: 0.44)        // #3D3070
    public static let graphiteDark = Color(red: 0.14, green: 0.13, blue: 0.15)
    public static let graphiteMid = Color(red: 0.24, green: 0.22, blue: 0.26)
    public static let slateMuted = Color(red: 0.44, green: 0.50, blue: 0.60)

    public static let speakerMe = Color(red: 0.96, green: 0.48, blue: 0.18)        // #F57B2E
    public static let speakerThem = brandCyan                                       // #14ADD9

    // MARK: - Studio Gradients

    public static let brandGradient = LinearGradient(
        colors: [brandCoral, brandAmber],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let prismaticGradient = LinearGradient(
        colors: [brandRose, brandAmber, brandCyan],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let recordGradient = LinearGradient(
        colors: [brandRose, brandCoral],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let indigoVioletGradient = LinearGradient(
        colors: [brandIndigo, brandViolet],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let emeraldTealGradient = LinearGradient(
        colors: [brandEmerald, brandTeal],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let cyanEmeraldGradient = LinearGradient(
        colors: [brandCyan, brandEmerald],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // MARK: - Semantic Surfaces

    public static let cardSurface = Color(NSColor.controlBackgroundColor)
    public static let elevatedSurface = Color(NSColor.textBackgroundColor)
    public static let hairline = Color.primary.opacity(0.09)
    public static let subtleFill = Color.primary.opacity(0.045)

    // MARK: - Semantic Color Mappings

    public static func tabAccent(for tab: MainTab) -> Color {
        switch tab {
        case .live: return brandCoral
        case .timeline: return brandCyan
        case .tasks: return brandIndigo
        case .ask: return brandViolet
        }
    }

    public static func tabGradient(for tab: MainTab) -> LinearGradient {
        switch tab {
        case .live:
            return LinearGradient(
                colors: [brandRose, brandAmber],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .timeline:
            return cyanEmeraldGradient
        case .tasks:
            return indigoVioletGradient
        case .ask:
            return prismaticGradient
        }
    }

    public static func sourceAccent(for sourceType: String) -> Color {
        switch sourceType.lowercased() {
        case "transcript": return brandCoral
        case "screen": return brandEmerald
        case "activity", "card": return brandCyan
        case "task": return brandIndigo
        case "scratchpad", "note": return brandAmber
        case "calendar": return brandViolet
        default: return slateMuted
        }
    }

    public static func bucketColor(for bucket: TaskBucket) -> Color {
        switch bucket {
        case .did: return brandEmerald
        case .doing: return brandAmber
        case .needToDo: return brandIndigo
        }
    }

    public static func priorityColor(for priority: TaskPriority) -> Color {
        switch priority {
        case .high: return brandRose
        case .medium: return brandAmber
        case .low: return brandCyan
        }
    }

    public static func headingAccentColor(for headingText: String) -> Color {
        let lower = headingText.lowercased()
        if lower.contains("summary") || lower.contains("overview") {
            return brandIndigo
        }
        if lower.contains("decision") {
            return brandEmerald
        }
        if lower.contains("action") || lower.contains("todo") || lower.contains("next") {
            return brandCoral
        }
        if lower.contains("question") || lower.contains("open") || lower.contains("risk") {
            return brandViolet
        }
        return brandAmber
    }

    // MARK: - Activity Category Colors

    public static func categoryColor(for category: ActivityCategory) -> Color {
        switch category {
        case .meeting: return brandAmber
        case .communication: return brandRose
        case .coding: return brandCyan
        case .writing: return brandViolet
        case .browsing: return brandIndigo
        case .planning: return brandEmerald
        case .other: return slateMuted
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

    // MARK: - Custom Sculpted "P" + Spark Menu Bar Icon

    public static func menuBarImage(state: MenuBarIconState) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            // Geometric open-ribbon "P" matching Concept 1 (Prismatic Glass "P")
            let pPath = NSBezierPath()
            pPath.move(to: NSPoint(x: 4.4, y: 2.6))
            pPath.line(to: NSPoint(x: 4.4, y: 10.6))
            pPath.curve(
                to: NSPoint(x: 8.6, y: 14.3),
                controlPoint1: NSPoint(x: 4.4, y: 12.9),
                controlPoint2: NSPoint(x: 6.2, y: 14.3)
            )
            pPath.curve(
                to: NSPoint(x: 13.0, y: 10.4),
                controlPoint1: NSPoint(x: 11.2, y: 14.3),
                controlPoint2: NSPoint(x: 13.0, y: 12.7)
            )
            pPath.curve(
                to: NSPoint(x: 8.2, y: 6.8),
                controlPoint1: NSPoint(x: 13.0, y: 8.0),
                controlPoint2: NSPoint(x: 11.0, y: 6.8)
            )
            pPath.lineWidth = 2.0
            pPath.lineCapStyle = .round
            pPath.lineJoinStyle = .round

            // Luminous pulse spark centered inside the open loop
            let spark = NSBezierPath(ovalIn: NSRect(x: 7.95, y: 9.05, width: 3.1, height: 3.1))

            switch state {
            case .watching:
                NSColor.black.setStroke()
                pPath.stroke()
                NSColor.black.setFill()
                spark.fill()
            case .paused:
                let muted = NSColor.black.withAlphaComponent(0.42)
                muted.setStroke()
                pPath.stroke()
                muted.setFill()
                spark.fill()
            case .recording:
                let coralRose = NSColor(red: 0.98, green: 0.36, blue: 0.33, alpha: 1.0)
                coralRose.setStroke()
                pPath.stroke()
                NSColor(red: 0.96, green: 0.60, blue: 0.14, alpha: 1.0).setFill()
                spark.fill()
                NSColor(red: 0.96, green: 0.31, blue: 0.35, alpha: 1.0).setFill()
                NSBezierPath(ovalIn: NSRect(x: 13.8, y: 13.4, width: 3.6, height: 3.6)).fill()
            case .callDetected:
                let emerald = NSColor(red: 0.09, green: 0.72, blue: 0.50, alpha: 1.0)
                emerald.setStroke()
                pPath.stroke()
                emerald.setFill()
                spark.fill()
                emerald.setFill()
                NSBezierPath(ovalIn: NSRect(x: 13.8, y: 13.4, width: 3.6, height: 3.6)).fill()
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

// MARK: - Brand Icon & Studio Shapes

struct PulseePrismaticPShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        // Stem from bottom-left up into a smooth open circular loop
        path.move(to: CGPoint(x: rect.minX + w * 0.25, y: rect.minY + h * 0.84))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.25, y: rect.minY + h * 0.42))
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.52, y: rect.minY + h * 0.18),
            control1: CGPoint(x: rect.minX + w * 0.25, y: rect.minY + h * 0.26),
            control2: CGPoint(x: rect.minX + w * 0.36, y: rect.minY + h * 0.18)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.77, y: rect.minY + h * 0.43),
            control1: CGPoint(x: rect.minX + w * 0.68, y: rect.minY + h * 0.18),
            control2: CGPoint(x: rect.minX + w * 0.77, y: rect.minY + h * 0.28)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX + w * 0.48, y: rect.minY + h * 0.64),
            control1: CGPoint(x: rect.minX + w * 0.77, y: rect.minY + h * 0.58),
            control2: CGPoint(x: rect.minX + w * 0.65, y: rect.minY + h * 0.64)
        )
        return path
    }
}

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
                            colors: [PulseeTheme.indigoMid, PulseeTheme.indigoDeep],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
                            .stroke(Color.white.opacity(0.18), lineWidth: max(0.5, size * 0.02))
                    )

                PulseePrismaticPShape()
                    .stroke(
                        PulseeTheme.prismaticGradient,
                        style: StrokeStyle(lineWidth: max(1.8, size * 0.11), lineCap: .round, lineJoin: .round)
                    )
                    .shadow(color: PulseeTheme.brandRose.opacity(0.45), radius: size * 0.08)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(red: 1.0, green: 0.96, blue: 0.78), PulseeTheme.brandAmber],
                            center: .center,
                            startRadius: 0,
                            endRadius: size * 0.12
                        )
                    )
                    .frame(width: size * 0.15, height: size * 0.15)
                    .shadow(color: PulseeTheme.brandAmber.opacity(0.65), radius: size * 0.06)
                    .offset(x: size * 0.02, y: -size * 0.08)
            }
            .frame(width: size, height: size)
        }
    }
}

/// Reusable colorful gradient-backed SF Symbol badge used across sidebar nav, headers, and banners.
struct VibrantIconBadge: View {
    let systemImage: String
    let gradient: LinearGradient
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(gradient)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .stroke(Color.white.opacity(0.24), lineWidth: 0.5)
                )
            Image(systemName: systemImage)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.10), radius: 2, y: 1)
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
        let activeColors = computeBulletColors(blocks)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                switch block {
                case .heading(let level, let text):
                    let accent = PulseeTheme.headingAccentColor(for: text)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 7) {
                            Capsule()
                                .fill(accent)
                                .frame(width: level <= 2 ? 4 : 3, height: level <= 2 ? 14 : 11)
                            Text(inlineMarkdown(text))
                                .font(level <= 2 ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
                                .foregroundColor(.primary)
                        }
                        if level <= 2 {
                            Rectangle()
                                .fill(accent.opacity(0.28))
                                .frame(height: 1)
                        }
                    }
                    .padding(.top, idx == 0 ? 0 : 10)

                case .bullet(let text):
                    let bulletColor = activeColors[idx]
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(bulletColor)
                            .frame(width: 5.5, height: 5.5)
                            .padding(.top, 5.5)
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

    private func computeBulletColors(_ blocks: [MarkdownBlock]) -> [Color] {
        var currentAccent = PulseeTheme.brandIndigo
        return blocks.map { block in
            if case .heading(_, let text) = block {
                currentAccent = PulseeTheme.headingAccentColor(for: text)
            }
            return currentAccent
        }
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
                .frame(width: 38, alignment: .leading)

            HStack(spacing: 3) {
                ForEach(0..<Self.weights.count, id: \.self) { index in
                    let clamped = CGFloat(max(0.0, min(1.0, level)))
                    let barHeight = max(3, 16 * clamped * Self.weights[index])
                    Capsule()
                        .fill(clamped > 0.03 ? color.opacity(0.45 + 0.55 * Double(clamped)) : Color.secondary.opacity(0.22))
                        .frame(width: 3, height: barHeight)
                        .animation(.easeOut(duration: 0.12), value: level)
                }
            }
            .frame(height: 16, alignment: .center)
            Spacer(minLength: 0)
        }
    }
}
