//
//  LCMultiLCManagementView.swift
//  LiveContainer
//
//  Created by s s on 2025/9/1.
//

import SwiftUI
import SideStoreSupport

protocol InstallAnotherLCButtonDelegate {
    func installAnotherLC(name: String) async
}

private let multiLCLaunchPriorityKey = "LCMultiLaunchPriority"

private struct LaunchPriorityLC: Identifiable, Hashable {
    let scheme: String
    let displayName: String

    var id: String { scheme }
}

private let knownLiveContainers = [
    LaunchPriorityLC(scheme: "livecontainer", displayName: "LiveContainer"),
    LaunchPriorityLC(scheme: "livecontainer2", displayName: "LiveContainer2"),
    LaunchPriorityLC(scheme: "livecontainer3", displayName: "LiveContainer3")
]

struct InstallAnotherLCButton : View {
    let lcName : String
    // One installation observation is owned by the management view and
    // shared with the priority list, so the indicator and the list can never
    // disagree about what is installed.
    let detected : Bool
    // The first tap is acknowledged immediately: a second tap cannot start
    // another preflight, prompt or package while this attempt owns the view.
    let busy : Bool
    let delegate : InstallAnotherLCButtonDelegate
    
    var body: some View {
        Button {
            Task { await delegate.installAnotherLC(name: lcName)}
        } label: {
            HStack {
                Text(lcName)
                Spacer()
                if busy {
                    ProgressView()
                        .controlSize(.mini)
                } else if detected {
                    Text("✓")
                        .foregroundStyle(.green)
                } else {
                    Text("✗")
                        .foregroundStyle(.gray)
                }

            }
        }
        .disabled(busy)
    }
}

struct LCMultiLCManagementView : View, InstallAnotherLCButtonDelegate {
    @Environment(\.locale) private var selectedDisplayLocale
    @EnvironmentObject private var v3Status: V3SideStoreStatusStore
    @AppStorage("LCMultiAllowGameCategory") var useGameCategory = false
    @AppStorage("LCMultiAllowGameMode") var allowGameMode = false
    @State var errorShow = false
    @State var errorInfo = ""
    @State var successShow = false
    @State var successInfo = ""
    
    @State private var showShareSheet = false
    @State private var shareURL : URL? = nil
    @StateObject private var installLC2Alert = AlertHelper<Int>()
    @State private var launchPriorityItems: [LaunchPriorityLC] = []
    @State private var installedSchemes: Set<String> = []
    @State private var olderCopies: [V3ContainerBuilds.Copy] = []
    @State private var installPreflight: V3CloneInstallPreflight?
    // Owns the single in-flight install attempt; nil means the view may begin.
    @State private var installInFlight: String?

    let storeName = LCUtils.getStoreName()

