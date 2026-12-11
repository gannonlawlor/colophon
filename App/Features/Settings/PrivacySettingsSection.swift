import SwiftUI

/// Settings → Privacy: whether cover images in metadata-provider results load by themselves.
struct PrivacySettingsSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var images = app.providerImages
        Section {
            Toggle(isOn: $images.loadsAutomatically) {
                Label("Load Cover Previews from Providers", systemImage: "photo.on.rectangle.angled")
            }
            .accessibilityIdentifier("settings.privacy.providerCovers")
        } header: {
            Text("Privacy")
        } footer: {
            Text(images.loadsAutomatically
                 ? "Covers in Fetch Metadata and ISBN results and on wishlist items load directly from the provider’s website (for example Google or Amazon), which then sees this device’s IP address and which book was looked up."
                 : "Covers in Fetch Metadata and ISBN results show a placeholder; tap Load Preview to load one from the provider’s website. Wishlist items show a generated cover. Applying a provider’s cover still works: your server downloads it.")
        }
    }
}
