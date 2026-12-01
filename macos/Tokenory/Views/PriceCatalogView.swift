// [INPUT]: 接收完整目录、账本已用模型、范围和模型选择。
// [OUTPUT]: 直接复用完整价格目录；在独立搜索框内过滤已排序的模型选项。
// [POS]: 设置价格页的只读目录；折叠状态不改变计价数据。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI

struct PriceCatalogView: View {
    let providers: [PriceProviderGroup]
    let usedModels: Set<PriceModelIdentity>
    @AppStorage("priceCatalog.usedOnly") private var usedOnly = false
    @State private var selectedModel: PriceModelIdentity?
    @State private var showingPicker = false
    @State private var expandedProviders: Set<String> = []

    private var filtered: [PriceProviderGroup] {
        guard usedOnly || selectedModel != nil else { return providers }
        return providers.compactMap { provider in
            if let selectedModel, provider.id != selectedModel.provider { return nil }
            let groups = provider.groups.compactMap { group -> PriceRateGroup? in
                let entries = group.entries.filter { entry in
                    (!usedOnly || usedModels.contains(PriceModelIdentity(provider: entry.provider, model: entry.model)))
                        && (selectedModel == nil || selectedModel == PriceModelIdentity(provider: entry.provider, model: entry.model))
                }
                return entries.isEmpty ? nil : PriceRateGroup(entries: entries)
            }
            return groups.isEmpty ? nil : PriceProviderGroup(id: provider.id, groups: groups)
        }
    }

    private struct ModelOption: Identifiable {
        let id: PriceModelIdentity
        let provider: String
        let title: String
    }

