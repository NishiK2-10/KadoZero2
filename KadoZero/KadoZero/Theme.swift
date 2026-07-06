//
//  Theme.swift
//  KadoZero
//
//  デザインシステム / 共有コンポーネント / Apple Intelligence 風エフェクト
//

import SwiftUI

// MARK: - Color helpers

extension Color {
    /// Light / Dark をひとつの Color で持つダイナミックカラー。
    static func dynamic(light: Color, dark: Color) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }

    static func hex(_ value: UInt32) -> Color {
        Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

// MARK: - Design tokens

/// インディゴ × バイオレット × ピンクのオーロラ系。Light/Dark 両対応。
enum KZTheme {
    static var brand: Color {
        .dynamic(light: .hex(0x7B61FF), dark: .hex(0xA296FF))
    }
    static var brandDeep: Color {
        .dynamic(light: .hex(0x5A47E5), dark: .hex(0xC5BBFF))
    }
    static var danger: Color {
        .dynamic(light: .hex(0xF24D66), dark: .hex(0xFF7F92))
    }

    /// 自分のバブル: インディゴ → バイオレット → ピンク のオーロラグラデーション
    static var meBubbleFill: LinearGradient {
        LinearGradient(
            colors: [
                .dynamic(light: .hex(0x7B6CFF), dark: .hex(0x8C7DFF)),
                .dynamic(light: .hex(0xA065E0), dark: .hex(0xB678EE)),
                .dynamic(light: .hex(0xE58FBA), dark: .hex(0xE99FCC))
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// 背景 : Light = 白 → 淡ラベンダー / Dark = ミッドナイト → ディープバイオレット
    static var chatBackground: LinearGradient {
        LinearGradient(
            colors: [
                .dynamic(light: .hex(0xFFFFFF), dark: .hex(0x0E0B1F)),
                .dynamic(light: .hex(0xF4F0FF), dark: .hex(0x1A1136))
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Apple Intelligence ライクなオーロラ調パレット（虹色のシマー）
    static let auroraPalette: [Color] = [
        .hex(0xF85786),
        .hex(0xC75BF5),
        .hex(0x4D8CFF),
        .hex(0x33D9F2),
        .hex(0xFAB44F),
        .hex(0xF85786)
    ]

    /// LINE 風リアクション候補
    static let reactionEmojis = ["❤️", "😂", "😮", "😢", "👍", "🙏"]
}

enum KZRadius {
    static let bubbleBig: CGFloat = 20
    static let bubbleSmall: CGFloat = 6
    static let card: CGFloat = 16
    static let input: CGFloat = 22
}

// MARK: - 時刻フォーマット

enum KZTimeFormat {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "H:mm"
        return f
    }()

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "EEEE"
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M/d"
        return f
    }()

    private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M月d日(E)"
        return f
    }()

    /// バブル横の時刻 "14:03"
    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    /// トーク一覧用: 今日=時刻 / 昨日 / 今週=曜日 / それ以前=M/d
    static func listStamp(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return time(date) }
        if cal.isDateInYesterday(date) { return "昨日" }
        if let weekAgo = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: Date())), date >= weekAgo {
            return weekdayFormatter.string(from: date)
        }
        return dateFormatter.string(from: date)
    }

    /// 日付セパレータ "7月6日(月)" / 今日 / 昨日
    static func daySeparator(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "今日" }
        if cal.isDateInYesterday(date) { return "昨日" }
        return fullDateFormatter.string(from: date)
    }
}

// MARK: - Avatar

struct AvatarView: View {
    let seed: String
    let displayName: String
    var size: CGFloat = 44

    private static let palettes: [[Color]] = [
        [.pink, .orange],
        [.purple, .blue],
        [.green, .teal],
        [.indigo, .cyan],
        [.orange, .yellow],
        [.mint, .blue],
        [.red, .purple],
        [.brown, .orange]
    ]

    private var initial: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    private var palette: [Color] {
        let sum = seed.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return Self.palettes[abs(sum) % Self.palettes.count]
    }

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(
                Text(initial)
                    .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            )
            .frame(width: size, height: size)
    }
}

// MARK: - Apple Intelligence inspired effects

/// 任意のシェイプに沿って回転するオーロラ調ボーダー。AI 処理中の合図として使う。
struct AuroraBorderModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var isActive: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if isActive {
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let angle = Angle(degrees: (t * 90).truncatingRemainder(dividingBy: 360))
                    ZStack {
                        shape
                            .strokeBorder(
                                AngularGradient(
                                    gradient: Gradient(colors: KZTheme.auroraPalette),
                                    center: .center,
                                    angle: angle
                                ),
                                lineWidth: 1.6
                            )
                        shape
                            .strokeBorder(
                                AngularGradient(
                                    gradient: Gradient(colors: KZTheme.auroraPalette),
                                    center: .center,
                                    angle: angle
                                ),
                                lineWidth: 3
                            )
                            .blur(radius: 6)
                            .opacity(0.7)
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }
}

extension View {
    func auroraBorder<S: InsettableShape>(_ shape: S, isActive: Bool) -> some View {
        modifier(AuroraBorderModifier(shape: shape, isActive: isActive))
    }
}

