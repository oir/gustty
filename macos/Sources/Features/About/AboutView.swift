import SwiftUI

struct AboutView: View {
    @Environment(\.openURL) var openURL

    /// Read the commit from the bundle.
    private var build: String? { Bundle.main.infoDictionary?["CFBundleVersion"] as? String }
    private var commit: String? { Bundle.main.infoDictionary?["GhosttyCommit"] as? String }
    private var version: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    private enum VersionConfig {
        case stable(version: String)
        case tip(commit: String?)
        case other(String)
        case none

        init(version: String?) {
            guard let version else { self = .none; return }
            if version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil {
                self = .stable(version: version)
                return
            }
            if version.range(of: #"^[0-9a-f]{7,40}$"#, options: .regularExpression) != nil {
                self = .tip(commit: version)
                return
            }
            self = .other(version)
        }
    }

    private var versionConfig: VersionConfig { VersionConfig(version: version) }

    private var copyright: String? { Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String }

    // This creates a background style similar to the Apple "About My Mac" Window
    private struct VisualEffectBackground: NSViewRepresentable {
        let material: NSVisualEffectView.Material
        let blendingMode: NSVisualEffectView.BlendingMode
        let isEmphasized: Bool

        init(material: NSVisualEffectView.Material,
             blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
             isEmphasized: Bool = false) {
            self.material = material
            self.blendingMode = blendingMode
            self.isEmphasized = isEmphasized
        }

        func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
            nsView.material = material
            nsView.blendingMode = blendingMode
            nsView.isEmphasized = isEmphasized
        }

        func makeNSView(context: Context) -> NSVisualEffectView {
            let visualEffect = NSVisualEffectView()
            visualEffect.autoresizingMask = [.width, .height]
            return visualEffect
        }
    }

    var body: some View {
        VStack(alignment: .center) {
            appIconImage()
                .resizable()
                .scaledToFit()
                .frame(height: 128)
                .accessibilityLabel("\(AppInfo.displayName) Application Icon")

            VStack(alignment: .center, spacing: 32) {
                VStack(alignment: .center, spacing: 8) {
                    Text(AppInfo.displayName)
                        .bold()
                        .font(.title)
                    Text("A fork of Ghostty with\nlightweight agent tools.")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .font(.caption)
                        .tint(.secondary)
                        .opacity(0.8)
                }
                .textSelection(.enabled)

                VStack(spacing: 6) {
                    switch versionConfig {
                    case .stable(let version):
                        Text("Version \(version)")
                    case .tip:
                        Text("Tip Release")
                    case .other(let v):
                        Text("Version \(v)")
                    case .none:
                        EmptyView()
                    }

                    VStack(spacing: 3) {
                        if let build {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("Build")
                                Text(build).monospaced()
                            }
                        }
                        if let commit, !commit.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("Commit")
                                Text(commit).monospaced()
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .font(.callout)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)

                HStack(spacing: 8) {
                    if let url = AppInfo.documentationURL {
                        Button("Docs") {
                            openURL(url)
                        }
                    }
                    if let url = AppInfo.repositoryURL {
                        Button("GitHub") {
                            openURL(url)
                        }
                    }
                    if let url = Bundle.main.url(
                        forResource: "ThirdPartyNotices",
                        withExtension: "txt",
                        subdirectory: "GusttyLicenses"
                    ) {
                        Button("Licenses") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }

                if let copy = self.copyright {
                    Text(copy)
                        .font(.caption)
                        .textSelection(.enabled)
                        .tint(.secondary)
                        .opacity(0.8)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 8)
        .padding(32)
        .frame(minWidth: 256)
        .background(VisualEffectBackground(material: .underWindowBackground).ignoresSafeArea())
    }
}

struct AboutView_Previews: PreviewProvider {
    static var previews: some View {
        AboutView()
    }
}
