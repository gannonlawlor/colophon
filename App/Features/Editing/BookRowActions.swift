import LibraryStore
import SwiftUI

extension EnvironmentValues {
    /// The regular shelf a book list shows, so its rows offer "Remove from this shelf".
    @Entry var shelfContext: ShelfSummary?
    /// Starts selection mode on the list showing the row (`nil` where lists cannot select).
    @Entry var startSelection: ((Int) -> Void)?
}

extension View {
    /// Actions for a book in a list or grid: read/unread, archive, shelves, Send To, and remove
    /// from the shelf being shown. List rows get swipe actions (read on the leading side,
    /// archive on the trailing side) and a context menu. Grid cells pass `swipes: false` and
    /// get the context menu only: there a sideways swipe moves between tabs.
    @ViewBuilder
    func bookRowActions(_ item: BookListItem?, swipes: Bool = true) -> some View {
        if swipes {
            modifier(BookRowActionsModifier(item: item))
        } else {
            modifier(BookCellActionsModifier(item: item))
        }
    }
}

/// A list row. The branches differ in structure, which a `List` copes with; do not flatten
/// them into one chain with conditional swipe-action contents: with that, removing a book
/// from a shelf by its swipe action made the list's collection view abort ("invalid number
/// of items in section", found by `IPadTourTests`).
private struct BookRowActionsModifier: ViewModifier {
    let item: BookListItem?
    @Environment(AppModel.self) private var app
    @Environment(\.shelfContext) private var shelf
    @Environment(\.startSelection) private var startSelection

    func body(content: Content) -> some View {
        if let item, let actions = app.actions, let reason = app.writeBlockReason {
            // Server unavailable: no write actions; say why in the context menu.
            content
                .contextMenu { BookActionsMenu(item: item, actions: actions, blocked: reason, shelf: shelf, startSelection: startSelection) }
        } else if let item, let actions = app.actions {
            content
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        actions.setRead(!item.isRead, bookID: item.id, title: item.title)
                    } label: {
                        Label(item.isRead ? "Unread" : "Read", systemImage: item.isRead ? "circle" : "checkmark.circle")
                    }
                    .tint(.green)
                    .accessibilityIdentifier("row.toggleRead")
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if let shelf, app.mayModify(shelf) {
                        Button(role: .destructive) {
                            actions.remove(bookID: item.id, title: item.title, from: shelf)
                        } label: {
                            Label("Remove", systemImage: "minus.circle")
                        }
                        .accessibilityIdentifier("row.removeFromShelf")
                    }
                    Button {
                        actions.setArchived(!item.isArchived, bookID: item.id, title: item.title)
                    } label: {
                        Label(item.isArchived ? "Unarchive" : "Archive", systemImage: item.isArchived ? "tray.and.arrow.up" : "archivebox")
                    }
                    .tint(.orange)
                    .accessibilityIdentifier("row.toggleArchived")
                }
                .contextMenu { BookActionsMenu(item: item, actions: actions, blocked: nil, shelf: shelf, startSelection: startSelection) }
                .accessibilityAction(named: item.isRead ? "Mark as Unread" : "Mark as Read") {
                    actions.setRead(!item.isRead, bookID: item.id, title: item.title)
                }
                .accessibilityAction(named: item.isArchived ? "Unarchive" : "Archive") {
                    actions.setArchived(!item.isArchived, bookID: item.id, title: item.title)
                }
        } else {
            content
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
    let startSelection: ((Int) -> Void)?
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
