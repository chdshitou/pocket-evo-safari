//
//  ReelEvoTheme.swift
//  ReelEvo
//

import SwiftUI

enum ReelEvoTheme {
    static let accent = Color(red: 0.90, green: 0.31, blue: 0.24)
    static let upload = Color(red: 0.16, green: 0.72, blue: 0.48)
    static let download = Color(red: 0.92, green: 0.33, blue: 0.46)
    static let amber = Color(red: 0.96, green: 0.65, blue: 0.18)
    static let info = Color(red: 0.26, green: 0.58, blue: 0.96)
}

struct ReelEvoBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                LinearGradient(
                    colors: [
                        Color(red: 0.05, green: 0.06, blue: 0.11),
                        Color(red: 0.07, green: 0.08, blue: 0.14),
                        Color(red: 0.03, green: 0.04, blue: 0.08),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [ReelEvoTheme.accent.opacity(0.22), .clear],
                    center: .topTrailing,
                    startRadius: 20,
                    endRadius: 360
                )
                RadialGradient(
                    colors: [Color(red: 0.28, green: 0.42, blue: 0.92).opacity(0.18), .clear],
                    center: .bottomLeading,
                    startRadius: 20,
                    endRadius: 340
                )
                RadialGradient(
                    colors: [Color(red: 0.56, green: 0.24, blue: 0.80).opacity(0.10), .clear],
                    center: .center,
                    startRadius: 40,
                    endRadius: 320
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.95, green: 0.96, blue: 0.99),
                        Color(red: 0.92, green: 0.93, blue: 0.97),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [ReelEvoTheme.accent.opacity(0.10), .clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 340
                )
                RadialGradient(
                    colors: [Color(red: 0.30, green: 0.52, blue: 0.95).opacity(0.08), .clear],
                    center: .bottomLeading,
                    startRadius: 20,
                    endRadius: 320
                )
            }
        }
        .ignoresSafeArea()
    }
}

/// MoviePilot-App 风格分层高光毛玻璃卡片（柔和雾面 + 左上高光折射描边 + 细腻阴影）
struct GlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 18
    var padding: CGFloat = 14

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background(
                ZStack {
                    shape.fill(colorScheme == .dark ? .ultraThinMaterial : .regularMaterial)
                    shape.fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.09), Color.white.opacity(0.02)]
                                : [Color.white.opacity(0.68), Color.white.opacity(0.42)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(0.26), Color.white.opacity(0.08), Color.white.opacity(0.04)]
                            : [Color.white.opacity(0.90), Color.black.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            )
            .shadow(
                color: colorScheme == .dark ? .black.opacity(0.32) : .black.opacity(0.06),
                radius: colorScheme == .dark ? 14 : 9,
                y: colorScheme == .dark ? 6 : 3
            )
    }
}

/// MoviePilot-App 风格高光玻璃圆形/胶囊图标按钮样式
struct GlassChromeModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var tint: Color? = nil

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    tint != nil ? .clear.tint(tint!.opacity(0.22)).interactive() : .clear.interactive(),
                    in: .capsule
                )
        } else {
            content
                .background(
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .opacity(0.60)
                        .overlay(
                            Capsule().fill((tint ?? Color.white).opacity(colorScheme == .dark ? 0.10 : 0.25))
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.35), Color.white.opacity(0.08)]
                                    : [Color.white.opacity(0.90), Color.black.opacity(0.07)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                )
                .shadow(
                    color: colorScheme == .dark ? .black.opacity(0.26) : .black.opacity(0.06),
                    radius: 6,
                    y: 2
                )
        }
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 18, padding: CGFloat = 14) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, padding: padding))
    }

    func glassChrome(tint: Color? = nil) -> some View {
        modifier(GlassChromeModifier(tint: tint))
    }
}

enum ReelEvoHaptics {
    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    static func medium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

enum ReelEvoSizeParser {
    static func bytes(from raw: String?) -> Double {
        guard let raw else { return 0 }
        let s = raw.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"(\d+(?:\.\d+)?)\s*([TGMK]?i?B)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let numRange = Range(match.range(at: 1), in: s),
              let unitRange = Range(match.range(at: 2), in: s),
              let value = Double(s[numRange]) else {
            return 0
        }
        let unit = s[unitRange].lowercased()
        if unit.hasPrefix("t") { return value * pow(1024, 4) }
        if unit.hasPrefix("g") { return value * pow(1024, 3) }
        if unit.hasPrefix("m") { return value * pow(1024, 2) }
        if unit.hasPrefix("k") { return value * 1024 }
        return value
    }

    static func format(_ bytes: Double) -> String {
        guard bytes > 0 else { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var value = bytes
        var idx = 0
        while value >= 1024 && idx < units.count - 1 {
            value /= 1024
            idx += 1
        }
        if idx == 0 { return String(format: "%.0f B", value) }
        return value >= 100 ? String(format: "%.1f %@", value, units[idx]) : String(format: "%.2f %@", value, units[idx])
    }
}

struct ReelEvoStatusDot: View {
    let color: Color
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: color.opacity(0.6), radius: 3)
    }
}

struct ReelEvoPill: View {
    let text: String
    var color: Color = .secondary
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(filled ? color.opacity(0.20) : Color.secondary.opacity(0.14), in: Capsule())
            .foregroundStyle(filled ? color : .secondary)
    }
}
