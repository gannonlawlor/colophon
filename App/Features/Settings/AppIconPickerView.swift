import SwiftUI

/// Settings section exposing the in-app App Icon colorway picker.
struct AppIconSettingsSection: View {
    var body: some View {
        Section("App Icon") {
            AppIconNavigationRow()
        }
    }
}

/// Navigation row to the App Icon colorway picker (used in Appearance on iPhone, or directly in Preferences on iPad).
struct AppIconNavigationRow: View {
    var usesSettingsRoute = false
    @State private var currentIcon = AppIconOption(alternateIconName: UIApplication.shared.alternateIconName)

    var body: some View {
        Group {
            if usesSettingsRoute {
                NavigationLink(value: SettingsRoute.appIcon) {
                    label
                }
            } else {
                NavigationLink {
                    AppIconPickerView()
                } label: {
                    label
                }
            }
        }
        .accessibilityIdentifier("settings.appIcon")
        .onAppear {
            let next = AppIconOption(alternateIconName: UIApplication.shared.alternateIconName)
            if currentIcon != next { currentIcon = next }
        }
    }

    private var label: some View {
        HStack(spacing: 12) {
            AppIconPreview(option: currentIcon, size: 28)
            Text("App Icon")
            Spacer()
            Text(currentIcon.title)
                .foregroundStyle(.secondary)
        }
    }
}

/// Picker screen letting the user switch between Colophon's Four-Spine Rhythm icon colorways.
struct AppIconPickerView: View {
    @State private var manager: AppIconManager

    init(manager: AppIconManager? = nil) {
        _manager = State(initialValue: manager ?? AppIconManager())
    }

    var body: some View {
        Form {
            Section {
                ForEach(AppIconOption.allCases) { option in
                    iconRow(for: option)
                }
            } footer: {
                Text("Paper adapts automatically when iOS Dark Icons are enabled. All styles support Tinted Home Screen mode.")
            }

            if let errorMessage = manager.errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            manager.refresh()
        }
    }

    private func iconRow(for option: AppIconOption) -> some View {
        let isSelected = manager.selected == option
        let isPending = manager.pendingOption == option

        return Button {
            Task { await manager.select(option) }
        } label: {
            HStack(spacing: 14) {
                AppIconPreview(option: option, size: 54)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(option.title)
                            .foregroundStyle(.primary)
                        if option == .paper {
                            Text("Default")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    Text(option.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if isPending {
                    ProgressView()
                } else if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(manager.pendingOption != nil)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("settings.appIcon.\(option.rawValue)")
    }
}

/// Vector preview matching the exact 1024x1024 Four-Spine Rhythm `.appiconset` geometry.
struct AppIconPreview: View {
    let option: AppIconOption
    let size: CGFloat

    var body: some View {
        let palette = option.previewPalette
        let cornerRadius = size * 0.2237
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 1024.0
            let fullRect = CGRect(origin: .zero, size: canvasSize)

            // Background vertical gradient
            context.fill(
                Path(fullRect),
                with: .linearGradient(
                    Gradient(colors: [palette.backgroundTop, palette.backgroundBottom]),
                    startPoint: CGPoint(x: canvasSize.width / 2, y: 0),
                    endPoint: CGPoint(x: canvasSize.width / 2, y: canvasSize.height)
                )
            )

            // Subtle top radial lift (matching CG y-up 920 -> SwiftUI y-down 104)
            if let glow = palette.radialGlow {
                context.fill(
                    Path(fullRect),
                    with: .radialGradient(
                        Gradient(colors: [glow, .clear]),
                        center: CGPoint(x: 512 * s, y: 104 * s),
                        startRadius: 0,
                        endRadius: 820 * s
                    )
                )
            }

            // Four-Spine Rhythm geometry in 1024x1024 top-down coordinates
            // CG baseline sits at dy = 239 (from bottom), so bottom Y in SwiftUI is 1024 - 239 = 785.
            // Union minX = 0, width = 616.5 -> dx = (1024 - 616.5)/2 - 6 ≈ 197.75
            struct Spine {
                let x: CGFloat
                let width: CGFloat
                let height: CGFloat
                let radius: CGFloat
                let angleDeg: CGFloat
                let isAccent: Bool
            }

            let spines: [Spine] = [
                Spine(x: 0,   width: 108, height: 486, radius: 28, angleDeg: 0,   isAccent: false),
                Spine(x: 136, width: 108, height: 546, radius: 28, angleDeg: 0,   isAccent: false),
                Spine(x: 272, width: 108, height: 444, radius: 28, angleDeg: 0,   isAccent: false),
                Spine(x: 512, width: 108, height: 502, radius: 28, angleDeg: -15, isAccent: true),
            ]

            // Exact optical centering matching the asset generator
            let dx: CGFloat = 197.75
            let baselineY: CGFloat = 785.0

            for spine in spines {
                context.drawLayer { layer in
                    let pivot = CGPoint(x: (dx + spine.x) * s, y: baselineY * s)
                    layer.translateBy(x: pivot.x, y: pivot.y)
                    layer.rotate(by: .degrees(spine.angleDeg))

                    let rect = CGRect(
                        x: 0,
                        y: -spine.height * s,
                        width: spine.width * s,
                        height: spine.height * s
                    )
                    let path = Path(roundedRect: rect, cornerRadius: spine.radius * s, style: .continuous)
                    let topColor = spine.isAccent ? palette.accentTop : palette.spineTop
                    let bottomColor = spine.isAccent ? palette.accentBottom : palette.spineBottom

                    layer.fill(
                        path,
                        with: .linearGradient(
                            Gradient(colors: [topColor, bottomColor]),
                            startPoint: CGPoint(x: rect.midX, y: rect.minY),
                            endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                        )
                    )
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }
}
