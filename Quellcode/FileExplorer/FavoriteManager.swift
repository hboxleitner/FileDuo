import SwiftUI

struct FavoriteMetadata: Codable, Equatable {
    var title = ""
    var group = ""
}

@MainActor struct FavoriteManager: View {
    @ObservedObject var store: ExplorerStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Favoriten verwalten")).font(.title2.bold())
            Text(L("Namen, Gruppen und Reihenfolge ändern. Dateien werden nicht verändert.")).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(store.favorites, id: \.self) { path in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            HStack {
                                TextField("Name", text: Binding(get: { store.favoriteMetadata[path]?.title ?? "" }, set: { store.editFavorite(path, title: $0, group: nil) }))
                                TextField(L("Gruppe"), text: Binding(get: { store.favoriteMetadata[path]?.group ?? "" }, set: { store.editFavorite(path, title: nil, group: $0) }))
                                Button { store.moveFavorite(path, offset: -1) } label: { Image(systemName: "chevron.up") }
                                Button { store.moveFavorite(path, offset: 1) } label: { Image(systemName: "chevron.down") }
                                Button { store.favorite(path) } label: { Image(systemName: "trash").foregroundStyle(Color.red) }.help(L("Nur Favorit entfernen"))
                            }
                        }.padding(8).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }.frame(minHeight: 180, maxHeight: 380)
            HStack { Spacer(); Button(L("Fertig")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(20).frame(minWidth: 520)
    }
}
