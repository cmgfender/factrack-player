import SwiftUI

/// One tab per movie or TV library, plus Settings.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @State private var sections: [MediaSection]?
    @State private var error: String?

    var body: some View {
        TabView {
            if let sections {
                ForEach(sections) { s in
                    NavigationStack { SectionGrid(section: s) }
                        .tabItem { Text(s.title) }
                }
            } else {
                VStack(spacing: 20) {
                    if let error { Text(error).foregroundStyle(.red) } else { ProgressView() }
                }
                .tabItem { Text("Library") }
            }
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gear") }
        }
        .task(id: app.libraryID) { await load() }
    }

    private func load() async {
        guard let library = app.library else { return }
        do {
            sections = try await library.sections()
        } catch {
            self.error = "Couldn't load libraries from \(library.name): \(error.localizedDescription)"
        }
    }
}

struct Poster: View {
    let url: URL?
    var width: CGFloat = 260
    var aspect: CGFloat = 1.5
    /// Shown instead when there is no picture (plain files have none).
    var title: String = ""

    var body: some View {
        AsyncImage(url: url) { img in
            img.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            ZStack {
                Rectangle().fill(.quaternary)
                if url == nil && !title.isEmpty {
                    Text(title).font(.headline).multilineTextAlignment(.center).padding(20)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: width, height: width * aspect)
        .clipped()
    }
}

struct SectionGrid: View {
    @Environment(AppModel.self) private var app
    let section: MediaSection
    @State private var items: [MediaItem]?

    private let columns = Array(repeating: GridItem(.fixed(260), spacing: 48), count: 6)

    var body: some View {
        ScrollView {
            if let items {
                LazyVGrid(columns: columns, spacing: 60) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            VStack(alignment: .leading, spacing: 10) {
                                Poster(url: app.library?.imageURL(item, art: false, width: 260, height: 390),
                                       title: item.title)
                                Text(item.title).font(.caption).lineLimit(1)
                            }
                            .frame(width: 260)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 60)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(section.title)
        .navigationDestination(for: MediaItem.self) { item in
            if item.type == "show" || item.type == "season" {
                ChildrenList(parent: item)
            } else {
                DetailView(item: item)
            }
        }
        .task { items = try? await app.library?.items(in: section) }
    }
}

/// Seasons of a show, or episodes of a season.
struct ChildrenList: View {
    @Environment(AppModel.self) private var app
    let parent: MediaItem
    @State private var children: [MediaItem]?

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            Poster(url: app.library?.imageURL(parent, art: false, width: 400, height: 600), width: 400,
                   title: parent.title)
            List {
                if let children {
                    ForEach(children) { c in
                        NavigationLink(value: c) {
                            HStack {
                                if c.type == "episode", let i = c.index { Text("\(i).").foregroundStyle(.secondary) }
                                Text(c.title)
                            }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .padding(60)
        .navigationTitle(parent.title)
        .task { children = try? await app.library?.children(of: parent) }
    }
}
