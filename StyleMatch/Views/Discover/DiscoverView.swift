import SwiftUI

/// Onglet principal : la pile de vêtements à swiper.
struct DiscoverView: View {
    @Environment(AppStore.self) private var store
    @State private var showFilters = false

    var body: some View {
        VStack(spacing: 0) {
            header

            if store.deck.isEmpty {
                if store.isLoadingDeck {
                    // Carte fantôme à la place d'un écran de chargement (SM-013).
                    SkeletonCard()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .transition(.opacity)
                } else {
                    emptyState
                }
            } else {
                SwipeDeckView()
            }
        }
        .background(Color(.systemGroupedBackground))
        .animation(.easeInOut(duration: 0.25), value: store.isLoadingDeck)
        .sheet(isPresented: $showFilters) {
            FiltersView()
        }
    }

    // MARK: - En-tête

    private var header: some View {
        HStack {
            Button {
                Task { await store.reviewPassed() }
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .topTrailing) { CountBadge(count: store.passedCount) }
            }
            .disabled(store.passedCount == 0)
            .accessibilityLabel("Revoir les vêtements passés")

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(Theme.brandGradient)
                Text("StyleMatch")
                    .font(.title2.weight(.heavy))
            }

            Spacer()

            Button {
                showFilters = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .topTrailing) { CountBadge(count: store.filters.activeCount) }
            }
            .accessibilityLabel(store.filters.activeCount > 0 ? "Filtres, \(store.filters.activeCount) actifs" : "Filtres")
        }
        .tint(.primary)
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    // MARK: - Pile vide

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Plus rien à swiper", systemImage: "hanger")
        } description: {
            Text("Tu as vu toutes les pièces qui correspondent à tes filtres. De nouvelles pièces uniques arrivent chaque jour !")
        } actions: {
            if store.passedCount > 0 {
                Button {
                    Task { await store.reviewPassed() }
                } label: {
                    Label("Revoir les vêtements passés (\(store.passedCount))", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            }
            Button("Modifier les filtres") { showFilters = true }
                .buttonStyle(.bordered)
        }
    }
}

/// Carte « fantôme » animée affichée pendant le chargement de la pile.
struct SkeletonCard: View {
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 26, style: .continuous)
            .fill(Color(.secondarySystemBackground))
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 10) {
                    Capsule().fill(Color(.tertiarySystemFill)).frame(width: 190, height: 22)
                    Capsule().fill(Color(.tertiarySystemFill)).frame(width: 130, height: 14)
                    HStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { _ in
                            Capsule().fill(Color(.tertiarySystemFill)).frame(width: 60, height: 24)
                        }
                    }
                }
                .padding(22)
            }
            .overlay {
                Image(systemName: "hanger")
                    .font(.system(size: 56, weight: .bold))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
            .opacity(pulse ? 0.55 : 1)
            .toonCard(cornerRadius: 26, shadowOffset: 7)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
            }
            .accessibilityLabel("Chargement des pièces")
    }
}
