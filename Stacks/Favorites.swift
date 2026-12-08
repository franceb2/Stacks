import SwiftUI

/// Your favorite series, kept as a "Favorites" collection in Kavita so it matches Kavita's website.
/// The star on a series page adds or removes it; Home shows them in a row.
@MainActor
final class Favorites: ObservableObject {
    static let shared = Favorites()
    static let title = "Favorites"

    @Published private(set) var series: [Series] = []
    @Published private(set) var ids: Set<Int> = []
    @Published private(set) var collection: KavitaCollection?
    @Published private(set) var loaded = false

    /// The order you dragged them into (saved on this phone), or nil for automatic.
    @Published private(set) var manualOrder: [Int]? = UserDefaults.standard.array(forKey: "favoritesOrder") as? [Int]

    func contains(_ seriesId: Int) -> Bool { ids.contains(seriesId) }

    /// Your order if you set one (new favorites go at the end), else the ones you're partway through
    /// first (most recent first, from On Deck), then the rest.
    func ordered(onDeck: [Series]) -> [Series] {
        if let manualOrder {
            let rank = Dictionary(manualOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            return series.enumerated().sorted { a, b in
                (rank[a.element.id] ?? Int.max, a.offset) < (rank[b.element.id] ?? Int.max, b.offset)
            }.map(\.element)
        }
        let deck = Dictionary(onDeck.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        return series.enumerated().sorted { a, b in
            (deck[a.element.id] ?? Int.max, a.offset) < (deck[b.element.id] ?? Int.max, b.offset)
        }.map(\.element)
    }

    func setOrder(_ ids: [Int]?) {
        manualOrder = ids
        if let ids { UserDefaults.standard.set(ids, forKey: "favoritesOrder") }
        else { UserDefaults.standard.removeObject(forKey: "favoritesOrder") }
    }

    func refresh(client: KavitaClient) async {
        guard let all = try? await client.collections() else { return }
        collection = all.first { $0.title.caseInsensitiveCompare(Self.title) == .orderedSame }
        guard let collection else {
            series = []
            ids = []
            loaded = true
            return
        }
        var list: [Series] = []
        var page = 1
        while page < 50, let batch = try? await client.seriesInCollection(collection.id, page: page) {
            list.append(contentsOf: batch)
            if batch.count < 60 { break }
            page += 1
        }
        series = list
        ids = Set(list.map(\.id))
        loaded = true
    }

    /// Adds or removes a series. Updates right away, then confirms with Kavita.
    func toggle(seriesId: Int, client: KavitaClient) async throws {
        if ids.contains(seriesId) {
            ids.remove(seriesId)
            series.removeAll { $0.id == seriesId }
            if let collection { try await client.removeFromCollection(collection, seriesIds: [seriesId]) }
        } else {
            ids.insert(seriesId)
            // Id 0 makes Kavita create the "Favorites" collection the first time.
            try await client.addToCollection(seriesId: seriesId, collectionId: collection?.id ?? 0, title: Self.title)
        }
        await refresh(client: client)
    }
}

/// "Add to Favorites" / "Remove from Favorites" for a long-press menu.
struct FavoriteMenuButton: View {
    let seriesId: Int
    let client: KavitaClient
    @ObservedObject private var favorites = Favorites.shared

    var body: some View {
        let on = favorites.contains(seriesId)
        Button(on ? "Remove from Favorites" : "Add to Favorites", systemImage: on ? "star.slash" : "star") {
            Task { try? await favorites.toggle(seriesId: seriesId, client: client) }
        }
    }
}

/// Drag your favorites into the order you want on Home.
struct ReorderFavoritesSheet: View {
    let onDeck: [Series]
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var favorites = Favorites.shared
    @State private var items: [Series] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items) { s in
                        Text(s.name).foregroundStyle(Theme.text).listRowBackground(Theme.card)
                    }
                    .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text("Drag to set the order on Home. New favorites go at the end.")
                }
                if favorites.manualOrder != nil {
                    Section {
                        Button("Go back to automatic order") {
                            favorites.setOrder(nil)
                            dismiss()
                        }
                    } footer: {
                        Text("Automatic puts the series you're partway through first.")
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .kavitaBackground()
            .navigationTitle("Order Favorites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        favorites.setOrder(items.map(\.id))
                        dismiss()
                    }
                }
            }
            .onAppear { items = favorites.ordered(onDeck: onDeck) }
        }
    }
}
