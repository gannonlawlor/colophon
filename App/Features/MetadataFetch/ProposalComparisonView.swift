import CWAClient
import LibraryStore
import LibrarySync
import SwiftUI

/// The book now against one provider result, field by field. Every changed field is a card with
/// its switch on the right edge (the whole card toggles it); identical fields sit collapsed under
/// "No Change". The two apply actions live in a bottom bar within thumb reach.
struct ProposalComparisonView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State var model: ProposalComparisonModel
    let context: MetadataFetchContext
    let onFinished: () -> Void
    @State private var showIdentical = false

    var body: some View {
        content
            .navigationTitle(model.proposal.record.providerName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.loadState == .loaded, model.applyState == .idle, let comparison = model.comparison,
                   !comparison.changedRows.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Choose All Available") { model.comparison?.setAll(true) }
                            Button("Choose None") { model.comparison?.setAll(false) }
                        } label: {
                            Label("Choose", systemImage: "checklist")
                        }
                        .accessibilityIdentifier("compare.chooseMenu")
                    }
                }
            }
            .task { if model.comparison == nil { await model.load() } }
            .interactiveDismissDisabled(model.applyState == .saving)
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading:
            ProgressView("Loading the book from the server…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Can’t Compare", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
        case .loaded:
            if let comparison = model.comparison {
                loaded(comparison)
            }
        }
    }

    private func loaded(_ comparison: ProposalComparison) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                header
                if comparison.changedRows.isEmpty {
                    ContentUnavailableView("Nothing New", systemImage: "checkmark.circle",
                                           description: Text("This result says the same as the book."))
                        .accessibilityIdentifier("compare.nothingNew")
                }
                ForEach(comparison.changedRows) { row in
                    FieldCard(row: row, model: model, locked: model.applyState != .idle)
                }
                if !comparison.identicalRows.isEmpty {
                    DisclosureGroup(isExpanded: $showIdentical) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(comparison.identicalRows) { row in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.field.title).font(.caption).foregroundStyle(.secondary)
                                    Text(row.current.isEmpty ? "—" : row.current).font(.subheadline).lineLimit(3)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Text("No Change (\(comparison.identicalRows.count))")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
                    .accessibilityIdentifier("compare.noChange")
                }
                if !model.unexpectedChanges.isEmpty {
                    unexpectedSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.proposal.title).font(.title3.weight(.semibold))
            if !model.proposal.authors.isEmpty {
                Text(model.proposal.authors.joined(separator: ", ")).foregroundStyle(.secondary)
            }
            Text("Choose what to take from \(model.proposal.record.providerName). Empty fields are chosen for you; fields that already have a value are left alone unless you switch them on.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
        .padding(.top, 8)
    }

    private var unexpectedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("The server also changed", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            ForEach(Array(model.unexpectedChanges.enumerated()), id: \.offset) { _, change in
                Text(change.description).font(.footnote)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 14))
        .accessibilityIdentifier("compare.unexpected")
    }

    // MARK: - Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 8) {
            switch model.applyState {
            case .idle:
                Text(model.selectionCount == 0 ? "Nothing chosen" : model.selectionCount == 1 ? "1 change chosen" : "\(model.selectionCount) changes chosen")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("compare.count")
                // Side by side, or stacked at accessibility text sizes so neither label wraps word by word.
                let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    Button {
                        review()
                    } label: {
                        Text("Apply and Review").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("compare.applyReview")
                    Button {
                        save()
                    } label: {
                        Text("Apply and Save").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("compare.applySave")
                }
                .controlSize(.large)
                .disabled(!model.canApply)
            case .saving:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Saving and checking each field…")
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("compare.saving")
            case .finished(let allSaved, let summary):
                Label(summary, systemImage: allSaved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(allSaved ? .green : .orange)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("compare.summary")
                Button {
                    onFinished()
                } label: {
                    Text("Done").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("compare.done")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func review() {
        guard let reviewed = model.reviewed else { return }
        switch context {
        case .editor(let onApply): onApply(reviewed, false)
        case .detail(let onReview): onReview(reviewed)
        }
        onFinished()
    }

    private func save() {
        switch context {
        case .editor(let onApply):
            // The editor saves with its own progress and verification.
            guard let reviewed = model.reviewed else { return }
            onApply(reviewed, true)
            onFinished()
        case .detail:
            Task { await model.applyAndSave() }
        }
    }
}

/// One changed field: book now vs proposed, the switch on the right, save progress once saving.
private struct FieldCard: View {
    let row: ProposalRow
    let model: ProposalComparisonModel
    let locked: Bool
    @State private var expanded = false

    private var isOn: Bool { row.isOn && row.unavailable == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Centred, not baseline-aligned: a switch's baseline is its bottom edge.
            HStack(alignment: .center) {
                Text(row.field.title).font(.headline)
                if row.currentIsEmpty {
                    Text("Empty now")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.tint.opacity(0.15), in: .capsule)
                }
                Spacer(minLength: 8)
                trailing
            }
            if let reason = row.unavailable {
                Label(reason, systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("compare.unavailable.\(row.field.rawValue)")
            }
            switch row.field {
            case .cover: CoverComparison(model: model)
            case .tags, .identifiers: itemList
            case .description: description
            default: values
            }
            if let state = model.fieldStates[row.field], case .failed(let message) = state {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1.5))
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture {
            guard !locked, row.unavailable == nil, !row.field.isItemized else { return }
            model.set(row.field, on: !row.isOn)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("compare.field.\(row.field.rawValue)")
    }

    @ViewBuilder
    private var trailing: some View {
        if let state = model.fieldStates[row.field] {
            switch state {
            case .pending: Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("Waiting")
            case .saving: ProgressView().controlSize(.small).accessibilityLabel("Saving")
            case .saved: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Saved and checked")
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Not saved")
            }
        } else if !row.field.isItemized {
            Toggle("Use \(row.field.title)", isOn: Binding(get: { isOn }, set: { model.set(row.field, on: $0) }))
                .labelsHidden()
                .disabled(locked || row.unavailable != nil)
                .accessibilityIdentifier("compare.toggle.\(row.field.rawValue)")
        }
    }

    private var values: some View {
        VStack(alignment: .leading, spacing: 6) {
            ValueLine(label: "Now", text: row.current, emphasised: false)
            ValueLine(label: "New", text: row.proposed, emphasised: isOn)
        }
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Descriptions are HTML: rendered exactly as book detail renders them (safe, no web
            // view). Only the display changes; the proposal keeps the HTML that would be saved.
            RichValueLine(label: "Now", text: model.renderedDescription(row.current), emphasised: false,
                          lineLimit: expanded ? nil : 3, identifier: "compare.description.now")
            RichValueLine(label: "New", text: model.renderedDescription(row.proposed), emphasised: isOn,
                          lineLimit: expanded ? nil : 6, identifier: "compare.description.new")
            Button(expanded ? "Show Less" : "Show Full Text") { expanded.toggle() }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
                .accessibilityIdentifier("compare.expandDescription")
        }
    }

    private var itemList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(row.items) { item in
                let itemOn = item.isOn && item.unavailable == nil
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label).font(.subheadline).strikethrough(false)
                        switch item.change {
                        case .add: Text("Add").font(.caption).foregroundStyle(.secondary)
                        case .replace(let old): Text("Replaces \(old)").font(.caption).foregroundStyle(.orange)
                        case .same: Text("Already there").font(.caption).foregroundStyle(.secondary)
                        }
                        if let reason = item.unavailable {
                            Text(reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if item.change != .same, model.fieldStates[row.field] == nil {
                        Toggle(item.label, isOn: Binding(get: { itemOn }, set: { model.set(row.field, item: item.id, on: $0) }))
                            .labelsHidden()
                            .disabled(locked || item.unavailable != nil || row.unavailable != nil)
                            .accessibilityIdentifier("compare.item.\(row.field.rawValue).\(item.id)")
                    }
                }
                .padding(.vertical, 6)
                .contentShape(.rect)
                .onTapGesture {
                    guard !locked, item.change != .same, item.unavailable == nil, row.unavailable == nil else { return }
                    model.set(row.field, item: item.id, on: !item.isOn)
                }
                if item.id != row.items.last?.id { Divider() }
            }
        }
    }
}

private struct ValueLine: View {
    let label: String
    let text: String
    let emphasised: Bool
    var lineLimit: Int? = 4

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 34, alignment: .leading)
            Text(text.isEmpty ? "—" : text)
                .font(.subheadline)
                .foregroundStyle(emphasised ? .primary : .secondary)
                .lineLimit(lineLimit)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A value line for rendered (attributed) text, such as a description.
private struct RichValueLine: View {
    let label: String
    let text: AttributedString
    let emphasised: Bool
    var lineLimit: Int?
    var identifier: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 34, alignment: .leading)
            Group {
                if text.characters.isEmpty {
                    Text("—")
                } else {
                    Text(text)
                }
            }
            .font(.subheadline)
            .foregroundStyle(emphasised ? .primary : .secondary)
            .lineLimit(lineLimit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(identifier)
        }
    }
}

