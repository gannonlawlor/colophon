import LibraryStore
import SwiftUI

/// Stable, `Equatable` handle for starting bulk selection on a book list or grid without
/// rewriting `EnvironmentValues` with a fresh closure on every render.
struct SelectionStarter: Equatable {
    private let selection: BookSelection

    init(_ selection: BookSelection) {
        self.selection = selection
    }

    @MainActor
    func callAsFunction(_ id: Int) {
        selection.begin(with: id)
    }

    static func == (lhs: SelectionStarter, rhs: SelectionStarter) -> Bool {
        lhs.selection === rhs.selection
    }
}

extension EnvironmentValues {
    /// The regular shelf a book list shows, so its rows offer "Remove from this shelf".
    @Entry var shelfContext: ShelfSummary?
    /// Starts selection mode on the list showing the row (`nil` where lists cannot select).
    @Entry var startSelection: SelectionStarter?
}

extension View {
    /// Actions for a book in a list row: swipe actions (read on the leading side, archive on
    /// the trailing side), the context menu and accessibility actions: read/unread, archive,
    /// shelves, Send To, and remove from the shelf being shown.
    func bookRowActions(_ item: BookListItem?) -> some View {
        modifier(BookRowActionsModifier(item: item))
    }

    /// The same actions for a grid cell, in the context menu only: there a sideways swipe
    /// moves between tabs (and SwiftUI shows swipe actions only in a `List`).
    func bookCellActions(_ item: BookListItem?) -> some View {
        modifier(BookCellActionsModifier(item: item))
    }
}

/// A list row: swipe actions, the context menu and accessibility actions, in one view
/// structure whatever the state (loaded or not, server available or not); only the modifiers'
/// contents change.
///
/// Keep it that way. A `List` can count a `ForEach`'s rows without building them only when
/// each element has a fixed structure; a branch here (it had three: not loaded, writes blocked,
/// writable) made the list build every row of the library whenever it was invalidated, a stall
/// of seconds at 20,000 books (docs/PERFORMANCE.md, "List layout stalls").
private struct BookRowActionsModifier: ViewModifier {
    let item: BookListItem?
    @Environment(AppModel.self) private var app
    @Environment(\.shelfContext) private var shelf
    @Environment(\.startSelection) private var startSelection

    func body(content: Content) -> some View {
        let actions = app.actions
        let blocked = app.writeBlockReason
        // Writes need the server: without it, no swipe or accessibility actions, and the
        // context menu says why.
        let writable = blocked == nil ? actions : nil
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if let item, let writable {
                    Button {
                        writable.setRead(!item.isRead, bookID: item.id, title: item.title)
                    } label: {
                        Label(item.isRead ? "Unread" : "Read", systemImage: item.isRead ? "circle" : "checkmark.circle")
                    }
                    .tint(.green)
                    .accessibilityIdentifier("row.toggleRead")
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if let item, let writable {
                    if let shelf, app.mayModify(shelf) {
                        // Red, but not `role: .destructive`: with that role the list deletes the
                        // row itself as the button is tapped, while the shelf's ids (updated
                        // asynchronously) still hold the book, and the collection view aborts
                        // ("invalid number of items in section: 4 before, 4 after, 1 deleted";
                        // reproduced by IPadTourTests). The row goes when the ids change, like
                        // any other change to the shelf.
                        Button {
                            writable.remove(bookID: item.id, title: item.title, from: shelf)
                        } label: {
                            Label("Remove", systemImage: "minus.circle")
                        }
                        .tint(.red)
                        .accessibilityIdentifier("row.removeFromShelf")
                    }
                    Button {
                        writable.setArchived(!item.isArchived, bookID: item.id, title: item.title)
                    } label: {
                        Label(item.isArchived ? "Unarchive" : "Archive", systemImage: item.isArchived ? "tray.and.arrow.up" : "archivebox")
                    }
                    .tint(.orange)
                    .accessibilityIdentifier("row.toggleArchived")
                }
            }
            .contextMenu {
                if let item, let actions {
                    BookActionsMenu(item: item, actions: actions, blocked: blocked, shelf: shelf, startSelection: startSelection)
                }
            }
            .accessibilityActions {
                if let item, let writable {
                    let favorited = writable.isFavorite(item.id)
                    Button(favorited ? "Remove from Favorites" : "Favorite") {
                        writable.setFavorite(!favorited, bookID: item.id, title: item.title)
                    }
                    Button(item.isRead ? "Mark as Unread" : "Mark as Read") {
                        writable.setRead(!item.isRead, bookID: item.id, title: item.title)
                    }
                    Button(item.isArchived ? "Unarchive" : "Archive") {
                        writable.setArchived(!item.isArchived, bookID: item.id, title: item.title)
                    }
                }
            }
    }
}

/// A grid cell: no swipe actions, and one view structure whatever the state (the modifiers
/// are always attached; only their contents change). Branching here would replace the cell's
/// view when its row loads, and a scroll starting at that moment could land as a tap and open
/// the book (see `bookDrag`; seen again in `LargeLibraryScrollTests` on 2026-12-10).
private struct BookCellActionsModifier: ViewModifier {
    let item: BookListItem?
    @Environment(AppModel.self) private var app
    @Environment(\.shelfContext) private var shelf
    @Environment(\.startSelection) private var startSelection

