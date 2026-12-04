// [INPUT]: 当前日期范围的报表和明细操作。
// [OUTPUT]: 显示当前筛选的记录和合计，翻页时保留箭头与页脚位置，数据缩减时自动回到有效页。
// [POS]: 主工作区明细页；按可见行显示归档日期及可靠的记录时间，保留记录身份与分页。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI

struct RecordsView: View {
    let report: UsageReport
    let isActive: Bool
    let selectedID: UsageDetail.ID?
    let compactColumns: Bool
    let openDetail: (UsageDetail) -> Void
    let openDatePicker: () -> Void
    @Environment(UsageStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.timeZone) private var timeZone
    @Namespace private var pageIndicator
    @State private var labels: [UsageDetail.ID: RecordLabels] = [:]
    @State private var labelsFor: LabelsKey?

    private struct LabelsKey: Equatable {
        let revision: Int64
        let filter: UsageFilter
        let language: String
        let timeZone: TimeZone
    }
    private struct LabelsTaskKey: Equatable {
        let labels: LabelsKey
        let isActive: Bool
    }

    private var labelsKey: LabelsKey {
        LabelsKey(revision: report.revision, filter: displayedFilter,
                  language: Localization.identifier, timeZone: timeZone)
    }

    private struct TableLayout {
        let date: CGFloat
        let time: CGFloat
        let tool: CGFloat
        let tokens: CGFloat
        let cost: CGFloat
        let spacing: CGFloat
        let inset: CGFloat
        let arrow: CGFloat = 12

        static let standard = Self(date: 108, time: 48, tool: 104, tokens: 102, cost: 100, spacing: 12, inset: 16)
        static let compact = Self(date: 92, time: 48, tool: 72, tokens: 96, cost: 84, spacing: 8, inset: 12)
    }
    private var displayedFilter: UsageFilter { store.reportFilter ?? store.reportSelection }
    private var hasDimensions: Bool {
        displayedFilter.client != nil || displayedFilter.provider != nil || displayedFilter.model != nil
            || displayedFilter.source != nil || displayedFilter.conversation != nil
    }
    private var page: Int { displayedFilter.offset / displayedFilter.limit }
    private var pageCount: Int { max(1, (Int(report.summary.recordCount) + displayedFilter.limit - 1) / displayedFilter.limit) }
    private var replacementPage: Int? {
        guard isActive, displayedFilter == store.reportSelection, !store.loading, page >= pageCount else { return nil }
        return pageCount - 1
    }
    enum PageItem: Hashable {
        case page(Int)
        case leadingEllipsis
        case trailingEllipsis

        static func make(page: Int, pageCount: Int) -> [Self] {
            guard pageCount > 7 else { return (0..<max(0, pageCount)).map(Self.page) }
            let last = pageCount - 1
            if page <= 3 {
                return (0...4).map(Self.page) + [.trailingEllipsis, .page(last)]
            }
            if page >= last - 3 {
                return [.page(0), .leadingEllipsis] + ((last - 4)...last).map(Self.page)
            }
            return [.page(0), .leadingEllipsis, .page(page - 1), .page(page), .page(page + 1), .trailingEllipsis, .page(last)]
        }
    }