/// 一瞬だけ斜めに通り抜ける光のスイープ。確定タイミングのご褒美演出。
struct AuroraSweep: View {
    var trigger: Bool
    @State private var phase: CGFloat = -0.3

    var body: some View {
        GeometryReader { _ in
            LinearGradient(
                stops: [
                    .init(color: .clear, location: max(0, phase - 0.15)),
                    .init(color: .white.opacity(0.65), location: phase),
                    .init(color: .clear, location: min(1, phase + 0.15))
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .blendMode(.plusLighter)
        }
        .onChange(of: trigger) { _, _ in
            phase = -0.3
            withAnimation(.easeOut(duration: 0.7)) {
                phase = 1.3
            }
        }
    }
}

/// 流れる光でテキストを読ませるシマー表現。
struct ShimmerText: View {
    let text: String
    var font: Font = .footnote.weight(.medium)

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let phase = CGFloat((sin(t * 1.8) + 1) / 2)

            Text(text)
                .font(font)
                .foregroundStyle(.secondary)
                .overlay {
                    Text(text)
                        .font(font)
                        .foregroundStyle(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: max(0, phase - 0.22)),
                                    .init(color: .primary, location: phase),
                                    .init(color: .clear, location: min(1, phase + 0.22))
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
        }
    }
}

/// オーロラ調に回転する小さなオーブ。
struct IntelligenceOrb: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let angle = Angle(degrees: (t * 180).truncatingRemainder(dividingBy: 360))
            ZStack {
                Circle()
                    .fill(
                        AngularGradient(
                            gradient: Gradient(colors: KZTheme.auroraPalette),
                            center: .center,
                            angle: angle
                        )
                    )
                    .blur(radius: 2)
                Circle()
                    .stroke(.white.opacity(0.6), lineWidth: 0.6)
            }
        }
    }
}

/// AI が文面を整えていることを伝えるバー。
struct IntelligenceThinkingBar: View {
    var label: String = "文面を整えています"

    var body: some View {
        HStack(spacing: 10) {
            IntelligenceOrb()
                .frame(width: 18, height: 18)
            ShimmerText(text: label)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay {
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.pink.opacity(0.45),
                            Color.blue.opacity(0.45),
                            Color.purple.opacity(0.45)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 0.8
                )
        }
    }
}

/// 相手が入力中のドットアニメーション (LINE 風)
struct TypingIndicatorBubble: View {
    @State private var animate = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color.secondary.opacity(0.7))
                    .frame(width: 7, height: 7)
                    .offset(y: animate ? -4 : 2)
                    .animation(
                        .easeInOut(duration: 0.5)
                        .repeatForever(autoreverses: true)
                        .delay(Double(index) * 0.16),
                        value: animate
                    )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: KZRadius.bubbleBig,
                bottomLeadingRadius: KZRadius.bubbleSmall,
                bottomTrailingRadius: KZRadius.bubbleBig,
                topTrailingRadius: KZRadius.bubbleBig,
                style: .continuous
            )
            .fill(Color(uiColor: .secondarySystemBackground))
        )
        .onAppear { animate = true }
    }
}

/// 日付セパレータのチップ
struct DateSeparatorChip: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Capsule().fill(.ultraThinMaterial))
            .frame(maxWidth: .infinity)
    }
}

// MARK: - List rows

struct ChatListRow: View {
    let title: String
    let subtitle: String
    var timestamp: String? = nil
    var unreadCount: Int = 0

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(seed: title, displayName: title, size: 48)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    if let timestamp {
                        Text(timestamp)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if unreadCount > 0 {
                        Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(KZTheme.brand))
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct FriendRow: View {
    let displayName: String
    let handle: String
    var statusMessage: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(
                seed: handle.isEmpty ? displayName : handle,
                displayName: displayName,
                size: 44
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: 15, weight: .semibold))
                Text(statusMessage?.isEmpty == false ? statusMessage! : handle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Brand mark (静的 Launch ロゴと同形状)

struct KadoZeroMark: View {
    var size: CGFloat = 120
    var showAurora: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                .fill(Color.white)
                .shadow(color: Color.black.opacity(0.18), radius: size * 0.05, y: size * 0.012)

            if showAurora {
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let angle = Angle(degrees: (t * 90).truncatingRemainder(dividingBy: 360))
                    RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                        .strokeBorder(
                            AngularGradient(
                                gradient: Gradient(colors: KZTheme.auroraPalette),
                                center: .center,
                                angle: angle
                            ),
                            lineWidth: size * 0.018
                        )
                        .blur(radius: size * 0.025)
                        .opacity(0.85)
                }
                .allowsHitTesting(false)
            }

            Text("0")
                .font(.system(size: size * 0.62, weight: .black, design: .rounded))
                .foregroundStyle(Color.hex(0x4934C2))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Brand title (gradient)

struct BrandTitle: View {
    var text: String = "KadoZero"
    var size: CGFloat = 40

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .foregroundStyle(
                LinearGradient(
                    colors: [KZTheme.brand, KZTheme.brandDeep, Color.blue],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
    }
}