    var body: some View {
        let _ = selectedDisplayLocale.identifier
        Form {
            Section {
                InstallAnotherLCButton(lcName: "LiveContainer2", detected: installedSchemes.contains("livecontainer2"), busy: installInFlight != nil, delegate: self)
                InstallAnotherLCButton(lcName: "LiveContainer3", detected: installedSchemes.contains("livecontainer3"), busy: installInFlight != nil, delegate: self)
            } header: {
                Text("lc.settings.multiLCInstall".loc)
            }

            if !olderCopies.isEmpty {
                Section { ForEach(olderCopies) { V3OlderCopyNotice(copy: $0) } }
            }

            Section {
                V3SharedAppSteps(guide: .elsewhere)
            } header: {
                V3LocalizedText(V3SharedAppGuide.elsewhere.title)
            }

            Section {
                ForEach(launchPriorityItems) { item in
                    Text(item.displayName)
                }
                .onMove { source, destination in
                    launchPriorityItems.move(fromOffsets: source, toOffset: destination)
                    saveLaunchPriority()
                }
            } header: {
                Text("lc.settings.multiLCLaunchPriority".loc)
            } footer: {
                Text("lc.settings.multiLCLaunchPriorityDesc".loc)
            }
            Section {
                Toggle(isOn: $useGameCategory) {
                    Text("lc.settings.multiLCInstall.useGameCategory".loc)
                }
                Toggle(isOn: $allowGameMode) {
                    Text("lc.settings.multiLCInstall.allowGameMode".loc)
                }
            } header: {
                Text("lc.common.miscellaneous".loc)
            }
        }
        .environment(\.editMode, .constant(.active))
        .onAppear {
            refreshInstallationObservations()
        }
        .onForeground {
            // The indicator and the priority list refresh from the same
            // observation after installation, foreground activation or removal.
            refreshInstallationObservations()
        }
        .alert("lc.settings.multiLCInstall".loc, isPresented: $installLC2Alert.show) {
            if(UserDefaults.sideStoreExist()) {
                Button {
                    installLC2Alert.close(result: 2)
                } label: {
                    Text("lc.settings.multiLCInstall.installWithBuiltInSideStore".loc)
                }
            }

            // Read-only refresh when the inventory is stale or the account's
            // limit is unknown. It never registers or deletes anything.
            if installPreflight?.offersRefresh == true {
                Button {
                    installLC2Alert.close(result: 3)
                } label: {
                    Text("Refresh Capacity")
                }
            }
            
            Button {
                installLC2Alert.close(result: 1)
            } label: {
                Text("lc.common.continue".loc)
            }
            
            Button("lc.common.cancel".loc, role: .cancel) {
                installLC2Alert.close(result: 0)
            }
        } message: {
            Text(verbatim: V3OnScreenText.of("lc.settings.multiLCInstallAlertDesc %@".localizeWithFormat(storeName)
                 + (installPreflight.map { "\n\n" + V3Localization.prose($0.summary) } ?? ""), language: .selected))
        }
        .alert("lc.common.error".loc, isPresented: $errorShow) {
            Button("lc.common.ok".loc, role: .cancel) {}
        } message: {
            Text(verbatim: V3OnScreenText.of(errorInfo, language: .selected))
        }
        .sheet(isPresented: $showShareSheet) {
            if let shareURL = shareURL {
                ActivityViewController(activityItems: [shareURL])
            }
        }
        .navigationTitle("lc.settings.multiLC".loc)
        .navigationBarTitleDisplayMode(.inline)
    }
    
    private func isInstalled(scheme: String) -> Bool {
        if scheme == "livecontainer" {
            return true
        }
        guard let url = URL(string: "\(scheme)://") else {
            return false
        }
        return UIApplication.shared.canOpenURL(url)
    }

    private func refreshInstallationObservations() {
        installedSchemes = Set(knownLiveContainers.map(\.scheme).filter(isInstalled))
        olderCopies = V3ContainerBuilds.older(than: V3ContainerBuilds.own, installed: installedSchemes.sorted(),
                                              in: LCUtils.appGroupUserDefault)
        reloadLaunchPriorityItems()
    }

    private func reloadLaunchPriorityItems() {
        let installedItems = knownLiveContainers.filter { installedSchemes.contains($0.scheme) }
        let installedByScheme = Dictionary(uniqueKeysWithValues: installedItems.map { ($0.scheme, $0) })
        let savedSchemes = LCUtils.appGroupUserDefault.array(forKey: multiLCLaunchPriorityKey) as? [String] ?? []
        var orderedSchemes: [String] = []

        for rawScheme in savedSchemes {
            let scheme = rawScheme.lowercased()
            guard installedSchemes.contains(scheme), !orderedSchemes.contains(scheme) else {
                continue
            }
            orderedSchemes.append(scheme)
        }

        for item in installedItems {
            if !orderedSchemes.contains(item.scheme) {
                orderedSchemes.append(item.scheme)
            }
        }

        launchPriorityItems = orderedSchemes.compactMap { installedByScheme[$0] }
        // The saved order is only rewritten by an explicit reorder. A host that
        // is temporarily undetectable keeps its position for its next install.
    }