    private var pageItems: [PageItem] {
        PageItem.make(page: page, pageCount: pageCount)
    }
    var body: some View {
        let preparedLabels = labelsFor == labelsKey ? labels : [:]
        return VStack(spacing: 0) {
            GeometryReader { geometry in
                let compact = compactColumns || geometry.size.width < 670
                let layout: TableLayout = compact ? .compact : .standard
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        reportHeader(layout)
                        Divider()
                        columns(layout, date: Text(L("field.date")), time: Text(L("field.time")),
                                tool: Text(L("field.tool")), model: Text(L("field.model")), tokens: Text("Tokens"),
                                cost: Text(L("cost.estimate")), arrow: Text(""))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .frame(height: 36).background(WorkspaceStyle.canvas(scheme).opacity(0.65))
                        Divider()
                        if report.details.isEmpty {
                            emptyRecords.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollViewReader { scroll in
                                ScrollView(.vertical) {
                                    LazyVStack(spacing: 0) {
                                        Color.clear.frame(height: 0).id("top")
                                        ForEach(report.details) { detail in
                                            let recordLabels = preparedLabels[detail.id]
                                            Button { openDetail(detail) } label: {
                                                columns(layout,
                                                    date: Text(recordLabels?.date(compact: compact) ?? Localization.day(detail.date, compact: compact)),
                                                    time: Text(recordLabels?.time ?? RecordTime.display(detail, fallbackTimeZone: timeZone)).monospacedDigit(),
                                                    tool: BrandLabel(name: detail.client, kind: .tool, title: clientName(detail.client)),
                                                    model: HStack(spacing: 5) {
                                                        BrandLabel(name: detail.model, kind: .model).fontWeight(.medium)
                                                        if let mode = detail.inferenceSpeed, mode.isFast {
                                                            FastModeMark(helpText: mode.fastHelp)
                                                        }
                                                    },
                                                    tokens: Text(compactTokens(detail.total)).monospacedDigit(),
                                                    cost: Text(usd(detail.estimatedCostUsd)).monospacedDigit(),
                                                    arrow: Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary))
                                                .font(.callout).frame(height: 38).contentShape(Rectangle())
                                                .background(selectedID == detail.id ? WorkspaceStyle.selection.opacity(0.12) : .clear)
                                            }
                                            .buttonStyle(WorkspaceHoverStyle())
                                            .accessibilityElement(children: .combine)
                                            .accessibilityHint(L("action.record_details"))
                                            .accessibilityAddTraits(selectedID == detail.id ? .isSelected : [])
                                            Divider().opacity(0.55).padding(.horizontal, 16)
                                        }
                                    }
                                }
                                .onChange(of: displayedFilter) { _, _ in scroll.scrollTo("top", anchor: .top) }
                            }
                        }
                    }.frame(width: max(606, geometry.size.width), height: geometry.size.height)
                }
            }
            if !report.details.isEmpty {
                Divider()
                Group {
                    if pageCount > 1 {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { rangeLabel; Spacer(minLength: 8); pageSize; pageButtons }
                            VStack(spacing: 10) {
                                HStack { rangeLabel; Spacer(); pageSize }
                                HStack { Spacer(); pageButtons }
                            }
                        }
                    } else {
                        HStack {
                            rangeLabel
                            Spacer()
                            if report.summary.recordCount > 50 { pageSize }
                        }
                    }
                }.padding(12)
            }
        }
        .background(WorkspaceStyle.surface(scheme), in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: LabelsTaskKey(labels: labelsKey, isActive: isActive)) {
            let key = labelsKey
            guard isActive, labelsFor != key else { return }
            let prepared = await RecordLabels.prepare(report.details, language: key.language, timeZone: key.timeZone)
            guard !Task.isCancelled, key == labelsKey else { return }
            labels = prepared
            labelsFor = key
        }
        .onChange(of: replacementPage, initial: true) { _, page in
            if let page { go(to: page) }
        }
    }

    private func reportHeader(_ layout: TableLayout) -> some View {
        let summary = report.summary
        let range = isActive ? DashboardDateSpan(from: displayedFilter.from, to: displayedFilter.to) : nil
        let tokenTotal = summary.tokens.formatted(.number.locale(Localization.locale))
        let costTotal = usd(summary.knownEstimatedCostUsd)
        return HStack(spacing: layout.spacing) {
            DashboardRollingValue(text: LF("usage.record_count", summary.recordCount),
                                  value: Double(summary.recordCount),
                                  range: range,
                                  style: .headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            if summary.recordCount > 0 {
                DashboardRollingValue(text: tokenTotal, value: Double(summary.tokens), range: range, style: .calloutMedium)
                    .accessibilityLabel(L("usage.tokens"))
                    .accessibilityValue(tokenTotal)
                    .frame(width: layout.tokens, alignment: .trailing)
                DashboardRollingValue(text: summary.knownEstimatedCostUsd == nil ? "—" : costTotal,
                                      value: summary.knownEstimatedCostUsd, range: range, style: .calloutMedium)
                    .accessibilityLabel(L(summary.costStatus == "partial" ? "cost.known" : "cost.estimate"))
                    .accessibilityValue(costTotal)
                    .frame(width: layout.cost, alignment: .trailing)
                Color.clear.frame(width: layout.arrow, height: 1).accessibilityHidden(true)
            }
        }
        .font(.callout.weight(.medium)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, layout.inset)
        .frame(height: 50)
    }

    @ViewBuilder private var emptyRecords: some View {
        let hasOtherPages = report.summary.recordCount > 0
        let title = hasOtherPages ? "record.empty_page" : hasDimensions ? "record.no_matches" : "usage.empty"
        if hasOtherPages && (replacementPage != nil || store.loading) {
            ProgressView().controlSize(.small).accessibilityLabel(L("usage.loading"))
        } else {
            ContentUnavailableView {
                Label { Text(L(title)) } icon: { DesktopSymbol(hasDimensions ? .filter : .records, size: 30) }
            } actions: {
                if displayedFilter == store.reportSelection && !store.loading {
                    if hasOtherPages {
                        Button(L("record.first_page")) { go(to: 0) }
                    } else if hasDimensions {
                        Button(L("record.clear_filters"), action: store.clearRecordFilters)
                    } else {
                        Button(L("record.change_dates"), action: openDatePicker)
                    }
                }
            }
        }
    }


    private func columns<DateColumn: View, TimeColumn: View, ToolColumn: View, ModelColumn: View,
                         TokensColumn: View, CostColumn: View, ArrowColumn: View>(
        _ layout: TableLayout, date: DateColumn, time: TimeColumn, tool: ToolColumn, model: ModelColumn,
        tokens: TokensColumn, cost: CostColumn, arrow: ArrowColumn
    ) -> some View {
        HStack(spacing: layout.spacing) {
            date.frame(width: layout.date, alignment: .leading)
            time.frame(width: layout.time, alignment: .leading)
            tool.frame(width: layout.tool, alignment: .leading)
            model.frame(maxWidth: .infinity, alignment: .leading)
            tokens.frame(width: layout.tokens, alignment: .trailing)
            cost.frame(width: layout.cost, alignment: .trailing)
            arrow.frame(width: layout.arrow)
        }.lineLimit(1).truncationMode(.middle).padding(.horizontal, layout.inset)
    }
    private var rangeLabel: some View {
        let count = report.summary.recordCount
        return ZStack(alignment: .leading) {
            Text(LF("record.range", count, count, count)).hidden().accessibilityHidden(true)
            Text(LF("record.range", report.details.isEmpty ? 0 : displayedFilter.offset + 1,
                    displayedFilter.offset + report.details.count, count))
        }.font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
    }
    private var pageSize: some View {
        WorkspaceDropdown(
            label: L("pagination.page_size"),
            selection: Binding(
                get: { store.filter.limit },
                set: { value in
                    var filter = store.filter; filter.limit = value; filter.offset = 0; store.filter = filter
                }
            ),
            options: [50, 100, 200], width: 100, title: { LF("pagination.per_page", $0) }
        ).controlSize(.small).disabled(store.loading)
    }
    private var pageButtons: some View {
        HStack(spacing: 3) {
            pageArrow("chevron.left", title: L("action.previous"), destination: page - 1).disabled(page == 0 || store.loading)
            ForEach(pageItems, id: \.self) { item in
                switch item {
                case .leadingEllipsis, .trailingEllipsis:
                    pageSlot.overlay { Text("…").foregroundStyle(.secondary) }
                case .page(let number):
                    Button { go(to: number) } label: {
                        pageSlot
                            .overlay {
                                Text("\(number + 1)").monospacedDigit()
                                    .fontWeight(number == page ? .semibold : .regular)
                            }
                            .contentShape(Rectangle())
                            .background {
                                if number == page {
                                    RoundedRectangle(cornerRadius: 6).fill(WorkspaceStyle.selection.opacity(0.15))
                                        .matchedGeometryEffect(id: "page", in: pageIndicator)
                                }
                            }
                    }.buttonStyle(WorkspaceHoverStyle()).disabled(store.loading)
                        .accessibilityLabel(LF("pagination.go_to", number + 1))
                        .accessibilityAddTraits(number == page ? [.isSelected] : [])
                }
            }
            pageArrow("chevron.right", title: L("action.next"), destination: page + 1).disabled(page == pageCount - 1 || store.loading)
        }.font(.callout).fixedSize()
            .animation(DashboardMotion.animation(DashboardMotion.pagination, reduceMotion: reduceMotion), value: page)
    }
    private var pageSlot: some View {
        Text("\(pageCount)").monospacedDigit().fontWeight(.semibold)
            .frame(minWidth: 28, minHeight: 28).hidden().accessibilityHidden(true)
    }
    private func pageArrow(_ icon: String, title: String, destination: Int) -> some View {
        Button { go(to: destination) } label: { Image(systemName: icon).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(WorkspaceHoverStyle()).accessibilityLabel(title)
    }
    private func go(to page: Int) {
        guard (0..<pageCount).contains(page) else { return }
        let offset = page * store.filter.limit
        if store.filter.offset != offset { store.filter.offset = offset }
    }
}

enum RecordTime {
    static func display(_ detail: UsageDetail, fallbackTimeZone: TimeZone) -> String {
        let granularity = detail.metadata["granularity"].string
        guard let timestamp = detail.timestampMs, granularity != "day", granularity != "sourceRecord" else { return "—" }
        let zone = detail.timezone.flatMap(TimeZone.init(identifier:)) ?? fallbackTimeZone
        let instant = Date(timeIntervalSince1970: Double(timestamp) / 1_000)
        guard Localization.dayKey(instant, timeZone: zone) == detail.date else { return "—" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = calendar.dateComponents([.hour, .minute], from: instant)
        guard let hour = components.hour, let minute = components.minute else { return "—" }
        return String(format: "%02d:%02d", hour, minute)
    }
}

private struct RecordLabels: Sendable {
    let standardDate: String
    let compactDate: String
    let time: String

    func date(compact: Bool) -> String { compact ? compactDate : standardDate }

    @concurrent static func prepare(_ details: [UsageDetail], language: String, timeZone: TimeZone) async -> [UsageDetail.ID: Self] {
        var dates: [String: (standard: String, compact: String)] = [:]
        var result: [UsageDetail.ID: Self] = [:]
        for detail in details {
            guard !Task.isCancelled else { return [:] }
            let date: (standard: String, compact: String)
            if let cached = dates[detail.date] {
                date = cached
            } else {
                let standard = Localization.day(detail.date, compact: false, language: language)
                let compact = language == "zh-Hans" ? Localization.day(detail.date, compact: true, language: language) : standard
                date = (standard, compact)
                dates[detail.date] = date
            }
            result[detail.id] = Self(standardDate: date.standard, compactDate: date.compact,
                                     time: RecordTime.display(detail, fallbackTimeZone: timeZone))
        }
        return result
    }
}