    private var modelOptions: [ModelOption] {
        var seen = Set<PriceModelIdentity>()
        return providers.flatMap { provider in
            provider.groups.flatMap(\.entries).compactMap { entry in
                let id = PriceModelIdentity(provider: entry.provider, model: entry.model)
                guard (!usedOnly || usedModels.contains(id)),
                      seen.insert(id).inserted else { return nil }
                return ModelOption(id: id, provider: provider.title, title: modelTitle(entry))
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private var selectionTitle: String {
        guard let selectedModel else { return L(usedOnly ? "price.scope_used" : "price.scope_all") }
        let provider = providers.first { $0.id == selectedModel.provider }
        let entry = provider?.groups.lazy.flatMap(\.entries).first { $0.model == selectedModel.model }
        return "\(provider?.title ?? selectedModel.provider) · \(entry.map(modelTitle) ?? selectedModel.model)"
    }

    var body: some View {
        let visible = filtered
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text(L("price.rate_units")).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                catalogPicker
            }
            LazyVStack(alignment: .leading, spacing: 4) {
                if visible.isEmpty { Text(L("filter.no_models")).foregroundStyle(.secondary).padding(.vertical, 16) }
                ForEach(visible) { provider in
                    let hasSchedule = provider.groups.contains { $0.entries[0].schedule == "deepseek-cn-2026-v1" }
                    DisclosureGroup(isExpanded: Binding(
                        get: { expandedProviders.contains(provider.id) },
                        set: { if $0 { expandedProviders.insert(provider.id) } else { expandedProviders.remove(provider.id) } }
                    )) {
                        VStack(alignment: .leading, spacing: 10) {
                            if ProviderBrand.all[provider.id]?.subscription == true {
                                Text(L("price.subscription_rates")).font(.caption).foregroundStyle(.secondary)
                            }
                            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 0) {
                                GridRow {
                                    Text(L("field.model")).frame(maxWidth: .infinity, alignment: .leading)
                                    if hasSchedule { Text(L("price.period")) }
                                    Text(L("token.input")).frame(width: 72, alignment: .trailing)
                                    Text(L("token.cache_read")).frame(width: 72, alignment: .trailing)
                                    Text(L("token.output")).frame(width: 72, alignment: .trailing)
                                }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
                                Divider().gridCellUnsizedAxes(.horizontal)
                                ForEach(provider.groups) { group in
                                    GridRow(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ForEach(group.entries, id: \.model) { entry in
                                                BrandLabel(name: entry.model, kind: .model, title: modelTitle(entry)).textSelection(.enabled)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }.frame(maxWidth: .infinity, alignment: .leading)
                                        if hasSchedule {
                                            VStack(alignment: .leading, spacing: 6) {
                                                if group.entries[0].schedule == "deepseek-cn-2026-v1" {
                                                    Text(L("price.peak"))
                                                    Text(L("price.off_peak"))
                                                } else { Text("—") }
                                            }.foregroundStyle(.secondary)
                                        }
                                        rate(group, "input_cost_per_token")
                                        rate(group, "cache_read_input_token_cost")
                                        rate(group, "output_cost_per_token")
                                    }.font(.callout).padding(.vertical, 12)
                                    Divider().gridCellUnsizedAxes(.horizontal)
                                }
                            }
                            .accessibilityRepresentation {
                                VStack {
                                    ForEach(provider.groups) { group in
                                        VStack {
                                            Text(group.entries.map { modelTitle($0) }.joined(separator: ", "))
                                            Text("\(L("token.input")): \(accessibleRate(group, "input_cost_per_token"))")
                                            Text("\(L("token.cache_read")): \(accessibleRate(group, "cache_read_input_token_cost"))")
                                            Text("\(L("token.output")): \(accessibleRate(group, "output_cost_per_token"))")
                                        }.accessibilityElement(children: .combine)
                                    }
                                }.accessibilityElement(children: .contain).accessibilityLabel(provider.title)
                            }
                            if provider.id == "deepseek" && hasSchedule {
                                Text(L("price.deepseek_schedule")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Link(L("price.official_page"), destination: URL(string: "https://api-docs.deepseek.com/quick_start/pricing/")!).font(.caption)
                            }
                        }
                    } label: {
                        BrandLabel(name: provider.id, kind: .provider, title: provider.title, size: 18).font(.headline)
                            .accessibilityLabel(provider.title)
                    }
                    .disclosureGroupStyle(WorkspaceDisclosureStyle())
                    .accessibilityIdentifier("price-provider-" + provider.id)
                }
            }
        }
    }

    private var catalogPicker: some View {
        WorkspaceDropdownTrigger(label: L("price.scope"), value: selectionTitle, width: 240) {
            showingPicker = true
        }
        .accessibilityIdentifier("price-catalog-scope")
        .popover(isPresented: $showingPicker, arrowEdge: .bottom) {
            ModelPicker(options: modelOptions, usedOnly: usedOnly, selectedModel: selectedModel,
                        selectScope: selectScope, select: select)
        }
    }

    private struct ModelPicker: View {
        let options: [ModelOption]
        let usedOnly: Bool
        let selectedModel: PriceModelIdentity?
        let selectScope: (Bool) -> Void
        let select: (PriceModelIdentity) -> Void
        @State private var query = ""
        @FocusState private var searchFocused: Bool

        var body: some View {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = search.isEmpty ? options : options.filter {
                $0.provider.localizedCaseInsensitiveContains(search) || $0.id.model.localizedCaseInsensitiveContains(search)
            }
            return VStack(spacing: 0) {
                WorkspaceDropdownSearchField(prompt: L("filter.search_models"), text: $query, focus: $searchFocused) {
                    if let first = matches.first { select(first.id) }
                }
                Divider()
                VStack(spacing: 2) {
                    WorkspaceDropdownRow(selected: !usedOnly) {
                        selectScope(false)
                    } content: {
                        Text(L("price.scope_all"))
                    }
                    WorkspaceDropdownRow(selected: usedOnly) {
                        selectScope(true)
                    } content: {
                        Text(L("price.scope_used"))
                    }
                }.padding(6)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(matches) { option in
                            WorkspaceDropdownRow(selected: selectedModel == option.id) {
                                select(option.id)
                            } content: {
                                BrandIcon(name: option.id.model, kind: .model)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.title).lineLimit(1).truncationMode(.middle)
                                    Text(option.provider).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        if matches.isEmpty {
                            Text(L("filter.no_models")).font(.caption).foregroundStyle(.secondary).padding(16)
                        }
                    }.padding(6)
                }
                .frame(maxHeight: 290)
            }
            .frame(width: 320)
            .onAppear { searchFocused = true }
        }
    }

    private func selectScope(usedOnly: Bool) {
        self.usedOnly = usedOnly
        selectedModel = nil
        showingPicker = false
    }

    private func select(_ model: PriceModelIdentity) {
        selectedModel = model
        expandedProviders.insert(model.provider)
        showingPicker = false
    }
    private func modelTitle(_ entry: PriceCatalogEntry) -> String {
        entry.provider == "devin" && entry.model == "compactor" ? L("price.compactor_reference") : entry.model
    }
    private func rate(_ group: PriceRateGroup, _ key: String) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text(rateText(group, key))
            if group.entries[0].schedule == "deepseek-cn-2026-v1" {
                Text(rateText(group, key, factor: 0.5))
            }
        }.monospacedDigit().frame(width: 72, alignment: .trailing).textSelection(.enabled)
    }
    private func accessibleRate(_ group: PriceRateGroup, _ key: String) -> String {
        guard group.entries[0].schedule == "deepseek-cn-2026-v1" else { return rateText(group, key) }
        return "\(L("price.peak")) \(rateText(group, key)), \(L("price.off_peak")) \(rateText(group, key, factor: 0.5))"
    }
    private func rateText(_ group: PriceRateGroup, _ key: String, factor: Double = 1) -> String {
        group.price(key).map {
            ($0 * 1_000_000 * factor).formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(2...4)))
        } ?? L("value.unavailable")
    }
}
