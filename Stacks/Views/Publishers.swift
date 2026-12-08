import SwiftUI

struct PublisherRoute: Hashable { let name: String }

/// Groups your series by publisher. Uses the publisher Kavita read from each comic's info, then a guess
/// from the title for well-known series (Spawn → Image, Watchmen → DC…), and any publisher you set by hand
/// (long-press a series in a publisher's list). Hand-set publishers are saved on this phone.
@MainActor
final class PublisherStore: ObservableObject {
    static let shared = PublisherStore()
    static let unknown = "Unknown publisher"

    @Published private(set) var series: [Series] = []
    @Published private(set) var loading = false
    @Published private(set) var progress: Double = 0
    @Published private var fromKavita: [Int: String] = [:]
    @Published private var setByHand: [Int: String] = [:]

    private let kavitaKey = "publishers.kavita.v1"
    private let handKey = "publishers.byHand.v1"

    private init() {
        func load(_ key: String) -> [Int: String] {
            let raw = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
            return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in Int(k).map { ($0, v) } })
        }
        fromKavita = load(kavitaKey)
        setByHand = load(handKey)
    }

    private func save(_ map: [Int: String], _ key: String) {
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: map.map { (String($0.key), $0.value) }), forKey: key)
    }

    func publisher(for s: Series) -> String {
        if let hand = setByHand[s.id], !hand.isEmpty { return hand }
        if let kavita = fromKavita[s.id], !kavita.isEmpty { return kavita }
        return Self.guess(s.name) ?? Self.unknown
    }

    func isSetByHand(_ s: Series) -> Bool { setByHand[s.id] != nil }

    /// Publishers with their series, biggest first, Unknown last.
    var groups: [(name: String, series: [Series])] {
        let grouped = Dictionary(grouping: series, by: publisher(for:))
        return grouped.map { ($0.key, $0.value.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
            .sorted { a, b in
                if (a.name == Self.unknown) != (b.name == Self.unknown) { return b.name == Self.unknown }
                return a.series.count != b.series.count ? a.series.count > b.series.count : a.name < b.name
            }
    }

    func series(of publisher: String) -> [Series] {
        groups.first { $0.name == publisher }?.series ?? []
    }

    /// Names used so far, for the "set publisher" picker.
    var knownNames: [String] {
        Array(Set(series.map(publisher(for:))).subtracting([Self.unknown])).sorted()
    }

    func set(_ name: String?, for s: Series) {
        let trimmed = name?.trimmingCharacters(in: .whitespaces) ?? ""
        if trimmed.isEmpty { setByHand[s.id] = nil } else { setByHand[s.id] = trimmed }
        save(setByHand, handKey)
    }

    /// Loads the series list and reads each new series' publisher from Kavita (once; remembered after).
    func refresh(client: KavitaClient, force: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        series = await ReadingOrderStore.shared.allSeries(client: client, force: force)
        let todo = series.map(\.id).filter { force || fromKavita[$0] == nil }
        guard !todo.isEmpty else { return }
        var done = 0
        var i = 0
        while i < todo.count {
            let batch = Array(todo[i..<min(i + 6, todo.count)])
            i += batch.count
            let results = await withTaskGroup(of: (Int, String?).self) { group -> [(Int, String?)] in
                for id in batch {
                    group.addTask {
                        guard let m = try? await client.metadata(seriesId: id) else { return (id, nil) }
                        return (id, m.publishers?.first?.name ?? "")
                    }
                }
                var out: [(Int, String?)] = []
                for await r in group { out.append(r) }
                return out
            }
            for (id, name) in results { if let name { fromKavita[id] = Self.tidy(name) } }
            done += batch.count
            progress = Double(done) / Double(todo.count)
        }
        save(fromKavita, kavitaKey)
    }

    /// "Marvel Comics" and "Marvel" become one group.
    private static func tidy(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        let lower = n.lowercased()
        if lower.hasPrefix("marvel") { return "Marvel" }
        if lower == "dc" || lower.hasPrefix("dc comics") { return "DC" }
        if lower.hasPrefix("image") { return "Image" }
        if lower.hasPrefix("dark horse") { return "Dark Horse" }
        if lower.hasPrefix("idw") { return "IDW" }
        if lower.hasPrefix("boom") { return "BOOM! Studios" }
        if lower.hasPrefix("viz") { return "Viz Media" }
        return n
    }

    /// Well-known series when the comic's info has no publisher.
    static func guess(_ title: String) -> String? {
        let t = title.lowercased()
        func any(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        if any(["spawn", "invincible", "walking dead", "saga", "haunt", "savage dragon", "brit", "capes",
                "tech jacket", "wolf-man", "wolfman", "sam and twitch", "sam & twitch", "violator", "angela",
                "the scorched", "rat city", "gunslinger", "superpatriot", "guarding the globe", "noble causes",
                "firebreather", "battle pope", "outcast", "oblivion song", "monolith", "bloodletter"]) { return "Image" }
        if any(["watchmen", "batman", "superman", "wonder woman", "justice league", "detective comics", "nightwing",
                "robin", "green lantern", "flash", "aquaman", "joker", "harley quinn", "teen titans", "doomsday clock",
                "sandman", "swamp thing", "constantine", "hellblazer", "v for vendetta"]) { return "DC" }
        if any(["spider-man", "spider-men", "x-men", "daredevil", "avengers", "ultimate", "hulk", "wolverine",
                "fantastic four", "iron man", "thor", "captain america", "deadpool", "venom", "elektra", "punisher",
                "moon knight", "miles morales", "ultimatum", "cataclysm", "marvel", "guardians of the galaxy",
                "black panther", "doctor strange", "silver surfer", "new mutants"]) { return "Marvel" }
        if any(["hellboy", "b.p.r.d", "umbrella academy", "sin city", "300"]) { return "Dark Horse" }
        return nil
    }
}

/// Library tab section: one row per publisher.
struct PublishersSection: View {
    let client: KavitaClient
    @ObservedObject private var store = PublisherStore.shared

    var body: some View {
        Section {
            if store.loading && store.series.isEmpty {
                HStack(spacing: 10) { ProgressView(); Text("Sorting by publisher…").foregroundStyle(Theme.muted) }
                    .listRowBackground(Theme.card)
            }
            ForEach(store.groups, id: \.name) { group in
                NavigationLink(value: PublisherRoute(name: group.name)) {
                    HStack {
                        Label(group.name, systemImage: group.name == PublisherStore.unknown ? "questionmark.square.dashed"
                                                                                           : "building.columns")
                        Spacer()
                        Text("\(group.series.count)").font(.footnote.monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                }
                .listRowBackground(Theme.card)
            }
        } header: {
            HStack {
                Text("Publishers")
                if store.loading && !store.series.isEmpty {
                    ProgressView(value: store.progress).frame(width: 60).tint(Theme.primary)
                }
            }
        } footer: {
            if !store.series.isEmpty {
                Text("From each comic's info in Kavita, or a guess for well-known series. Long-press a series in a publisher to change it.")
            }
        }
        .task { await store.refresh(client: client) }
    }
}

/// The series from one publisher.
struct PublisherSeriesView: View {
    let route: PublisherRoute
    let client: KavitaClient
    @ObservedObject private var store = PublisherStore.shared
    @State private var editing: Series?

    var body: some View {
        ScrollView {
            CardGrid {
                ForEach(store.series(of: route.name)) { s in
                    NavigationLink(value: SeriesRoute(id: s.id, name: s.name)) {
                        SeriesCard(series: s, client: client)
                    }
                    .buttonStyle(PressableStyle())
                    .zoomSource("series-\(s.id)")
                    .contextMenu {
                        FavoriteMenuButton(seriesId: s.id, client: client)
                        Button("Set publisher…", systemImage: "building.columns") { editing = s }
                    }
                }
            }
            .padding(.vertical, 16)
        }
        .kavitaBackground()
        .navigationTitle(route.name)
        .refreshable { await store.refresh(client: client, force: true) }
        .sheet(item: $editing) { s in SetPublisherSheet(series: s) }
    }
}

struct SetPublisherSheet: View {
    let series: Series
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = PublisherStore.shared
    @State private var custom = ""

    private let common = ["Marvel", "DC", "Image", "Dark Horse", "IDW", "BOOM! Studios", "Dynamite", "Valiant",
                          "Vertigo", "Oni Press", "Viz Media", "Kodansha", "Yen Press", "Seven Seas"]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(Set(common + store.knownNames)).sorted(), id: \.self) { name in
                        Button {
                            store.set(name, for: series)
                            dismiss()
                        } label: {
                            HStack {
                                Text(name).foregroundStyle(Theme.text)
                                Spacer()
                                if store.publisher(for: series) == name {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.primary)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(Theme.card)
                Section("Other") {
                    TextField("Publisher name", text: $custom)
                    Button("Use this name") {
                        store.set(custom, for: series)
                        dismiss()
                    }
                    .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .listRowBackground(Theme.card)
                if store.isSetByHand(series) {
                    Section {
                        Button("Go back to the automatic publisher", role: .destructive) {
                            store.set(nil, for: series)
                            dismiss()
                        }
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .scrollContentBackground(.hidden)
            .kavitaBackground()
            .navigationTitle(series.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
