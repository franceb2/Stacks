import SwiftUI

/// Kavita's dashboard: On Deck, Recently Updated Series and Newly Added Series.
struct HomeView: View {
    let client: KavitaClient
    let openDownloads: () -> Void

    @EnvironmentObject private var downloads: Downloads
    @State private var onDeck: [Series] = []
    @ObservedObject private var favorites = Favorites.shared

    private var favoriteSeries: [Series] { favorites.ordered(onDeck: onDeck) }
    @State private var reordering = false
    @State private var updated: [GroupedSeries] = []
    @State private var offline = false
    @ObservedObject private var connection = ConnectionStatus.shared
    @State private var error: String?
    @State private var loaded = false
    @State private var heroChapter: Chapter?
    @State private var reader: ReaderLaunch?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if offline || connection.offline {
                    OfflineBanner(problem: connection.problem, hasDownloads: !downloads.items.isEmpty,
                                  openDownloads: openDownloads)
                        .padding(.horizontal, 16)
                }

                if let hero = onDeck.first {
                    heroCard(hero)
                }

                if !favoriteSeries.isEmpty {
                    carousel("Favorites") {
                        ForEach(favoriteSeries) { series in
                            NavigationLink(value: SeriesRoute(id: series.id, name: series.name)) {
                                SeriesCard(series: series, client: client, showProgress: true).frame(width: 118)
                            }
                            .buttonStyle(PressableStyle())
                            .zoomSource("series-\(series.id)")
                            .contextMenu {
                                FavoriteMenuButton(seriesId: series.id, client: client)
                                if favoriteSeries.count > 1 {
                                    Button("Reorder Favorites…", systemImage: "arrow.up.arrow.down") { reordering = true }
                                }
                            }
                        }
                    }
                } else if loaded && favorites.loaded {
                    HStack(spacing: 10) {
                        Image(systemName: "star").foregroundStyle(Theme.primary)
                        Text("Star a series to add it to your Favorites here.")
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 16)
                }

                if !updated.isEmpty {
                    carousel("Recently Updated Series") {
                        ForEach(updated) { item in
                            NavigationLink(value: SeriesRoute(id: item.seriesId, name: item.seriesName)) {
                                KavitaCard(title: item.seriesName,
                                           coverURL: client.seriesCoverURL(item.seriesId),
                                           badge: item.count > 1 ? "\(item.count)" : nil)
                                    .frame(width: 118)
                            }
                            .buttonStyle(PressableStyle())
                            .zoomSource("series-\(item.seriesId)")
                        }
                    }
                }

                if loaded && !offline && onDeck.isEmpty && updated.isEmpty {
                    VStack(spacing: 8) {
                        Text("Nothing here yet").font(.headline).foregroundStyle(Theme.text)
                        Text(error ?? "Add a library in Kavita on your PC, then pull down to refresh.")
                            .font(.subheadline).foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                    .padding(.horizontal, 30)
                }
            }
            .padding(.vertical, 16)
        }
        .kavitaBackground()
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: SearchRoute()) {
                    Image(systemName: "magnifyingglass")
                }
            }
        }
        .refreshable { await load() }
        .sheet(isPresented: $reordering) { ReorderFavoritesSheet(onDeck: onDeck) }
        .task { if !loaded { await load() } }
        .fullScreenCover(item: $reader, onDismiss: {
            Task { await load() }
        }) { launch in
            ReaderView(client: client, startChapterId: launch.chapterId, readingListId: launch.readingListId,
                       startPage: launch.page)
        }
        .onReceive(NotificationCenter.default.publisher(for: .readingProgressChanged)) { _ in
            Task { await load() }
        }
    }

    /// The big "pick up where you left off" card at the top, Kavita-cinematic.
    private func heroCard(_ series: Series) -> some View {
        ZStack(alignment: .bottomLeading) {
            Backdrop(url: client.seriesCoverURL(series.id))
            LinearGradient(colors: [.clear, Color.black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            HStack(alignment: .bottom, spacing: 14) {
                NavigationLink(value: SeriesRoute(id: series.id, name: series.name)) {
                    CoverImage(url: client.seriesCoverURL(series.id))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .frame(width: 104)
                        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
                }
                .buttonStyle(PressableStyle())
                .zoomSource("series-\(series.id)")

                VStack(alignment: .leading, spacing: 6) {
                    Text("CONTINUE READING")
                        .font(.caption2.weight(.bold)).kerning(1.2)
                        .foregroundStyle(Theme.primary)
                    Text(series.name)
                        .font(.title3.bold()).foregroundStyle(Theme.text).lineLimit(2)
                    if let heroChapter {
                        Text(heroChapter.isStarted
                             ? "\(heroChapter.displayName) · page \(heroChapter.pagesRead + 1) of \(heroChapter.pages)"
                             : heroChapter.displayName)
                            .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    // Follows the book you're in (page 413 of 826 = halfway), not the whole series.
                    ProgressView(value: heroChapter.map { $0.pages > 0 ? min(1, Double($0.pagesRead + 1) / Double($0.pages)) : 0 }
                                 ?? series.progress)
                        .tint(Theme.primary)
                    Button {
                        if let heroChapter { reader = ReaderLaunch(chapterId: heroChapter.id) }
                    } label: {
                        Label("Continue", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(heroChapter == nil)
                }
            }
            .padding(16)
        }
        .frame(height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.08)))
        .padding(.horizontal, 16)
    }

    private func carousel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14, content: content)
                    .padding(.horizontal, 16)
            }
        }
    }

    private func load() async {
        async let deck = client.onDeck()
        async let upd = client.recentlyUpdated()
        do {
            onDeck = try await deck
            offline = false
            error = nil
        } catch {
            if KavitaClient.isOffline(error) { offline = true } else { self.error = error.localizedDescription }
        }
        updated = (try? await upd) ?? updated
        if let hero = onDeck.first {
            heroChapter = try? await client.continuePoint(seriesId: hero.id)
        } else {
            heroChapter = nil
        }
        await favorites.refresh(client: client)
        loaded = true
        if !offline { await downloads.flush(client: client) }
    }
}

struct OfflineBanner: View {
    var problem: ServerProblem? = nil
    let hasDownloads: Bool
    let openDownloads: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.slash").font(.title3).foregroundStyle(Theme.primary)
            VStack(alignment: .leading, spacing: 6) {
                Text(problem?.title ?? "Offline").font(.subheadline.bold()).foregroundStyle(Theme.text)
                Text(problem?.detail ?? "Check that your PC and Kavita are on.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                Text(hasDownloads
                     ? "Showing your saved library. Downloads open, and anything you read syncs when you're back."
                     : "Showing your saved library. Only downloaded items open.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                if hasDownloads {
                    Button("Open downloads", action: openDownloads)
                        .buttonStyle(PrimaryButtonStyle())
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
    }
}