    func body(content: Content) -> some View {
        let actions = app.actions
        let blocked = app.writeBlockReason
        content
            .contextMenu {
                if let item, let actions {
                    BookActionsMenu(item: item, actions: actions, blocked: blocked, shelf: shelf, startSelection: startSelection)
                }
            }
            .accessibilityActions {
                if blocked == nil, let item, let actions {
                    let favorited = actions.isFavorite(item.id)
                    Button(favorited ? "Remove from Favorites" : "Favorite") {
                        actions.setFavorite(!favorited, bookID: item.id, title: item.title)
                    }
                    Button(item.isRead ? "Mark as Unread" : "Mark as Read") {
                        actions.setRead(!item.isRead, bookID: item.id, title: item.title)
                    }
                    Button(item.isArchived ? "Unarchive" : "Archive") {
                        actions.setArchived(!item.isArchived, bookID: item.id, title: item.title)
                    }
                }
            }
    }
}

/// The context menu of a book in a list or grid. `blocked` is why writes are unavailable
/// (then only Select and the reason are shown).
private struct BookActionsMenu: View {
    let item: BookListItem
    let actions: LibraryActions
    let blocked: String?
    let shelf: ShelfSummary?
    let startSelection: SelectionStarter?
    @Environment(AppModel.self) private var app

    var body: some View {
        if let startSelection {
            Button {
                startSelection(item.id)
            } label: {
                Label("Select", systemImage: "checkmark.circle")
            }
            .accessibilityIdentifier("row.select")
        }
        if let blocked {
            Text(blocked)
        } else {
            let favorited = actions.isFavorite(item.id)
            Button {
                actions.setFavorite(!favorited, bookID: item.id, title: item.title)
            } label: {
                Label(favorited ? "Remove from Favorites" : "Favorite", systemImage: favorited ? "heart.slash" : "heart")
            }
            .accessibilityIdentifier("row.toggleFavorite")
            Button {
                actions.setRead(!item.isRead, bookID: item.id, title: item.title)
            } label: {
                Label(item.isRead ? "Mark as Unread" : "Mark as Read", systemImage: item.isRead ? "circle" : "checkmark.circle")
            }
            Button {
                actions.setArchived(!item.isArchived, bookID: item.id, title: item.title)
            } label: {
                Label(item.isArchived ? "Unarchive" : "Archive", systemImage: item.isArchived ? "tray.and.arrow.up" : "archivebox")
            }
            Button {
                actions.shelfPickerBookID = item.id
            } label: {
                Label("Shelves…", systemImage: "square.stack")
            }
            Button {
                actions.sendBookID = item.id
            } label: {
                Label("Send To…", systemImage: "paperplane")
            }
            .accessibilityIdentifier("row.sendTo")
            if let shelf, app.mayModify(shelf) {
                Button(role: .destructive) {
                    actions.remove(bookID: item.id, title: item.title, from: shelf)
                } label: {
                    Label("Remove from \(shelf.name)", systemImage: "minus.circle")
                }
            }
        }
    }
}

/// The toast at the bottom of the main screen.
struct ToastView: View {
    let toast: Toast
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? .orange : .green)
                .accessibilityHidden(true)
            Text(toast.message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("toast.message")
            if toast.canUndo {
                Button("Undo", action: onUndo)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("toast.undo")
            } else {
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.semibold))
                }
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("toast.dismiss")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toast")
    }
}

extension View {
    /// The app-wide toast and shelf picker (attach once at the root of the signed-in UI).
    func libraryActionPresentation(_ actions: LibraryActions?) -> some View {
        modifier(LibraryActionPresentation(actions: actions))
    }
}

private struct LibraryActionPresentation: ViewModifier {
    let actions: LibraryActions?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let actions, let toast = actions.toast {
                    ToastView(toast: toast, onUndo: { actions.performUndo() }, onDismiss: { actions.dismissToast() })
                        .padding(.bottom, 60)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .id(toast.id)
                        .onAppear {
                            UIAccessibility.post(notification: .announcement, argument: toast.message)
                        }
                }
            }
            .animation(.snappy, value: actions?.toast)
            .sheet(item: Binding(
                get: { actions?.shelfPickerBookID.map(ShelfPickerTarget.init) },
                set: { actions?.shelfPickerBookID = $0?.id }
            )) { target in
                ShelfPickerSheet(bookID: target.id)
                    // The sheet covers the main toast, so failures (a shelf the account may not
                    // change, a lost connection) are repeated inside it.
                    .overlay(alignment: .bottom) {
                        if let actions, let toast = actions.toast, toast.isError {
                            ToastView(toast: toast, onUndo: { actions.performUndo() }, onDismiss: { actions.dismissToast() })
                                .padding(.bottom, 80)
                                .id(toast.id)
                        }
                    }
            }
            .sheet(item: Binding(
                get: { actions?.sendBookID.map(ShelfPickerTarget.init) },
                set: { actions?.sendBookID = $0?.id }
            )) { target in
                SendToSheet(bookIDs: [target.id])
                    .presentationDetents([.medium, .large])
            }
    }
}

struct ShelfPickerTarget: Identifiable {
    let id: Int
}
