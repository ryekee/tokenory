// [INPUT]: The primary app icon, yearly persona and supporting ledger statistics.
// [OUTPUT]: Bilingual physicist cards. The caption is the user's voice, never a quotation.
// [POS]: Identical to App/Recap/AnnualRecapPoster.swift on iOS.
import SwiftUI

enum RecapPhysicist: String, CaseIterable {
    case starter, orchestrator, nightOwl, deepReasoner, cacheArchitect, marathoner, explorer, builder

    var asset: String { "Physicist-" + rawValue }

    var name: (zh: String, en: String) {
        switch self {
        case .starter: ("牛顿", "Isaac Newton")
        case .orchestrator: ("费曼", "Richard Feynman")
        case .nightOwl: ("伽利略", "Galileo Galilei")
        case .deepReasoner: ("爱因斯坦", "Albert Einstein")
        case .cacheArchitect: ("麦克斯韦", "James Clerk Maxwell")
        case .marathoner: ("居里夫人", "Marie Curie")
        case .explorer: ("吴健雄", "Chien-Shiung Wu")
        case .builder: ("法拉第", "Michael Faraday")
        }
    }

    func caption(_ report: AnnualRecapReport, chinese: Bool) -> (headline: String, evidence: String) {
        switch self {
        case .starter:
            return chinese ? ("灵感，砸到我了。", "今年有 \(report.activeDays) 天，我和 AI 一起动手。")
                           : ("My apple just dropped.", "AI and I got started this year.")
        case .orchestrator:
            let n = report.subagents.total.formatted(.number.locale(Locale(identifier: "en_US")))
            return chinese ? ("一个人，带了一支乐队。", "今年我让子代理上场了 \(n) 次。")
                           : ("My one-person orchestra.", "I called in subagents \(n) times this year.")
        case .nightOwl:
            let share = Int((Double(report.lateNightTokens) / Double(max(1, report.totalTokens)) * 100).rounded())
            return chinese ? ("月亮知道我有多忙。", "我有 \(share)% 的 Tokens 用在深夜。")
                           : ("The moon saw it all.", "I used \(share)% of my tokens late at night.")
        case .deepReasoner:
            let high = report.effortCounts.filter { ["high", "xhigh", "max", "ultra"].contains($0.key) }.values.reduce(0, +)
            return chinese ? ("再想想，时间是相对的。", "有 \(high) 个回合，我让 AI 多想了一会儿。")
                           : ("Time is relative. Think again.", "I went for deeper reasoning on \(high) turns.")
        case .cacheArchitect:
            let share = (report.cacheHitRate * 100).formatted(.number.precision(.fractionLength(0...1)))
            return chinese ? ("说过的话，宇宙都记得。", "我的输入有 \(share)% 命中了缓存。")
                           : ("The universe remembers.", "\(share)% of my input came from cache.")
        case .marathoner:
            return chinese ? ("明天见。真的明天见。", "我和 AI 连续搭档了 \(report.longestStreak) 天。")
                           : ("Same time tomorrow?", "AI and I showed up \(report.longestStreak) days in a row.")
        case .explorer:
            return chinese ? ("都试试，万一呢？", "我用 \(report.clients.count) 款工具，试了 \(report.modelsByTokens.count) 个模型。")
                           : ("What if I tried them all?", "I tried \(report.modelsByTokens.count) models across \(report.clients.count) tools.")
        case .builder:
            return chinese ? ("灵感靠偶遇，动手靠我。", "今年有 \(report.activeDays) 天，我和 AI 一起动手。")
                           : ("Ideas come and go. I build.", "I worked with AI on \(report.activeDays) days this year.")
        }
    }
}

struct AnnualRecapPoster: View {
    let report: AnnualRecapReport
    let tokens: String
    let chinese: Bool
    var wide = false
    var demo = false

    private var guest: RecapPhysicist { RecapPhysicist(rawValue: report.persona.id) ?? .builder }
    private let ink = Color(red: 0.055, green: 0.043, blue: 0.065)
    private let graphite = Color(red: 0.052, green: 0.047, blue: 0.063)
    private let flame = Color(red: 1.0, green: 0.42, blue: 0.21)
    private let paper = Color(red: 1, green: 0.962, blue: 0.902)