    private func saveLaunchPriority() {
        LCUtils.appGroupUserDefault.set(launchPriorityItems.map(\.scheme), forKey: multiLCLaunchPriorityKey)
    }

    // Read-only inventory read. Failure is reported as unavailable, never as
    // zero registered App IDs.
    private func readCloneCapacity() async -> (capacity: V3DeveloperCapacity?, registered: [String]?, expired: Set<String>) {
        do {
            let reply = try await V3ServiceBridge.shared.request(operation: "devAppIDs")
            let capacity = (reply["capacity"] as? [String: Any]).flatMap(V3DeveloperCapacity.init)
            guard let rows = reply["appIDs"] as? [[String: Any]] else { return (capacity, nil, []) }
            let now = Date()
            let registered = rows.compactMap { $0["bundleID"] as? String }
            let expired = Set(rows.compactMap { row -> String? in
                guard let bundleID = row["bundleID"] as? String,
                      let date = row["expirationDate"] as? Date,
                      date.timeIntervalSinceReferenceDate.isFinite, date <= now else { return nil }
                return bundleID.lowercased()
            })
            return (capacity, registered, expired)
        } catch {
            return (nil, nil, [])
        }
    }

    private func makeInstallPreflight(name: String) async -> V3CloneInstallPreflight {
        let read = await readCloneCapacity()
        return V3CloneInstallPreflightPolicy.evaluate(cloneName: name,
            capacity: read.capacity, registeredBundleIDs: read.registered,
            expiredBundleIDs: read.expired,
            extensionIdentifiers: LCClonePackaging.generatedCloneExtensionIdentifiers)
    }

    func installAnotherLC(name: String) async {
        // One attempt owns the view: repeated or alternating taps cannot create
        // overlapping prompts, portal mutations or package generation.
        guard installInFlight == nil else { return }
        installInFlight = name
        defer { installInFlight = nil }
        if !LCUtils.isAppGroupAltStoreLike() {
            errorInfo = "lc.settings.unsupportedInstallMethod".loc
            errorShow = true
            return;
        }

        var result: Int?
        if UserDefaults.sideStoreExist() {
            while true {
                let preflight = await makeInstallPreflight(name: name)
                installPreflight = preflight
                // A definitive capacity shortfall stops before packaging or
                // staging, so no avoidable portal mutation or file work runs.
                if preflight.blocks {
                    errorInfo = V3Localization.prose(preflight.summary)
                    errorShow = true
                    installPreflight = nil
                    return
                }
                result = await installLC2Alert.open()
                installPreflight = nil
                if result == 3 { continue }
                break
            }
        } else {
            result = await installLC2Alert.open()
        }
        guard let result, result != 0 else {
            return
        }
        
        do {
            // Archive generation is expensive and synchronous. It runs off the
            // main actor and captures only Sendable values, so the interface
            // stays responsive while the package is prepared.
            let packedIpaUrl = try await Task.detached(priority: .userInitiated) { [useGameCategory, allowGameMode] in
                var extraInfo: [String : Any] = [:]
                if useGameCategory {
                    extraInfo["LSApplicationCategoryType"] = "public.app-category.games"
                }
                if allowGameMode {
                    extraInfo["GCSupportsGameMode"] = true
                    extraInfo["LSSupportsGameMode"] = true
                }
                return try LCUtils.archiveIPA(withBundleName: name, includingExtraInfoDict: extraInfo)
            }.value
            
            shareURL = packedIpaUrl
            
            if(result == 2) {
                // A rejected handoff is a visible failure, not a silent return.
                if !v3Status.stageSharedIPA(packedIpaUrl, title: "Install " + name) {
                    errorInfo = V3Localization.prose(v3Status.error ?? "The install could not be started.")
                    errorShow = true
                }
                return
            }
            
            showShareSheet = true
            
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }
}
