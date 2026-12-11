import NukeUI
import SwiftUI

/// A metadata provider's cover image, loaded only through `ProviderImageGate`, at a fixed 2:3
/// frame. Without the gate in the environment, without an address, or while previews are off and
/// the image is not cached, it shows `placeholder`; with `offersPreview`, the placeholder carries
/// a "Load Preview" button that loads this one image.
struct ProviderCoverImage<Placeholder: View>: View {
    let address: String?
    let width: CGFloat
    var cornerRadius: CGFloat = 4
    var offersPreview = true
    @ViewBuilder var placeholder: () -> Placeholder

    @Environment(ProviderImageGate.self) private var gate: ProviderImageGate?

    var body: some View {
        content
            .frame(width: width, height: width * 1.5)
            .clipShape(.rect(cornerRadius: cornerRadius))
    }

    @ViewBuilder private var content: some View {
        if let gate, let url = ProviderImageFetcher.address(address) {
            let allowed = gate.allows(url)
            LazyImage(request: gate.request(for: url)) { state in
                if let image = state.image {
                    image.resizable().scaledToFill().accessibilityHidden(true)
                } else if !allowed, offersPreview, state.error != nil {
                    LoadPreviewButton(width: width) { gate.approve(url) } background: { placeholder() }
                } else {
                    placeholder().accessibilityHidden(true)
                }
            }
            .pipeline(gate.pipeline)
            // A new request (and so a load) once the user allows this image.
            .id(allowed)
        } else {
            placeholder().accessibilityHidden(true)
        }
    }
}

/// The placeholder with a "Load Preview" control over it.
private struct LoadPreviewButton<Background: View>: View {
    let width: CGFloat
    let action: () -> Void
    @ViewBuilder var background: () -> Background

    var body: some View {
        Button(action: action) {
            ZStack {
                // The placeholder's own lettering would clash with the control: blurred and dimmed.
                background()
                    .blur(radius: 5)
                    .overlay(Color.black.opacity(0.35))
                VStack(spacing: 3) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(width < 50 ? .body : .title3)
                    if width >= 60 {
                        Text("Load Preview")
                            .font(.caption2.weight(.semibold))
                            .multilineTextAlignment(.center)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2)
                .padding(4)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Load Preview")
        .accessibilityHint("Loads this cover from the provider’s website")
        .accessibilityIdentifier("provider.loadPreview")
    }
}

extension View {
    /// A "Load Preview" accessibility action for a row whose children are combined (the button
    /// inside is then not reachable on its own).
    func providerPreviewAction(_ address: String?, gate: ProviderImageGate?) -> some View {
        accessibilityActions {
            if let gate, let url = ProviderImageFetcher.address(address), !gate.allows(url) {
                Button("Load Preview") { gate.approve(url) }
            }
        }
    }
}

/// A plain grey placeholder with a book symbol (metadata results).
struct PlainCoverPlaceholder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 4).fill(.quaternary)
            .overlay(Image(systemName: "book.closed").foregroundStyle(.tertiary))
    }
}