    var body: some View {
        Group {
            if wide {
                HStack(spacing: 0) {
                    portrait(side: 336).frame(width: 404)
                    VStack(alignment: .leading, spacing: 0) {
                        masthead
                        Spacer()
                        message
                        Spacer()
                        stats
                    }
                    .padding(.trailing, 30).padding(.vertical, 35)
                }
                .frame(width: 800, height: 450)
            } else {
                VStack(spacing: 0) {
                    masthead.padding(.horizontal, 22).frame(height: 56)
                    portrait(side: 294).frame(width: 360, height: 372)
                    VStack(alignment: .leading, spacing: 0) {
                        message
                        Spacer()
                        stats
                    }
                    .padding(.horizontal, 22).padding(.vertical, 19)
                    .frame(width: 360, height: 212)
                    .background(graphite)
                }
                .frame(width: 360, height: 640)
            }
        }
        .background {
            LinearGradient(stops: [
                .init(color: graphite, location: 0),
                .init(color: flame.opacity(0.78), location: 0.13),
                .init(color: graphite, location: 0.15),
                .init(color: graphite, location: 0.37),
                .init(color: flame.opacity(0.38), location: 0.49),
                .init(color: graphite, location: 0.51),
                .init(color: graphite, location: 1)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            .background(graphite)
        }
        .clipped()
        .environment(\.dynamicTypeSize, .medium)
    }

    #if os(iOS)
    static let appIcon: UIImage? = {
        if let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String],
           let name = files.last,
           let img = UIImage(named: name) {
            return img
        }
        return UIImage(named: "AppIcon")
    }()
    #endif

    private var masthead: some View {
        HStack(spacing: 7) {
            #if os(macOS)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().renderingMode(.original)
                .frame(width: 30, height: 30)
            #else
            if let icon = Self.appIcon {
                Image(uiImage: icon)
                    .resizable().renderingMode(.original)
                    .frame(width: 25, height: 25)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            #endif
            Text(verbatim: "Tokenory").font(.system(size: 20, weight: .black)).tracking(-0.8)
            Spacer()
            Text(verbatim: "\(report.year)  /  " + (demo ? (chinese ? "示例" : "DEMO") : (chinese ? "年度回顾" : "RECAP")))
                .font(.system(size: 13, weight: .bold, design: .monospaced))
        }.foregroundStyle(paper)
    }

    private func portrait(side: CGFloat) -> some View {
        VStack(spacing: 0) {
            Image(guest.asset).resizable().renderingMode(.original)
                .frame(width: side, height: side)
                .accessibilityLabel(chinese ? guest.name.zh : guest.name.en)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: guest.name.en)
                    .font(.custom("TimesNewRomanPS-ItalicMT", size: side * 0.098))
                    .tracking(-1)
                Spacer(minLength: 0)
                if chinese {
                    Text(verbatim: guest.name.zh).font(.system(size: 14, weight: .bold))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.68)
            .foregroundStyle(ink)
            .frame(width: side, height: 37)
        }
        .padding(6)
        .background(paper)
        .shadow(color: .black.opacity(0.32), radius: 5, x: 2, y: 5)
        .rotationEffect(.degrees(-3.5))
        .overlay(alignment: .bottomTrailing) {
            VStack(spacing: 4) {
                Text(verbatim: chinese ? "我的 AI 人格" : "MY AI TYPE")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                Text(verbatim: chinese ? report.persona.titleZh : report.persona.titleEn)
                    .font(.system(size: chinese ? 16 : 15, weight: .black))
                    .multilineTextAlignment(.center)
                    .lineLimit(chinese ? 1 : 2).minimumScaleFactor(0.68)
                    .frame(width: 88)
            }
            .foregroundStyle(ink)
            .frame(width: 112, height: 112)
            .background(flame, in: Seal())
            .rotationEffect(.degrees(11))
            .offset(x: wide ? 7 : 16, y: -51)
        }
    }

    private var message: some View {
        let copy = guest.caption(report, chinese: chinese)
        return VStack(alignment: .leading, spacing: wide ? 16 : 8) {
            Text(verbatim: copy.headline)
                .font(.system(size: wide ? 35 : 28, weight: .black))
                .tracking(-0.9)
                .lineLimit(wide ? 2 : 1).minimumScaleFactor(0.68)
                .background(alignment: .bottomLeading) {
                    Rectangle().fill(flame.opacity(0.45)).frame(height: 10).offset(y: -2)
                }
            Text(verbatim: copy.evidence)
                .font(.system(size: wide ? 19 : 16, weight: .medium))
                .lineLimit(2).minimumScaleFactor(0.8)
        }
        .foregroundStyle(paper)
    }

    private var stats: some View {
        VStack(spacing: 12) {
            Rectangle().frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                stat(tokens, "Tokens").foregroundStyle(flame).frame(maxWidth: .infinity, alignment: .leading)
                stat("\(report.activeDays)", chinese ? "活跃天数" : "Active days").frame(minWidth: wide ? 78 : 64, alignment: .leading)
                stat("\(report.longestStreak)", chinese ? "最长连续天数" : "Best streak (d)")
            }
        }.foregroundStyle(paper)
    }

    private func stat(_ number: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: number).font(.system(size: wide ? 34 : 28, weight: .black, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.52)
            Text(verbatim: title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
    }

    private struct Seal: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                for step in 0..<48 {
                    let angle = Double(step) * .pi / 24
                    let r = rect.width * (step.isMultiple(of: 2) ? 0.5 : 0.456)
                    let p = CGPoint(x: rect.midX + r * cos(angle), y: rect.midY + r * sin(angle))
                    if step == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
            }
        }
    }
}