/// Both covers side by side with their pixel sizes.
private struct CoverComparison: View {
    let model: ProposalComparisonModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 16) {
                cover("Now", model.currentCover)
                Image(systemName: "arrow.right").foregroundStyle(.secondary).padding(.top, 60)
                cover("New", model.proposedCover)
            }
            .frame(maxWidth: .infinity)
            if model.proposedCover.awaitsPermission {
                Button {
                    Task { await model.loadProposedPreview() }
                } label: {
                    Label("Load Preview", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Loads this cover from the provider’s website")
                .accessibilityIdentifier("compare.loadPreview")
                Text("Cover previews from providers are off (Settings → Privacy). You can still apply this cover: your server downloads it, not this device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("compare.previewOffNote")
            }
        }
    }

    private func cover(_ label: String, _ preview: ProposalComparisonModel.CoverPreview) -> some View {
        VStack(spacing: 6) {
            Group {
                if let image = preview.image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                        .overlay {
                            if preview.isLoading { ProgressView() } else {
                                Text(preview.message ?? "").font(.caption).multilineTextAlignment(.center).padding(6)
                            }
                        }
                }
            }
            .frame(width: 110, height: 160)
            .clipShape(.rect(cornerRadius: 6))
            Text(label).font(.caption.weight(.semibold))
            if let size = preview.pixelSize {
                Text("\(Int(size.width)) × \(Int(size.height)) px")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("compare.coverSize.\(label)")
            }
        }
        .accessibilityElement(children: .combine)
    }
}
