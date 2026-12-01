import SwiftUI

/// One tab per movie or TV library, plus Settings.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @State private var sections: [PlexDirectory]?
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
        .task(id: app.server) { await load() }
    }

    private func load() async {
        guard let server = app.server else { return }
        do {
            sections = try await server.sections()
        } catch {
            self.error = "Couldn't load libraries from \(server.name): \(error.localizedDescription)"
        }
    }
}

struct Poster: View {
    let url: URL?
    var width: CGFloat = 260
    var aspect: CGFloat = 1.5

    var body: some View {
        AsyncImage(url: url) { img in
            img.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Rectangle().fill(.quaternary)
        }
        .frame(width: width, height: width * aspect)
        .clipped()
    }
}

struct SectionGrid: View {
    @Environment(AppModel.self) private var app
    let section: PlexDirectory
    @State private var items: [PlexItem]?

    private let columns = Array(repeating: GridItem(.fixed(260), spacing: 48), count: 6)

    var body: some View {
        ScrollView {
            if let items {
                LazyVGrid(columns: columns, spacing: 60) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            VStack(alignment: .leading, spacing: 10) {
                                Poster(url: app.server?.imageURL(item.thumb, width: 260, height: 390))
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
        .navigationDestination(for: PlexItem.self) { item in
            if item.type == "show" || item.type == "season" {
                ChildrenList(parent: item)
            } else {
                DetailView(item: item)
            }
        }
        .task { items = try? await app.server?.items(section: section.key) }
    }
}

/// Seasons of a show, or episodes of a season.
struct ChildrenList: View {
    @Environment(AppModel.self) private var app
    let parent: PlexItem
    @State private var children: [PlexItem]?

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            Poster(url: app.server?.imageURL(parent.thumb, width: 400, height: 600), width: 400)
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
        .task { children = try? await app.server?.children(of: parent.ratingKey) }
    }
}
