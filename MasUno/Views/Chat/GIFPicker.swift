import SwiftUI

/// Find a GIF to send (1.2): GIPHY's trending ones, or a search, in two columns. Tapping one sends it.
struct GIFPicker: View {
    @Environment(\.gifLibrary) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    var onPick: (ChatGIF) -> Void

    @State private var query = ""
    @State private var gifs: [ChatGIF] = []
    @State private var error: DomainError?
    @State private var isLoading = true
    /// The last page came back empty or repeated what's here.
    @State private var hasAll = false
    @State private var attempt = 0

    private struct Search: Hashable {
        let query: String
        let attempt: Int
    }

    private var search: Search {
        Search(query: query.trimmingCharacters(in: .whitespacesAndNewlines), attempt: attempt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // GIPHY's terms ask for this wherever people search it.
            SheetHeader(title: Text("Send a GIF"), subtitle: Text(verbatim: "Powered by GIPHY")) { dismiss() }
            field
            ScrollView {
                results.padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 22)
        .sheetChrome(detents: [.medium, .large])
        .task(id: search) { await load() }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField("Search GIFs", text: $query)
                .font(.rounded(.body))
                .foregroundStyle(Theme.ink)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityIdentifier("gif-search")
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Theme.muted)
                    .frame(minWidth: 32, minHeight: 44)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(Theme.card, in: .capsule)
        .overlay(Capsule().strokeBorder(Theme.hairline))
    }

    @ViewBuilder
    private var results: some View {
        if let error, gifs.isEmpty {
            RetryCard(message: error == .offline ? "You're offline. Try again when you're connected." : "Couldn't load GIFs.") {
                attempt += 1
            }
        } else if gifs.isEmpty, isLoading {
            ProgressView()
                .accessibilityLabel(Text("Loading GIFs"))
                .frame(maxWidth: .infinity, minHeight: 160)
        } else if gifs.isEmpty {
            Text("No GIFs for “\(search.query)”")
                .font(.rounded(.callout))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 160)
        } else {
            HStack(alignment: .top, spacing: 8) {
                ForEach(Self.columns(gifs, count: typeSize.isAccessibilitySize ? 1 : 2), id: \.first?.id) { column in
                    LazyVStack(spacing: 8) {
                        ForEach(column) { tile($0) }
                    }
                }
            }
        }
    }

    private func tile(_ gif: ChatGIF) -> some View {
        Button {
            onPick(gif)
            dismiss()
        } label: {
            AnimatedGIF(id: gif.id)
                .aspectRatio(CGFloat(gif.width) / CGFloat(gif.height), contentMode: .fit)
                .clipShape(.rect(cornerRadius: 14))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: gif.title.isEmpty ? "GIF" : gif.title))
        .accessibilityHint(Text("Sends this GIF"))
        .accessibilityIdentifier("gif-\(gif.id)")
        .onAppear {
            if gif.id == gifs.last?.id { Task { await loadMore() } }
        }
    }

    /// Each GIF goes in the column that's shortest so far.
    static func columns(_ gifs: [ChatGIF], count: Int) -> [[ChatGIF]] {
        var columns = Array(repeating: [ChatGIF](), count: count)
        var heights = Array(repeating: 0.0, count: count)
        for gif in gifs {
            let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            columns[column].append(gif)
            heights[column] += Double(gif.height) / Double(gif.width)
        }
        return columns.filter { !$0.isEmpty }
    }

    private func load() async {
        guard let library else { return }
        let wanted = search
        isLoading = true
        error = nil
        // Wait out typing, except for the trending GIFs the sheet opens with.
        if !wanted.query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        }
        do {
            let found = try await library.search(wanted.query, offset: 0)
            guard !Task.isCancelled, wanted == search else { return }
            gifs = found
            hasAll = found.isEmpty
            if !wanted.query.isEmpty { Announce.post(String.app("\(found.count) GIFs")) }
        } catch {
            guard !Task.isCancelled, wanted == search, !OperationCancellation.isCancellation(error) else { return }
            gifs = []
            self.error = error as? DomainError ?? .unknown("gifs")
        }
        isLoading = false
    }

    private func loadMore() async {
        guard let library, !isLoading, !hasAll else { return }
        let wanted = search
        isLoading = true
        defer { if wanted == search { isLoading = false } }
        guard let more = try? await library.search(wanted.query, offset: gifs.count), wanted == search else { return }
        let known = Set(gifs.map(\.id))
        let fresh = more.filter { !known.contains($0.id) }
        hasAll = fresh.isEmpty
        gifs += fresh
    }
}
