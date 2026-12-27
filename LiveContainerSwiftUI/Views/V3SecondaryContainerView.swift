import SwiftUI
import UIKit

// V3_SECONDARY_CONTAINER_V1: the first page of LiveContainer2 and LiveContainer3.
struct V3SecondaryHomeView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    var body: some View {
        NavigationView {
            List {
                Section { V3SecondaryContainerNotice() }
                Section {
                    Button { sharedModel.selectedTab = .apps } label: {
                        HStack {
                            Label("Apps", systemImage: "square.stack.3d.up.fill")
                            Spacer()
                            Text(verbatim: "\(sharedModel.apps.count)").foregroundColor(.secondary)
                            Image(systemName: "chevron.forward").font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                Section { V3SharedAppSteps(guide: .here) } header: { V3LocalizedText(V3SharedAppGuide.here.title) }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("V3_SECONDARY_HOME_SCREEN")
            .navigationTitle("Home")
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

/// What this LiveContainer is for. It is not a damaged one, so it never says so.
struct V3SecondaryContainerNotice: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            V3LocalizedLabel(V3SecondaryContainerGuide.title, systemImage: "square.on.square").font(.headline)
            Group {
                V3LocalizedText(V3SecondaryContainerGuide.purpose)
                V3LocalizedText(V3SecondaryContainerGuide.elsewhere)
            }
            .font(.footnote).foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            V3OpenFirstLiveContainer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}

/// The way to the first LiveContainer, which signs in, installs and refreshes.
struct V3OpenFirstLiveContainer: View {
    @Environment(\.openURL) private var openURL
    private var first: URL? { URL(string: "livecontainer://").flatMap { UIApplication.shared.canOpenURL($0) ? $0 : nil } }
    var body: some View {
        if let first {
            Button { openURL(first) } label: { Label("Open LiveContainer", systemImage: "arrow.up.forward.app") }
                .buttonStyle(.bordered)
        } else {
            V3LocalizedText(V3SecondaryContainerGuide.missing)
                .font(.footnote).foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// In the first LiveContainer: a copy that has to be opened, or installed again after an update.
struct V3OlderCopyNotice: View {
    let copy: V3ContainerBuilds.Copy
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            V3LocalizedLabel(copy.title, systemImage: copy.isFromAnotherBuild ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundColor(copy.isFromAnotherBuild ? .orange : .primary)
            V3LocalizedText(copy.advice)
                .font(.footnote).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct V3SharedAppSteps: View {
    let guide: V3SharedAppGuide
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            V3NumberedSteps(steps: guide.steps)
            V3LocalizedText(V3SharedAppGuide.afterwards)
                .font(.footnote).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}

/// The same steps below the apps, where there is no List around them.
struct V3SharedAppCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            V3LocalizedText(V3SharedAppGuide.here.title).font(.headline)
            V3SharedAppSteps(guide: .here)
            V3OpenFirstLiveContainer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(UIColor.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding()
    }
}

extension SharedModel {
    // V3_SHARED_APPS_FOLLOW_V1: the list is read once, when LiveContainer starts. iOS keeps LiveContainer2
    // in memory while an app is shared in the first LiveContainer, so it looks again when it comes back.
    // The first LiveContainer changes the folder and its own list itself.
    @MainActor
    func followSharedApps() {
        guard V3ContainerPlacement.isSecondary, LCPath.lcGroupDocPath != LCPath.docPath,
              let folder = try? FileManager.default.contentsOfDirectory(atPath: LCPath.lcGroupBundlePath.path) else { return }
        let shared = (apps + hiddenApps).filter { $0.appInfo.isShared }
        let change = V3SharedAppFolder.change(
            listed: Set(shared.compactMap { $0.appInfo.relativeBundlePath }),
            busy: Set(shared.filter { $0.isAppRunning || $0.isSigningInProgress }.compactMap { $0.appInfo.relativeBundlePath }),
            folder: folder)
        if !change.removed.isEmpty {
            for list in [\SharedModel.apps, \SharedModel.hiddenApps, \SharedModel.arm32EmuApps] {
                self[keyPath: list].removeAll {
                    $0.appInfo.isShared && change.removed.contains($0.appInfo.relativeBundlePath ?? "")
                }
            }
        }
        for name in change.added {
            let path = LCPath.lcGroupBundlePath.appendingPathComponent(name).path
            guard V3SharedAppFolder.isReady(NSDictionary(contentsOfFile: path + "/Info.plist") as? [String: Any]),
                  let info = LCAppInfo(bundlePath: path) else { continue }
            info.relativeBundlePath = name
            info.isShared = true
            let app = LCAppModel(appInfo: info, delegate: appListDelegate)
            if info.isHidden { hiddenApps.append(app) } else { apps.append(app) }
            if info.is32bitEmulator { arm32EmuApps.append(app) }
        }
    }
}
