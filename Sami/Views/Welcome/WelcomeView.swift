import SwiftUI

/// Welcome screen shown on first launch
/// Deep ocean gradient with animated shark fins swimming in looping patterns
struct WelcomeView: View {
    @Environment(AppState.self) private var appState
    @State private var contentAppeared = false
    @State private var cursorPosition: CGPoint = .zero
    @State private var isCursorInWindow = false

    var body: some View {
        ZStack {
            // Deep ocean gradient background
            LinearGradient(
                colors: [
                    Color(red: 0.02, green: 0.06, blue: 0.15),
                    Color(red: 0.03, green: 0.12, blue: 0.25),
                    Color(red: 0.05, green: 0.18, blue: 0.32)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            // Animated sharks and ocean surface
            SharkAnimationView(
                externalCursorPosition: $cursorPosition,
                externalCursorInWindow: $isCursorInWindow
            )
            .ignoresSafeArea()

            // Content overlay
            ScrollView {
                VStack(spacing: 0) {
                    Spacer()
                        .frame(height: 60)

                    // App identity
                    VStack(spacing: 12) {
                        AppIconView(size: 80)
                            .shadow(color: .cyan.opacity(0.4), radius: 12)

                        Text("Sami")
                            .font(.system(size: 42, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text("Smart media optimization")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .opacity(contentAppeared ? 1 : 0)
                    .offset(y: contentAppeared ? 0 : 20)

                    Spacer()
                        .frame(height: 60)

                    // Feature highlights
                    VStack(spacing: 12) {
                        FeatureRow(
                            icon: "photo.stack",
                            title: "Optimize Photos",
                            description: "Compress RAW, JPEG, PNG while preserving quality"
                        )
                        FeatureRow(
                            icon: "video",
                            title: "Compress Videos",
                            description: "Re-encode with H.265, control bitrate and frame rate"
                        )
                        FeatureRow(
                            icon: "internaldrive",
                            title: "Save Space",
                            description: "Reclaim gigabytes from your photo library"
                        )
                        FeatureRow(
                            icon: "clock.arrow.circlepath",
                            title: "Automate",
                            description: "Schedule tasks to run automatically"
                        )
                    }
                    .padding(.horizontal, 32)
                    .opacity(contentAppeared ? 1 : 0)
                    .offset(y: contentAppeared ? 0 : 30)

                    Spacer()
                        .frame(height: 32)

                    // Get started button
                    Button {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            appState.completeWelcome()
                        }
                    } label: {
                        Text("Get Started")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.25), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("welcome.getStarted")
                    .padding(.horizontal, 40)
                    .padding(.bottom, 60)
                    .opacity(contentAppeared ? 1 : 0)
                    .offset(y: contentAppeared ? 0 : 20)
                }
            }
            .scrollIndicators(.hidden)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.8).delay(0.3)) {
                contentAppeared = true
            }
        }
        #if os(iOS)
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .global)
                .onEnded { event in
                    let location = event.location
                    Task { @MainActor in
                        cursorPosition = location
                        isCursorInWindow = true
                        #if DEBUG
                        print("🎯 Welcome tap at: \(location)")
                        #endif

                        try? await Task.sleep(for: .seconds(2.5))
                        isCursorInWindow = false
                    }
                }
        )
        #endif
    }
}

// MARK: - App Icon View

private struct AppIconView: View {
    let size: CGFloat

    var body: some View {
        #if os(iOS)
        if let iconImage = loadAppIcon() {
            Image(uiImage: iconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            fallbackIcon
        }
        #else
        if let iconImage = NSApplication.shared.applicationIconImage {
            Image(nsImage: iconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            fallbackIcon
        }
        #endif
    }

    private var fallbackIcon: some View {
        Image(systemName: "water.waves")
            .font(.system(size: size * 0.6, weight: .light))
            .foregroundStyle(
                .linearGradient(
                    colors: [.cyan, .blue.opacity(0.8)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: size, height: size)
    }

    #if os(iOS)
    private func loadAppIcon() -> UIImage? {
        guard let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let primaryIcon = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let iconFiles = primaryIcon["CFBundleIconFiles"] as? [String],
              let lastIcon = iconFiles.last else {
            return nil
        }
        return UIImage(named: lastIcon)
    }
    #endif
}

// MARK: - Feature Row

private struct FeatureRow: View {
    let icon: String
    let title: String
    let description: String

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.cyan.opacity(0.8))
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)

                Text(description)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

#Preview {
    WelcomeView()
        .environment(AppState())
}
