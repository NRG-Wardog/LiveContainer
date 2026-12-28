import Foundation

enum V3AppLanguage: String, CaseIterable, Identifiable {
    case english = "en", simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant", hebrew = "he", russian = "ru"
    static let storageKey = "V3AppLanguage"
    var id: String { rawValue }
    var isRightToLeft: Bool { self == .hebrew }
    var nativeName: String {
        switch self {
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .hebrew: return "עברית"
        case .russian: return "Русский"
        }
    }
    static func resolve(_ raw: String?) -> Self {
        guard let raw else { return .english }
        let components = raw.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
        guard let language = components.first else { return .english }
        switch language {
        case "he": return .hebrew
        case "ru": return .russian
        case "zh":
            // Read the script/region subtag before extensions or private-use data.
            // An explicit script wins over any following region.
            switch components.dropFirst().first {
            case "hant": return .traditionalChinese
            case "hans": return .simplifiedChinese
            case "tw", "hk", "mo": return .traditionalChinese
            default: return .simplifiedChinese
            }
        default: return .english
        }
    }
    static var selected: Self { resolve(V3Localization.hostDefaults.string(forKey: storageKey)) }
    static func persist(_ value: Self) { V3Localization.hostDefaults.set(value.rawValue, forKey: storageKey) }
}

// V3_SETUP_TITLE_LOCALIZATION_V1: only these compile-time-owned row titles may
// fall back to English/source copy. Dynamic details and provider errors remain
// on V3Localization.prose's fail-closed path, including in the setup assistant.
enum V3SetupTitle: String, CaseIterable {
    case appRunning = "App Running"
    case developerMode = "Developer Mode"
    case pairingFile = "Pairing File"
    case appleID = "Apple ID"
    case jitless = "JIT-Less"
    case wifi = "Wi-Fi"
    case vpnTunnel = "VPN Tunnel"
    case coreDevice = "CoreDevice"
    case backgroundRefresh = "Background App Refresh"
    case schedule = "Schedule"
    case installedHostSigning = "Installed Host Signing"
    case testRefresh = "Test Refresh"

    func localized(language: V3AppLanguage = .selected,
                   bundle: Bundle = V3Localization.hostBundle) -> String {
        let value = V3Localization.string(rawValue, language: language, bundle: bundle)
        if !value.isEmpty { return value }
        // A malformed empty translation must not erase the owned row title.
        let english = V3Localization.string(rawValue, language: .english, bundle: bundle)
        return english.isEmpty ? rawValue : english
    }
}

// V3_ON_SCREEN_TEXT_V1: a translated text, ready for the screen. The stored text stays as it is.
enum V3OnScreenText {
    /// "Wi-Fi" is never split at its hyphen. A line with Hebrew letters runs from right to left, also
    /// when it starts with an English name; iOS would take the direction of the line from that name.
    static func of(_ text: String, language: V3AppLanguage) -> String {
        let whole = text.replacingOccurrences(of: "Wi-Fi", with: "Wi\u{2011}Fi")
        guard language.isRightToLeft else { return whole }
        return whole.components(separatedBy: "\n").map { line in
            line.unicodeScalars.contains(where: isHebrew) ? "\u{200F}" + directed(line) : line
        }.joined(separator: "\n")
    }

    private static func isHebrew(_ scalar: Unicode.Scalar) -> Bool { ("\u{05D0}"..."\u{05EA}").contains(scalar) }

    /// iOS puts every inserted value between two invisible marks. It takes the direction of such a part
    /// from its first letters, but not from the parts inside it, so the commas of an inserted list were
    /// on the wrong side. A part with Hebrew letters runs like the line; an English name stays as it is.
    private static func directed(_ line: String) -> String {
        var scalars = Array(line.unicodeScalars), open: [(place: Int, hebrew: Bool)] = []
        func close() {
            let part = open.removeLast()
            guard part.hebrew else { return }
            if scalars[part.place] == "\u{2068}" { scalars[part.place] = "\u{2067}" }
            if !open.isEmpty { open[open.count - 1].hebrew = true }
        }
        for (place, scalar) in line.unicodeScalars.enumerated() {
            if ("\u{2066}"..."\u{2068}").contains(scalar) { open.append((place, false)) }
            else if scalar == "\u{2069}" { if !open.isEmpty { close() } }
            else if isHebrew(scalar), !open.isEmpty { open[open.count - 1].hebrew = true }
        }
        while !open.isEmpty { close() }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: scalars)
        return String(result)
    }
}

enum V3Localization {
    // LiveContainerMain captures these objects before any guest swaps Foundation
    // defaults/bundle. Standalone fixtures have no selectors and use their own domain.
    static let hostDefaults: UserDefaults = retainedHostObject("lcUserDefaults") { UserDefaults.standard }
    static let hostBundle: Bundle = retainedHostObject("lcMainBundle") { Bundle.main }
    private static func retainedHostObject<T: AnyObject>(_ name: String, fixtureFallback: () -> T) -> T {
        #if canImport(ObjectiveC)
        let selector = NSSelectorFromString(name)
        if UserDefaults.responds(to: selector) {
            guard let retained = UserDefaults.perform(selector)?.takeUnretainedValue() as? T else {
                preconditionFailure("Captured host localization context is unavailable")
            }
            return retained
        }
        #endif
        return fixtureFallback()
    }

    // Host preference only. Never changes AppleLanguages or a guest's defaults.
    static func string(_ key: String, language: V3AppLanguage = .selected, bundle: Bundle = V3Localization.hostBundle) -> String {
        for code in [language.rawValue, "en"] {
            guard let path = bundle.path(forResource: code, ofType: "lproj"), let localized = Bundle(path: path) else { continue }
            let missing = "__V3_MISSING_LOCALIZATION__"
            let value = localized.localizedString(forKey: key, value: missing, table: nil)
            if value != missing { return value }
        }
        return key
    }
    static func date(_ value: Date, date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle,
                     language: V3AppLanguage = .selected) -> String {
        value.formatted(Date.FormatStyle(date: date, time: time,
            locale: Locale(identifier: language.rawValue), calendar: .autoupdatingCurrent,
            timeZone: .autoupdatingCurrent))
    }
    static func legacyDate(_ value: Date, dateStyle: DateFormatter.Style, timeStyle: DateFormatter.Style,
                           language: V3AppLanguage = .selected) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language.rawValue)
        formatter.calendar = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateStyle = dateStyle
        formatter.timeStyle = timeStyle
        return formatter.string(from: value)
    }
    static func weekdayName(_ day: Int, language: V3AppLanguage = .selected) -> String {
        var calendar = Calendar.autoupdatingCurrent
        calendar.locale = Locale(identifier: language.rawValue)
        let symbols = calendar.weekdaySymbols
        guard symbols.indices.contains(day - 1) else { return "" }
        return symbols[day - 1]
    }
    static func format(_ key: String, _ arguments: String..., language: V3AppLanguage = .selected) -> String {
        String(format: string(key, language: language), locale: Locale(identifier: language.rawValue), arguments: arguments)
    }
    static func text(_ value: String, language: V3AppLanguage = .selected, bundle: Bundle = V3Localization.hostBundle) -> String {
        let marker = "\nError ID: "
        if let range = value.range(of: marker) {
            let message = String(value[..<range.lowerBound])
            let diagnostic = String(value[range.upperBound...])
            let identifier = language.isRightToLeft ? "\u{2066}\(diagnostic)\u{2069}" : diagnostic
            return text(message, language: language, bundle: bundle) + "\n" + string("Error ID:", language: language, bundle: bundle) + " " + identifier
        }
        let exact = string(value, language: language, bundle: bundle)
        if exact != value { return exact }
        return dynamicText(value, language: language, bundle: bundle, depth: 0)
    }
    /// App-owned prose only. Unknown provider text never becomes English UI copy.
    /// The caller retains the original error/diagnostic for copying and inspection.
    static func prose(_ value: String, language: V3AppLanguage = .selected, bundle: Bundle = V3Localization.hostBundle) -> String {
        translatedProse(withoutDiagnostics(value), language: language, bundle: bundle, depth: 0)
            ?? unavailableDetails(language: language, bundle: bundle)
    }
    /// The step of a temporary trace belongs to the copied diagnostics. On the screen it was a line without words.
    private static func withoutDiagnostics(_ value: String) -> String {
        guard value.contains("DEBUG TEMPORARY ") else { return value }
        return value.components(separatedBy: "\n").filter { !$0.hasPrefix("DEBUG TEMPORARY ") }.joined(separator: "\n")
    }
    private static func selectedString(_ key: String, language: V3AppLanguage, bundle: Bundle) -> String? {
        guard let path = bundle.path(forResource: language.rawValue, ofType: "lproj"),
              let selected = Bundle(path: path) else { return nil }
        let missing = "__V3_MISSING_PROSE__"
        let value = selected.localizedString(forKey: key, value: missing, table: nil)
        return value == missing || value.isEmpty ? nil : value
    }
    private static func unavailableDetails(language: V3AppLanguage, bundle: Bundle) -> String {
        let key = "Some details are unavailable in the selected language."
        if let value = selectedString(key, language: language, bundle: bundle) { return value }
        // Fail closed even if a bundle is missing; native admission still rejects it.
        switch language {
        case .english: return key
        case .russian: return "Некоторые сведения недоступны на выбранном языке."
        case .hebrew: return "פרטים מסוימים אינם זמינים בשפה שנבחרה."
        case .simplifiedChinese: return "部分详细信息未提供所选语言的版本。"
        case .traditionalChinese: return "部分詳細資訊未提供所選語言的版本。"
        }
    }
    // Exact pinned TeamType, CodeSignValidationReason and certificate-state tokens.
    private static let displayAliases: [String: String] = [
        "organization": "Organization",
        "individual": "Individual",
        "free": "Free",
        "unknown": "Unknown",
        "valid": "Valid",
        "revoked": "Revoked",
        "expired": "Expired",
        "freeAccountLimitRevoked": "Certificate revoked under free-account limit",
        "differentTeam": "Different developer team",
        "differentAccount": "Different Apple ID",
        "privateKeyLost": "Private key missing",
        "externalSigner": "Different external signing certificate",
        "missingProfile": "Missing or invalid provisioning profile",
        "missingCertificate": "Signing certificate unavailable",
        // Two messages of a refresh name the step in the words of the code.
        "Refresh failed during refreshVerification, but no safe underlying cause was available.":
            "Refresh completion could not be verified from the installation results.",
        "Refresh failed during refreshVerification because an installed guest signature did not verify.":
            "The refresh is not complete: the signature of an installed guest app did not pass the check.",
        // The question about extensions that need their own App IDs, without the names SideStore uses inside.
        "Separate Extension Profiles Required": "Extensions Need Their Own App IDs",
        "Keep All With Separate Profiles": "Keep All With Their Own App IDs",
        "Extensions that could not qualify for ReuseMain:": "These extensions cannot share the App ID of the app:",
        // The refresh history can still hold what earlier versions wrote.
        "iOS ended the background execution window; refresh was not verified.":
            "iOS stopped this refresh before it was finished.",
        "No verified refresh for the expected deadline. The task may have been delayed, failed, or never launched.":
            "No refresh was confirmed by the chosen time. iOS may not have started it, or it did not work.",
        "Refresh was interrupted when LiveContainer closed before its result was recorded.":
            "LiveContainer closed while this refresh was running, so its result is not known. Check your apps and their expiration dates.",
        // Failures without a known cause, and what to do then, in the words people use.
        "Apple sign-in failed for an unknown typed reason.":
            "The sign-in did not work. The app does not know why.",
        "The exact cause or retry safety could not be confirmed. Starting again creates a new attempt and may not resolve the previous failure.":
            "You can start one new sign-in. If it ends the same way, tap Copy Diagnostics and report it.",
        "Refresh failed, but no safe underlying cause was available.":
            "The refresh failed. The exact cause is not known.",
        "SideStore could not sign the selected app. The exact underlying cause could not be safely identified.":
            "SideStore could not sign the selected app. The exact cause is not known.",
        "SideStore could not validate the signing certificate. The exact underlying cause could not be safely identified.":
            "SideStore could not check the signing certificate. The exact cause is not known.",
        "SideStore could not sign the app locally. The exact underlying cause could not be safely identified.":
            "SideStore could not sign the app on this device. The exact cause is not known.",
        "SideStore could not sign the application. The exact underlying cause could not be safely identified.":
            "SideStore could not sign the app. The exact cause is not known.",
        "The exact underlying cause was not safely identified. Copy Diagnostics before trying this action again.":
            "The exact cause is not known. Tap Copy Diagnostics before you try again.",
        "Reload authoritative app status and expiration before taking another action. Completion may be uncertain.":
            "It may already be done. Reload the app list and check the expiration date before you try again.",
        "Check LocalDevVPN and the device connection, then retry explicitly. This failure alone does not prove invalid pairing.":
            "Check that Wi-Fi and your VPN app (LocalDevVPN or WireGuard) are on, then try again. Your pairing file may still be fine.",
        "Review Account and Signing, then explicitly retry. Never share credentials or private keys.":
            "Check Account & Signing, then try again. Never share your password or private keys.",
        "Check the app on the device, then reconcile this operation before trying again.":
            "First check the app on the device. Then confirm here that you checked it, before you try again.",
        "This operation is not marked safe to retry. Check the app and signing status before running it again.":
            "Do not try again right away. First check the app and Account & Signing.",
        "The service could not determine whether retry is safe. Check the app and signing status before deciding to retry.":
            "It is not clear whether trying again is safe. First check the app and Account & Signing.",
        "Installed but not acknowledged - check the app before retrying":
            "Installed, but not confirmed. Check the app before you try again.",
        "Change may have been applied - verify before retrying":
            "It may already be changed. Check the app before you try again.",
        // The way to this device, the signing files, a stopped action and a refresh, in the words people use.
        "The CoreDevice tunnel could not be established.":
            "SideStore could not connect to this device.",
        "Could not connect to the device through CoreDevice.":
            "SideStore could not connect to this device.",
        "No usable device transport endpoint was selected.":
            "SideStore could not connect to this device.",
        "The device transport heartbeat is inactive.":
            "SideStore has no working connection to this device.",
        "The device transport opened, but the lockdownd connection failed.":
            "SideStore reached this device, but the connection to iOS failed.",
        "Device service discovery through RSD failed.":
            "SideStore reached this device, but could not find the iOS services it needs.",
        "The requested RSD device service could not be connected.":
            "SideStore reached this device, but could not open an iOS service it needs.",
        "The device connection opened, but the UniqueDeviceID request failed.":
            "SideStore reached this device, but could not read its device ID.",
        "Pairing parsing, validation, or a concrete device trust check failed.":
            "The pairing file could not be read, or this device does not accept it.",
        "SideStore could not start because the authoritative host container is unavailable.":
            "SideStore could not start because the data folder of this app is not available.",
        "Reopen LiveContainer and check that it can access its shared App Group container. Keep existing data intact and copy diagnostics if the host container is still unavailable.":
            "Close this app completely and open it again. Do not delete any data. If this continues, tap Copy Diagnostics.",
        "The embedded LiveProcess extension is missing or unavailable.":
            "The part of this app that runs SideStore is missing or not available.",
        "The combined app could not find its embedded LiveProcess extension. Confirm that the installed app is the combined LiveContainer + SideStore package; do not reset SideStore or guest data. Copy diagnostics if it continues.":
            "Check that the installed app is the one with LiveContainer and SideStore together, and that it was installed with its extensions. Do not reset SideStore or delete any data. If this continues, tap Copy Diagnostics.",
        "The embedded SideStore process could not be launched.":
            "SideStore could not be started inside this app.",
        "starting the LiveProcess extension":
            "starting SideStore",
        "Host container is unavailable":
            "The data folder of this app is not available",
        "Service storage preparation failed":
            "SideStore could not prepare its storage",
        "Embedded service discovery failed":
            "The part of this app that runs SideStore was not found",
        "Embedded service launch did not complete":
            "SideStore did not finish starting",
        "Service startup did not complete":
            "SideStore did not finish starting",
        "Service communication failed":
            "LiveContainer could not reach SideStore inside this app",
        "This startup request was cancelled. No underlying startup cause was confirmed.":
            "The start of SideStore was cancelled. The cause is not known.",
        "The expected startup response did not arrive in time. The exact cause is unknown; this does not prove a database, VPN, or account fault.":
            "SideStore did not answer in time. The exact cause is not known. This does not mean that your database, VPN or account has a problem.",
        "The startup response could not be validated. Its contents were not used to guess a cause.":
            "SideStore answered, but LiveContainer could not read the answer. The cause is not known.",
        "The startup connection was interrupted before readiness could be confirmed.":
            "The connection was interrupted before SideStore was ready.",
        "The service reported that startup is still pending. No terminal cause was reported.":
            "SideStore reported that it is still starting. It gave no reason.",
        "Startup failed at the indicated stage. No more specific safe cause was reported.":
            "SideStore could not start. The exact cause is not known.",
        "Copy Diagnostics to identify the failed stage. Keep existing data; do not reset or reinstall the app based on this result alone.":
            "Close this app completely and open it again. If this continues, tap Copy Diagnostics. Do not reset or reinstall the app, and do not delete any data.",
        "while preparing the app's provisioning data":
            "while preparing the signing files of the app",
        "preparing provisioning data":
            "preparing the signing files",
        "SideStore could not prepare provisioning data for signing.":
            "SideStore could not prepare the signing files for this app.",
        "SideStore could not prepare provisioning data for signing. The exact failed request could not be safely identified.":
            "SideStore could not prepare the signing files for this app. The exact cause is not known.",
        "SideStore could not sign the app locally.":
            "SideStore could not sign the app on this device.",
        "Select the app again so SideStore can rebuild its signed package.":
            "Choose the app again, so that SideStore can prepare it from the start.",
        "The provisioning service returned an invalid response during signing.":
            "SideStore could not read the answer of Apple's developer service.",
        "Copy Diagnostics, including the failed request step and server code. The correct recovery action is not yet known.":
            "It is not known yet what helps here. Tap Copy Diagnostics and report it.",
        "The connection to the provisioning service was interrupted during signing.":
            "The connection to Apple's developer service was interrupted.",
        "The provisioning service did not respond during signing.":
            "Apple's developer service did not answer.",
        "The signing flow could not reach the provisioning service.":
            "SideStore could not reach Apple's developer service.",
        "The provisioning service timed out for this request. Retry once. If it happens again, open Connection Settings.":
            "Check your internet connection and try again once. If it happens again, open Connection Settings.",
        "The provisioning service could not be reached for this request. Retry once. If it happens again, open Connection Settings.":
            "Check your internet connection and try again once. If it happens again, open Connection Settings.",
        "Copy Diagnostics and review the app's signing identity before retrying.":
            "Tap Copy Diagnostics, then check your certificate in Account & Signing before you try again.",
        "Copy Diagnostics and review the selected certificate and provisioning profiles before retrying.":
            "Tap Copy Diagnostics, then check your certificate and profiles in Account & Signing before you try again.",
        "The operation could not start, so the app pipeline did not run.":
            "The action could not start, so nothing was done.",
        "Check the device connection and LocalDevVPN, then start a new attempt. This step did not install anything.":
            "Check that Wi-Fi and your VPN app (LocalDevVPN or WireGuard) are on, then try again. Nothing was installed.",
        "Reload the installed app and its expiration. Nothing was installed, so review a new attempt only after that reload.":
            "Nothing was installed. Reload the app list and check the expiration date before you try again.",
        "Reload the installed app and its expiration. Do not repeat the installation unless a new attempt is actually needed.":
            "Reload the app list and check the app and its expiration date. Install it again only if that is needed.",
        "SideStore did not start the installation, so no installation result exists to confirm.":
            "SideStore did not start the installation, so nothing was installed.",
        "Reload installed app status and verify the device before starting another mutation. Do not repeat this operation until its state is known.":
            "First reload the app list and check the app on this device. Do not repeat this action before you know what happened.",
        "The staged IPA reference is invalid. Select the file again.":
            "The chosen IPA is no longer available. Choose it again.",
        "The staged IPA is no longer available. Select it again.":
            "The chosen IPA is no longer available. Choose it again.",
        "Choose the IPA again so SideStore can stage a fresh copy.":
            "Choose the IPA again. SideStore makes a fresh copy of it before the installation starts.",
        "Choose the IPA again. SideStore will copy it into private shared staging before starting installation.":
            "Choose the IPA again. SideStore makes a fresh copy of it before the installation starts.",
        "Secure file staging is full or unavailable. Finish the pending import and try again.":
            "This file could not be copied. Finish the import that is still open, then try again.",
        "Review the observed profile validity and signing setup before another action. No automatic retry will occur.":
            "Before you go on, check the expiration date of the app, and Account & Signing. Nothing is tried again automatically.",
        "The backend confirmed it stopped. Retry when you are ready to run this action again.":
            "SideStore has stopped this. Tap Retry when you want to start it again.",
        "The backend confirmed it stopped. Retry if you still need to complete this action.":
            "SideStore has stopped this. Tap Retry if you still need it.",
        "The operation session is no longer available, so its device result cannot be confirmed.":
            "SideStore no longer has a record of this action, so its result on this device cannot be confirmed.",
        "SideStore has not confirmed that the device operation stopped. The IPA and operation session were kept; retry cancellation or check device state before another install.":
            "SideStore has not confirmed that the installation stopped. The IPA was kept. Cancel again, or check the app on this device before you install again.",
        "No install session is available to cancel. Keep this screen open and reload operation status.":
            "There is no installation to cancel right now. Keep this screen open and reload the status.",
        "The operation was not confirmed as stopped, so its staged IPA was kept safely. Reconnect before cleanup.":
            "SideStore has not confirmed that the installation stopped, so the IPA was kept. Reload the status before you try again.",
        "SideStore could not confirm that the previous operation stopped. The staged IPA was kept safely.":
            "SideStore could not confirm that the previous action stopped. The IPA was kept.",
        "A previous operation is unresolved. Use the recovery banner at the top of SideStore to resume its status check or reconcile after checking the device.":
            "It is not clear yet how a previous action ended. In the notice at the top of SideStore, check it again or confirm that you checked this device.",
        "A previous request has an unresolved result. Inspect it in the recovery banner before repeating the action.":
            "It is not clear yet how a previous request ended. Check it in the notice at the top of SideStore before you try again.",
        "The recovery record cannot be read. Use the recovery banner after checking the device before starting another operation.":
            "SideStore cannot read how a previous action ended. Check this device first. Then confirm that in the notice at the top of SideStore, before you start something new.",
        "The readback shows this operation completed. Do not run it again.":
            "SideStore reports that this action is complete. Do not run it again.",
        "The readback shows this operation ended and the backend is settled. Verify the app, then start a new attempt if needed.":
            "SideStore reports that this action has ended. Check the app, then start again if needed.",
        "The readback could not prove the operation ended. It may still be running, so Retry remains closed.":
            "SideStore could not confirm that this action has ended. It may still be running, so you cannot try again yet.",
        "No authoritative result was retained.":
            "There is no reliable record of the result.",
        "The service prepared an operation but did not confirm dispatch. Check the device before clearing this hold.":
            "SideStore had prepared this, but did not confirm that it started. Check this device before you go on.",
        "SideStore rejected the reconciliation request. The hold may already be cleared; reload status before trying again.":
            "SideStore did not accept this confirmation. The notice may already be closed. Reload the status before you try again.",
        "SideStore rejected the refresh reconciliation. The hold may already be cleared; reload status before trying again.":
            "SideStore did not accept this confirmation. The notice may already be closed. Reload the status before you try again.",
        "The previous request was reconciled.":
            "The previous request is closed.",
        "The remote certificate may exist, but local storage was not verified. Check before trying again.":
            "Apple may already have created this certificate, but it may not be saved on this device. Check this before you try again.",
        "The service verified the requested result. The matching terminal record can be acknowledged.":
            "SideStore confirmed that this request was successful.",
        "The service did not observe the requested result. Check the account or device before clearing this hold.":
            "SideStore did not find the expected result. Check your account or this device before you close this notice.",
        "The service could not verify the result. Check the account or device before clearing this hold.":
            "SideStore could not check the result. Check your account or this device before you close this notice.",
        "The result needs a manual account or device check before the recovery hold can be cleared.":
            "SideStore cannot check this result itself. Check your account or this device before you close this notice.",
        "The service confirms this request was not dispatched. Clear the reservation only after reviewing it.":
            "SideStore confirmed that this request was never sent. Check that this is right before you close this notice.",
        "SideStore prepared the request but did not confirm dispatch. Inspect the result before retrying.":
            "SideStore had prepared this request, but did not confirm that it was sent. Check the result before you try again.",
        "The original reply is unavailable. Inspect the exact request before retrying.":
            "The answer to this request was lost. Check the result before you try again.",
        "LocalDevVPN was unavailable before refresh started.":
            "The refresh could not start because the VPN was off.",
        "Restore LocalDevVPN, then start a new refresh.":
            "Turn on your VPN app (LocalDevVPN or WireGuard), then start a new refresh.",
        "This refresh request belonged to an expired scheduler run and was not started.":
            "This refresh request was too old, so it was not started.",
        "This stale refresh request was not started. Return to Refresh and start a new refresh.":
            "This refresh request was too old, so it was not started. Start a new refresh.",
        "Return to Refresh and start a new refresh. This stale request did not reach SideStore or the device.":
            "Start a new refresh. The old request changed nothing on this device.",
        "Another refresh took the scheduler first. Wait for it to finish, then start Test Refresh again.":
            "Another refresh started first. Wait until it has finished, then start Test Refresh again.",
        "Open Refresh Manager to reconcile the run, then run Test Refresh again. Copy Diagnostics if the result remains missing.":
            "Open Refresh Manager and check this refresh, then start Test Refresh again. If the result is still missing, tap Copy Diagnostics.",
        "SideStore returned without sharing installation results with LiveContainer. Refresh is unconfirmed. Review Refresh history, app expiration, and account status before an explicit retry.":
            "SideStore did not say how the refresh ended, so it is not confirmed. Check the expiration dates, the refresh history and your account before you try again.",
        "LiveContainer received results for a different refresh attempt. This attempt could not be verified. Review Refresh history and app expiration; explicitly retry only after the previous attempt finishes.":
            "SideStore reported the result of a different refresh, so this one is not confirmed. Check the refresh history and the expiration dates. Try again only after the previous refresh has finished.",
        "SideStore returned no app installation results. No successful refresh was confirmed. Review eligible apps, account status, and Refresh history before an explicit retry.":
            "SideStore did not report a result for any app, so no refresh is confirmed. Check your apps, your account and the refresh history before you try again.",
        "The refresh could not verify the installed host profile because its handoff record or baseline is incomplete. Review Refresh history and app expiration before retrying.":
            "The refresh of LiveContainer itself could not be confirmed, because its record is incomplete. Check the refresh history and the expiration dates before you try again.",
        "Refresh was interrupted before its terminal result was recorded.":
            "The refresh was interrupted before its result was saved.",
        "Check the device before starting another refresh. If SideStore reports an unresolved refresh, reconcile it from the recovery banner.":
            "Check your apps on this device before you start another refresh. If the notice “A previous refresh may still be running” appears, confirm there that you checked.",
        "The monitoring window ended before a confirmed result. The refresh may still be running; nothing is confirmed.":
            "This took too long, so this screen stopped watching. The refresh may still be running. Nothing is confirmed yet.",
        "If a change was already dispatched, the result will be unconfirmed and must be verified before retrying.":
            "If something was already sent to this device, the result stays unclear. Check your apps before you try again.",
        "The service lost its refresh owner after the wait limit. Check the device before clearing the hold.":
            "SideStore lost track of this refresh. Check your apps on this device before you go on.",
        "Your device check was acknowledged. No installation was repeated and renewal was not marked verified. Start a separate manual refresh only if needed. Automatic refresh remains paused until a new manual refresh is verified.":
            "Your check was saved. Nothing was installed again, and this does not count as a renewal. Automatic refresh stays paused until a new refresh that you start is confirmed.",
        "Expiration observation is stale":
            "Expiration date may be outdated",
        "Open Account & Signing and start a new sign-in. SideStore will reconcile the current account before proceeding.":
            "Open Account & Signing and sign in again. SideStore checks the current account first.",
        "Reload Account & Signing to reconcile local storage before starting another sign-in. Keep existing account data and copy Diagnostics if this continues.":
            "Reload Account & Signing before you sign in again. Do not delete any data. If this continues, tap Copy Diagnostics.",
        "Reload Account & Signing to reconcile which Apple account is active before continuing. Do not assume Sign Out completed.":
            "Reload Account & Signing to see which Apple account is active. You may still be signed in.",
        "SideStore could not confirm the Sign Out outcome. Reload Account & Signing to reconcile which Apple account is active before continuing.":
            "SideStore could not confirm that you are signed out. Reload Account & Signing to see which Apple account is active.",
        "Retry (retryability unknown)":
            "Try Again (may not help)",
        "Try Catalog Again (retryability unknown)":
            "Load Again (may not help)",
        "Try Source Add Again (retryability unknown)":
            "Add the Source Again (may not help)",
        // Automatic refresh, the result of a refresh, and what to do then.
        "The previous refresh result is uncertain. Automatic retries are paused. Review app status and expiration before explicitly retrying.":
            "No refresh can start until you have checked your apps.",
        "Checking SideStore refresh requirements. Success is not yet confirmed.":
            "You get another message as soon as the result is known.",
        "Refresh awaiting verification":
            "LiveContainer has to be opened again",
        "A host replacement is still pending. Reopen LiveContainer and check the installed profile before retrying.":
            "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.",
        "Host refresh awaiting verification":
            "LiveContainer has to be opened again",
        "Reopen LiveContainer to check that its installed profile renewed.":
            "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.",
        "host_handoff_awaiting_relaunch":
            "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.",
        "LiveContainer refreshed its installed profile, but the new one could not be confirmed until you relaunch. Relaunch to finish verifying it.":
            "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.",
        "LiveContainer could not read its previous installed profile, so a background refresh cannot be confirmed as having renewed it. Open Refresh History for details.":
            "LiveContainer could not compare its old and new expiration date, so its own refresh is not confirmed.",
        "LiveContainer refreshed, but its installed profile has not advanced yet. Relaunch LiveContainer, then check Refresh History.":
            "LiveContainer still has its old expiration date. Close it completely, open it again and look at the date.",
        "The installed host profile did not advance after replacement. Retry manually; no success was recorded.":
            "LiveContainer still has its old expiration date, so it was not refreshed. Tap Refresh All to try again.",
        "iOS did not register every background refresh task, so refreshes will not run on their own. Manual Refresh All still works.":
            "iOS did not allow background work for this installation, so nothing is refreshed by itself. Refresh All still works.",
        "iOS did not register every background task. Manual refresh remains available.":
            "iOS did not allow background work for this installation, so nothing is refreshed by itself. Refresh All still works.",
        "iOS would not accept the next scheduled background refresh. Refresh All still works now; check Settings for Background App Refresh.":
            "iOS did not accept the plan for the next refresh. Check in the iOS Settings that Background App Refresh is on for LiveContainer. Refresh All still works.",
        "This installation has missing or ambiguous background task identifiers. Reinstall a corrected build; manual refresh remains available.":
            "This installation cannot refresh by itself. Install LiveContainer again with the file from the project page. Refresh All still works.",
        "This installation is missing the processing or fetch background mode. Manual refresh remains available.":
            "This installation cannot refresh by itself. Install LiveContainer again with the file from the project page. Refresh All still works.",
        "LiveContainer could not open its shared refresh store, so scheduled refresh state is unavailable in this launch. Refresh All still works.":
            "LiveContainer cannot read its refresh plan right now, so nothing is refreshed by itself. Refresh All still works.",
        "A previous installation may already have completed, but its result is unconfirmed. Check the app and its expiration before acknowledging that exact attempt. No new installation has started.":
            "An earlier refresh was cut off, so its result is not known. Check that your apps still open and look at their expiration dates, then confirm that you checked them. Nothing new was started.",
        "The previous refresh record is unavailable. If you have checked the installed app and its expiration, acknowledging this attempt clears the safety lock only. It does not confirm renewal or start another installation. Automatic refresh stays paused until a separate manual refresh is verified.":
            "The record of an earlier refresh is missing. If you checked your apps and their expiration dates, you can confirm that here. Nothing is installed again. Automatic refresh stays paused until a refresh that you start is confirmed.",
        "Profile renewal verified":
            "Refreshed and confirmed",
        "Installed host profile expiration advanced":
            "Refreshed and confirmed",
        "Profile-only renewal verified":
            "Refreshed and confirmed",
        "Installed; expiration unchanged":
            "Installed, but the expiration date is the same",
        "Renewal not confirmed":
            "Not confirmed",
        "The expected profiles were found on the device, and the effective validity of every attempted target increased. This does not guarantee future app launch or certificate trust.":
            "This device confirmed the new expiration dates.",
        "The installed host profile expiration advanced. Other attempted targets, if any, passed profile-store verification. This does not establish the host certificate lifetime or guarantee future app launch or certificate trust.":
            "This device confirmed the new expiration dates.",
        "Profile-store expiration advanced while observed profile constraints were kept unchanged. Preservation-mode targets were not re-signed or replaced. This does not verify which profiles the app or its extensions use, future launch, or Keychain access.":
            "This device confirmed the new expiration dates.",
        "Installation was acknowledged and the expected profiles were found, but expiration did not advance for every target. An imported profile may need renewal by its issuer.":
            "The apps were installed, but not every expiration date is later than before.",
        "Installation was acknowledged, but renewed validity could not be confirmed. The operation will not be repeated automatically.":
            "The apps were installed, but their new expiration dates could not be confirmed. Nothing is repeated by itself.",
        "Installation was acknowledged, but the observed profiles or validity did not match the expected result. The operation will not be repeated automatically.":
            "The apps were installed, but the dates on this device are not the expected ones. Nothing is repeated by itself.",
        "Installation was requested, but its result could not be confirmed. The operation will not be repeated automatically. Review device status before another action.":
            "The installation was requested, but its result is not known. Check your apps and their expiration dates first. Nothing is repeated by itself.",
        "The refresh result lacks the evidence needed to confirm renewed validity. Installation is not assumed and the operation will not be repeated automatically.":
            "The result of this refresh could not be confirmed. Nothing is repeated by itself.",
        // V3_PLAIN_SIGN_IN_V1: a sign-in, the storage that LiveContainer and SideStore share, and sources.
        "Apple authentication succeeded, but the local credential save could not be confirmed.":
            "Apple accepted the sign-in, but it is not known whether it was saved on this device.",
        "Apple authentication succeeded, but the sign-in credentials could not be saved on this device.":
            "Apple accepted the sign-in, but it could not be saved on this device.",
        "Authentication succeeded, but SideStore could not confirm that account and team activation was saved.":
            "Apple accepted the sign-in, but SideStore could not confirm that your account was saved.",
        "Authentication succeeded, but provisioning could not save the account or certificate on this device.":
            "Apple accepted the sign-in, but the account or the certificate could not be saved on this device.",
        "Reload Account & Signing before continuing. Keep the authenticated account and certificate; do not repeat Apple resource creation to repair local storage.":
            "Reload Account & Signing before you go on. Stay signed in, and do not create a new certificate.",
        "SideStore cannot safely accept another state-changing request yet.":
            "SideStore is still busy with earlier requests.",
        "SideStore could not start sign-in because it cannot safely reserve a response slot yet.":
            "The sign-in could not start, because SideStore is still busy with earlier requests.",
        "SideStore could not start the provisioning retry because it could not reserve a safe response slot.":
            "This could not start, because SideStore is still busy with earlier requests.",
        "Wait for SideStore to release earlier request results, reload status, then try again.":
            "Wait a moment, reload the status, then try again.",
        "Wait for SideStore to release earlier request results, check the current state, then retry this action.":
            "Wait a moment and check what has already changed, then try again.",
        "Wait for SideStore to release earlier request results, reload account status, then try again. No Apple credentials were submitted.":
            "Nothing was sent to Apple. Wait a moment, reload the status, then try again.",
        "SideStore did not start this sign-in attempt, so Apple authentication was not submitted.":
            "SideStore did not start this sign-in, so nothing was sent to Apple.",
        "Resolve the displayed prerequisite, then start sign-in again.":
            "Wait a moment, then start the sign-in again. If this continues, close LiveContainer completely and open it again.",
        "SideStore did not start the provisioning retry; the saved authentication session was not changed by this request.":
            "SideStore did not start this step. Your sign-in was not changed by it.",
        "Retry provisioning when the displayed prerequisite is ready.":
            "Wait a moment, then try this step again.",
        "SideStore could not encode its service response.":
            "SideStore could not send its answer to LiveContainer.",
        "SideStore could not encode the response for this request.":
            "SideStore could not send its answer to LiveContainer.",
        "Copy Diagnostics and report that the service could not encode its response. Repeating the same request will not help.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "Copy Diagnostics and report that the service reply exceeded the transfer limit. Repeating the same request will fail again.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "Copy Diagnostics and report the service reply-encoding failure. Repeating the same request will not fix it.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "The same request cannot fix this reply-encoding failure. Copy Diagnostics and report that the service could not encode its response.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "The service reply exceeded the transfer limit. Copy Diagnostics and report this response-size issue; repeating the same request will fail again.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "SideStore produced a response that is too large to transfer.":
            "The answer of SideStore is too large for LiveContainer.",
        "The connection to the embedded SideStore service was interrupted or unavailable.":
            "LiveContainer lost the connection to SideStore, or could not make one.",
        "The SideStore process has not finished preparing its service.":
            "SideStore has not finished starting yet.",
        "Check available storage and access to LiveContainer's shared App Group container. Keep existing data intact and copy diagnostics if preparation still fails.":
            "Check that this device has free storage, then open LiveContainer again. Do not delete any data. If this continues, tap Copy Diagnostics.",
        "LiveContainer could not create access to its internal shared SideStore folder. Check that the App Group container is available; copy diagnostics if the folder still cannot be accessed.":
            "LiveContainer could not open the folder that it shares with SideStore. Close LiveContainer completely and open it again. If this continues, tap Copy Diagnostics.",
        "LiveContainer could not open the shared store that its refresh state and the embedded SideStore service both use.":
            "LiveContainer could not open the storage that it shares with SideStore.",
        "SideStore could not start because its data bookmark could not be created.":
            "SideStore could not start, because LiveContainer could not open its data folder for it.",
        "Keep changes paused. Check that the combined app can access its shared App Group; copy Diagnostics for support. Clearing a record cannot repair unavailable storage.":
            "Do not install or refresh anything now. Close LiveContainer completely and open it again. If this continues, tap Copy Diagnostics and report this problem.",
        "Your response could not be delivered to the embedded service through the secure channel, so it was never sent to Apple. This is not an authentication failure.":
            "Your answer could not be passed on to SideStore, so it was never sent to Apple. Your password or code is not the problem.",
        "Your response never left this device, so no Apple password was sent. Re-sign or reinstall LiveContainer so its embedded service shares the app's secure storage group, then submit the response again.":
            "Nothing left this device. Install LiveContainer again over the present one, with the tool you used before. Do not delete it first. Then sign in again.",
        "Reload the source catalog. If it continues, copy the safe diagnostics.":
            "Reload the source. If this continues, tap Copy Diagnostics.",
        "Reload the catalog. If it continues, copy the safe diagnostics.":
            "Reload the list of apps. If this continues, tap Copy Diagnostics.",
        "SideStore returned an unreadable response while loading the source catalog.":
            "LiveContainer could not read SideStore's answer about this source.",
        "The SideStore service did not answer while loading this source catalog.":
            "SideStore did not answer while it was loading this source.",
        "The SideStore service is not ready to load this source yet.":
            "SideStore is not ready to load this source yet.",
        "The connection to the SideStore service was interrupted while loading the source.":
            "The connection to SideStore broke off while this source was loading.",
        "Wait for the SideStore service to become available, then reload the source.":
            "Wait a moment until SideStore is ready, then reload the source.",
        "SideStore could not update its own known-source safety list.":
            "SideStore could not load its own list of known sources.",
        "SideStore could not read its own known-source safety list.":
            "SideStore could not read its own list of known sources.",
        "Check the network, then retry from Sources. This error came from SideStore's known-source safety list, not the URL you entered.":
            "The address you entered is not the problem. Check your internet connection, then try again under Sources.",
        "Try again later. If SideStore keeps receiving unreadable safety-list data, copy Diagnostics and report it.":
            "Try again later. If this continues, tap Copy Diagnostics and report this problem.",
        "The configured Anisette server returned an unsuccessful response.":
            "The Anisette server answered with an error.",
        "Choose another configured Anisette server or report that its response could not be read.":
            "Choose another Anisette server. SideStore cannot read the answer of this one.",
        "The exact Anisette synchronization cause could not be safely identified. Check the configured server and copy Diagnostics.":
            "The exact cause is not known. Check your Anisette server. If this continues, tap Copy Diagnostics.",
        "Open Certificates and review the active certificate and provisioning profile.":
            "Open Certificates and check which certificate is in use.",
        "A required provisioning profile is not available for this app.":
            "Apple's permission file for this app is missing.",
        "The requested provisioning profile was unavailable. Keep the diagnostics before trying the install again.":
            "Try the installation again. If this continues, tap Copy Diagnostics.",
        "Apps with extensions may need multiple App IDs. Check App IDs for the selected team and retry when capacity is available. Repeating the install immediately or changing certificates will not free an App ID slot.":
            "An app with extensions can need several App IDs. With a free Apple account, each one is free again after 7 days. Trying again at once or changing certificates does not help.",
        "Check the network used by this request, then retry when the connection is stable. If a device operation still fails, run Connection Check.":
            "Check your internet connection, then try again. If this continues, run Connection Check.",
        "SideStore could not complete account authentication.":
            "SideStore could not finish the sign-in.",
        "Apple sign-in succeeded, but device provisioning did not complete.":
            "You are signed in, but this device is not completely set up yet.",
        "The sign-in attempt did not complete. SideStore reports authentication, but device provisioning is incomplete.":
            "This sign-in did not finish. You are signed in, but this device is not completely set up yet.",
        "The sign-in attempt timed out. SideStore reports authentication, but device provisioning is incomplete.":
            "This sign-in took too long. You are signed in, but this device is not completely set up yet.",
        "The sign-in attempt was cancelled. SideStore reports authentication, but device provisioning is incomplete.":
            "This sign-in was cancelled. You are signed in, but this device is not completely set up yet.",
        "The sign-in result remains unconfirmed. SideStore reports authentication, but device provisioning is incomplete.":
            "The result of this sign-in is not confirmed. You are signed in, but this device is not completely set up yet.",
        "The verification session expired. SideStore reports authentication, but device provisioning is incomplete.":
            "The time for the verification code is over. You are signed in, but this device is not completely set up yet.",
        "Apple ID sign-in succeeded, but provisioning did not finish before the session timed out.":
            "You are signed in, but setting up this device took too long.",
        "Apple ID signed in successfully. SideStore is still finishing provisioning.":
            "You are signed in. SideStore is still setting up this device.",
        "SideStore could not confirm the provisioning result.":
            "SideStore could not confirm that this device is completely set up.",
        "Apple ID is signed in, but SideStore could not confirm the provisioning result.":
            "You are signed in, but SideStore could not confirm that this device is completely set up.",
        "Another sign-in or provisioning attempt is already active.":
            "Another sign-in is already running.",
        "Another sign-in or provisioning attempt is still active. Wait for it to finish, then reload status before retrying provisioning.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "Another sign-in or provisioning attempt is already active. Reload status after it finishes before retrying.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "Another sign-in or provisioning attempt is still active. Wait for it to finish, then reload status.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "Another Apple sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "another sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "Apple ID is signed in, but another sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status.":
            "You are signed in, but another sign-in is running. Wait until it has finished, then reload the status.",
        "Apple ID is signed in. Another sign-in or provisioning session is active; wait for it to finish before starting another account action.":
            "You are signed in, but another sign-in is running. Wait until it has finished, then reload the status.",
        "SideStore could not confirm the sign-in result. Cancel the unconfirmed session before starting another attempt.":
            "It is not known whether this sign-in worked. Cancel it before you start another one.",
        "SideStore confirmed account status but could not confirm whether this sign-in attempt finished. Cancel the unconfirmed session before starting another attempt.":
            "It is not known whether this sign-in worked. Cancel it before you start another one.",
        "Apple ID is signed in, but SideStore could not confirm the current verification or provisioning response. Cancel the unconfirmed session before starting another attempt.":
            "You are signed in, but the last step is not confirmed. Cancel this sign-in before you start another one.",
        "Cancel the unconfirmed sign-in before retrying provisioning.":
            "First cancel the sign-in whose result is not confirmed.",
        "SideStore no longer has the active sign-in session.":
            "This sign-in is no longer open.",
        "SideStore no longer has the active sign-in session. The current account and provisioning state could not be confirmed. Reload status before continuing.":
            "This sign-in is no longer open, and it is not known whether you are signed in. Reload the status before you go on.",
        "SideStore no longer has the active sign-in session and could not confirm the account state. Reload status before starting a new sign-in.":
            "This sign-in is no longer open, and it is not known whether you are signed in. Reload the status before you go on.",
        "The saved provisioning session is no longer available. Open Account & Signing to sign in again before retrying setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "The saved provisioning session is no longer available. Open Account & Signing to reauthenticate before retrying setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "Apple ID is signed in, but the saved provisioning session is unavailable. Open Account & Signing to sign in again before retrying setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "Apple ID is signed in, but the saved provisioning session is unavailable. Sign in again with the same Apple ID to finish setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "Signed in successfully, but SideStore could not reuse the saved Apple session to retry provisioning. Sign in again with this Apple ID before retrying setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "Retry Provisioning could not be confirmed. Your last confirmed state is still signed in. Reload status, then try again.":
            "The last known state is that you are signed in. Reload the status, then try again.",
        "The provisioning retry could not be started, and SideStore could not confirm the account state. Check Account & Signing, then reload status.":
            "This could not start, and it is not known whether you are signed in. Check Account & Signing, then reload the status.",
    ]
    private static func translatedProse(_ value: String, language: V3AppLanguage, bundle: Bundle, depth: Int) -> String? {
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
        guard depth < 8 else { return nil }
        let displayKey = displayAliases[value] ?? value
        if let exact = selectedString(displayKey, language: language, bundle: bundle) { return exact }
        let marker = "\nError ID: "
        if let range = value.range(of: marker, options: .backwards) {
            let suffix = String(value[range.upperBound...])
            let identifier = String(suffix.prefix { !$0.isWhitespace })
            if identifier.range(of: "^[A-Za-z0-9][A-Za-z0-9._:-]*$", options: .regularExpression) != nil {
                let message = translatedProse(String(value[..<range.lowerBound]), language: language, bundle: bundle, depth: depth + 1)
                    ?? unavailableDetails(language: language, bundle: bundle)
                let label = selectedString("Error ID:", language: language, bundle: bundle)
                    ?? ["ru": "ID ошибки:", "en": "Error ID:", "he": "מזהה שגיאה:", "zh-Hans": "错误 ID：", "zh-Hant": "錯誤 ID："][language.rawValue]!
                let isolated = language.isRightToLeft ? "\u{2066}\(identifier)\u{2069}" : identifier
                let remainder = String(suffix.dropFirst(identifier.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                return message + "\n" + label + " " + isolated
                    + (remainder.isEmpty ? "" : "\n" + (translatedProse(remainder, language: language, bundle: bundle, depth: depth + 1)
                        ?? unavailableDetails(language: language, bundle: bundle)))
            }
        }

        // Lines that all have their own words are sentences of their own. A format could take the end of one and
        // the next line together for a name, and then nothing was left to show.
        if value.contains("\n") {
            let lines = value.components(separatedBy: "\n").map {
                translatedProse($0, language: language, bundle: bundle, depth: depth + 1)
            }
            if !lines.contains(where: { $0 == nil }) { return lines.compactMap { $0 }.joined(separator: "\n") }
        }
        for format in displayFormats {
            guard let regex = format.regex,
                  let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  let localized = selectedString(format.key, language: language, bundle: bundle) else { continue }
            var arguments: [CVarArg] = []
            for index in format.localizeArguments.indices {
                guard let range = Range(match.range(at: index + 1), in: value) else { return nil }
                let raw = String(value[range])
                if format.integerArguments[index] {
                    guard let number = Int64(raw) else { return nil }
                    arguments.append(number)
                } else if format.localizeArguments[index] {
                    let displayKey = ["interval": "Every six hours", "daily": "Daily", "weekly": "Weekly"][raw] ?? raw
                    guard let translated = translatedProse(displayKey, language: language, bundle: bundle, depth: depth + 1) else { return nil }
                    arguments.append(translated)
                } else {
                    // Only reviewed opaque names, paths, addresses and IDs use this branch.
                    arguments.append(raw)
                }
            }
            return String(format: localized, locale: Locale(identifier: language.rawValue), arguments: arguments)
        }
        if value.contains("\n") {
            let parts = value.components(separatedBy: "\n")
            var localized: [String] = []
            for part in parts {
                localized.append(translatedProse(part, language: language, bundle: bundle, depth: depth + 1)
                    ?? unavailableDetails(language: language, bundle: bundle))
            }
            return localized.joined(separator: "\n")
        }
        return nil
    }

}

// Explicit reviewed display formats. Opaque arguments are inserted unchanged.
// This adapter never rewrites the underlying error, clipboard or protocol payload.
extension V3Localization {
    private struct DisplayFormat {
        let key: String
        let regex: NSRegularExpression?
        let localizeArguments: [Bool]
        let integerArguments: [Bool]
    }
    private static let displayFormats: [DisplayFormat] = [
        DisplayFormat(key: "Scheduled refresh enabled (%@), next expected %@", regex: try? NSRegularExpression(pattern: "^Scheduled refresh enabled \\((.+?)\\), next expected (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true, false], integerArguments: [false, false]),
        DisplayFormat(key: "A network connection was unavailable during %@.", regex: try? NSRegularExpression(pattern: "^A\\ network\\ connection\\ was\\ unavailable\\ during\\ (.+?)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "A previous %@ has an unresolved result", regex: try? NSRegularExpression(pattern: "^A\\ previous\\ (.+?)\\ has\\ an\\ unresolved\\ result$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "A previous %@ may still be running", regex: try? NSRegularExpression(pattern: "^A\\ previous\\ (.+?)\\ may\\ still\\ be\\ running$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Apple's developer service reported an error %@.", regex: try? NSRegularExpression(pattern: "^Apple's\\ developer\\ service\\ reported\\ an\\ error\\ (.+?)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Auto Refresh: %@", regex: try? NSRegularExpression(pattern: "^Auto\\ Refresh:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Cannot move directory %@ inside itself at %@", regex: try? NSRegularExpression(pattern: "^Cannot\\ move\\ directory\\ (.+?)\\ inside\\ itself\\ at\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [false, false]),
        DisplayFormat(key: "Check %@/mount_status for mounting status.", regex: try? NSRegularExpression(pattern: "^Check\\ (.+?)/mount_status\\ for\\ mounting\\ status\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Contacting JitStreamer-EB server at %@...", regex: try? NSRegularExpression(pattern: "^Contacting\\ JitStreamer\\-EB\\ server\\ at\\ (.+?)\\.\\.\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Contacting SideJITServer at %@...", regex: try? NSRegularExpression(pattern: "^Contacting\\ SideJITServer\\ at\\ (.+?)\\.\\.\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Destination already exists: %@. Delete or rename this file/folder to continue.", regex: try? NSRegularExpression(pattern: "^Destination\\ already\\ exists:\\ (.+?)\\.\\ Delete\\ or\\ rename\\ this\\ file/folder\\ to\\ continue\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Destination parent directory does not exist: %@", regex: try? NSRegularExpression(pattern: "^Destination\\ parent\\ directory\\ does\\ not\\ exist:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Destination parent is not a directory: %@", regex: try? NSRegularExpression(pattern: "^Destination\\ parent\\ is\\ not\\ a\\ directory:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Destination parent is not writable: %@", regex: try? NSRegularExpression(pattern: "^Destination\\ parent\\ is\\ not\\ writable:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Duplicate destination URL in move list: %@", regex: try? NSRegularExpression(pattern: "^Duplicate\\ destination\\ URL\\ in\\ move\\ list:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Duplicate source URL in move list: %@", regex: try? NSRegularExpression(pattern: "^Duplicate\\ source\\ URL\\ in\\ move\\ list:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Error ID: %@", regex: try? NSRegularExpression(pattern: "^Error ID: ([A-Za-z0-9][A-Za-z0-9._:-]*)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Failed to contact JitStreamer-EB server: %@", regex: try? NSRegularExpression(pattern: "^Failed\\ to\\ contact\\ JitStreamer\\-EB\\ server:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Failed to contact SideJITServer: %@", regex: try? NSRegularExpression(pattern: "^Failed\\ to\\ contact\\ SideJITServer:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Failed to move %@ to %@. %@", regex: try? NSRegularExpression(pattern: "^Failed\\ to\\ move\\ (.+?)\\ to\\ (.+?)\\.\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false, true], integerArguments: [false, false, false]),
        DisplayFormat(key: "Failed to read file: %@", regex: try? NSRegularExpression(pattern: "^Failed\\ to\\ read\\ file:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Failed to resolve shared IPA bookmark: %@", regex: try? NSRegularExpression(pattern: "^Failed\\ to\\ resolve\\ shared\\ IPA\\ bookmark:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "HTTP Error: %@", regex: try? NSRegularExpression(pattern: "^HTTP\\ Error:\\ (\\d+)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "HTTP %@", regex: try? NSRegularExpression(pattern: "^HTTP\\ (\\d+)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Imported account for %@. Sign in with its Apple password to finish.", regex: try? NSRegularExpression(pattern: "^Imported\\ account\\ for\\ (.+?)\\.\\ Sign\\ in\\ with\\ its\\ Apple\\ password\\ to\\ finish\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Network error during the %@ operation.", regex: try? NSRegularExpression(pattern: "^Network\\ error\\ during\\ the\\ (.+?)\\ operation\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "On This Device (%@)", regex: try? NSRegularExpression(pattern: "^On\\ This\\ Device\\ \\((\\d+)\\)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Protection: %@", regex: try? NSRegularExpression(pattern: "^Protection:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Provisioning Profiles (%@)", regex: try? NSRegularExpression(pattern: "^Provisioning\\ Profiles\\ \\((\\d+)\\)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Reachable (HTTP %@).", regex: try? NSRegularExpression(pattern: "^Reachable\\ \\(HTTP\\ (\\d+)\\)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Recover %@", regex: try? NSRegularExpression(pattern: "^Recover\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Refresh completed for the verified app targets; %lld running app(s) were skipped.", regex: try? NSRegularExpression(pattern: "^Refresh\\ completed\\ for\\ the\\ verified\\ app\\ targets;\\ (\\d+)\\ running\\ app\\(s\\)\\ were\\ skipped\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "Refresh completed. Results for this run were verified; %lld running app(s) were skipped.", regex: try? NSRegularExpression(pattern: "^Refresh\\ completed\\.\\ Results\\ for\\ this\\ run\\ were\\ verified;\\ (\\d+)\\ running\\ app\\(s\\)\\ were\\ skipped\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "This device confirmed the new expiration dates. Apps that were open were left out: %lld.", regex: try? NSRegularExpression(pattern: "^Profile\\ renewal\\ was\\ verified\\ for\\ the\\ attempted\\ targets;\\ (\\d+)\\ running\\ app\\(s\\)\\ were\\ skipped\\.\\ Future\\ launch\\ and\\ certificate\\ trust\\ are\\ not\\ guaranteed\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "The refresh hold was cleared after your device check. Recovered run state: %@. No installation was repeated.", regex: try? NSRegularExpression(pattern: "^The\\ refresh\\ hold\\ was\\ cleared\\ after\\ your\\ device\\ check\\.\\ Recovered\\ run\\ state:\\ (.+?)\\.\\ No\\ installation\\ was\\ repeated\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "You checked this device yourself after a refresh with an unclear result. This does not prove a renewal, and nothing was installed again.", regex: try? NSRegularExpression(pattern: "^The\\ user\\ (?:checked\\ device\\ status\\ for\\ marked\\ run\\ [^\\ ]+,\\ but\\ its\\ terminal\\ record\\ was\\ unavailable|acknowledged\\ marked\\ run\\ [^\\ ]+\\ after\\ checking\\ device\\ status)\\.\\ This\\ is\\ not\\ verified\\ renewal;\\ no\\ installation\\ was\\ repeated\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [], integerArguments: []),
        DisplayFormat(key: "The refresh stopped at this step: %@. The exact cause is not known.", regex: try? NSRegularExpression(pattern: "^Refresh\\ failed\\ during\\ (.+?),\\ but\\ no\\ safe\\ underlying\\ cause\\ was\\ available\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Refresh: %@", regex: try? NSRegularExpression(pattern: "^Refresh:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Scheduled refresh enabled (%@)", regex: try? NSRegularExpression(pattern: "^Scheduled\\ refresh\\ enabled\\ \\((.+?)\\)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Servers (%@)", regex: try? NSRegularExpression(pattern: "^Servers\\ \\((\\d+)\\)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "SideStore could not %@ in time while %@.", regex: try? NSRegularExpression(pattern: "^SideStore\\ could\\ not\\ (.+?)\\ in\\ time\\ while\\ (.+?)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true, true], integerArguments: [false, false]),
        DisplayFormat(key: "SideStore could not start or complete the requested %@ action.", regex: try? NSRegularExpression(pattern: "^SideStore\\ could\\ not\\ start\\ or\\ complete\\ the\\ requested\\ (.+?)\\ action\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "SideStore could not start or finish this action: %@. The exact cause is not known.", regex: try? NSRegularExpression(pattern: "^SideStore\\ could\\ not\\ start\\ or\\ complete\\ the\\ requested\\ (.+?)\\ action\\.\\ The\\ exact\\ underlying\\ cause\\ could\\ not\\ be\\ safely\\ identified\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "SideStore refresh intent type was not found: %@", regex: try? NSRegularExpression(pattern: "^SideStore\\ refresh\\ intent\\ type\\ was\\ not\\ found:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "SideStore type is not an AppIntent: %@", regex: try? NSRegularExpression(pattern: "^SideStore\\ type\\ is\\ not\\ an\\ AppIntent:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Source URL is invalid: %@", regex: try? NSRegularExpression(pattern: "^Source\\ URL\\ is\\ invalid:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Source and destination are the same: %@", regex: try? NSRegularExpression(pattern: "^Source\\ and\\ destination\\ are\\ the\\ same:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Source does not exist: %@", regex: try? NSRegularExpression(pattern: "^Source\\ does\\ not\\ exist:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Source is not reachable: %@. %@", regex: try? NSRegularExpression(pattern: "^Source\\ is\\ not\\ reachable:\\ (.+?)\\.\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, true], integerArguments: [false, false]),
        DisplayFormat(key: "Source parent is not writable: : %@", regex: try? NSRegularExpression(pattern: "^Source\\ parent\\ is\\ not\\ writable:\\ :\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Sources (%@)", regex: try? NSRegularExpression(pattern: "^Sources\\ \\((\\d+)\\)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "The network connection was lost during %@.", regex: try? NSRegularExpression(pattern: "^The\\ network\\ connection\\ was\\ lost\\ during\\ (.+?)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The network request timed out during %@.", regex: try? NSRegularExpression(pattern: "^The\\ network\\ request\\ timed\\ out\\ during\\ (.+?)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The operation could not start. %@", regex: try? NSRegularExpression(pattern: "^The\\ operation\\ could\\ not\\ start\\.\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The retry could not be confirmed as started. The previous operation may still be active. Previous attempt: %@", regex: try? NSRegularExpression(pattern: "^The\\ retry\\ could\\ not\\ be\\ confirmed\\ as\\ started\\.\\ The\\ previous\\ operation\\ may\\ still\\ be\\ active\\.\\ Previous\\ attempt:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The retry could not start because another SideStore operation is still active. Previous attempt: %@", regex: try? NSRegularExpression(pattern: "^The\\ retry\\ could\\ not\\ start\\ because\\ another\\ SideStore\\ operation\\ is\\ still\\ active\\.\\ Previous\\ attempt:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The retry could not start, so the app operation did not run. Previous attempt: %@", regex: try? NSRegularExpression(pattern: "^The\\ retry\\ could\\ not\\ start,\\ so\\ the\\ app\\ operation\\ did\\ not\\ run\\.\\ Previous\\ attempt:\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The retry could not start. %@", regex: try? NSRegularExpression(pattern: "^The\\ retry\\ could\\ not\\ start\\.\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The sign-in attempt could not be confirmed. SideStore confirms no account is currently signed in. %@", regex: try? NSRegularExpression(pattern: "^The\\ sign\\-in\\ attempt\\ could\\ not\\ be\\ confirmed\\.\\ SideStore\\ confirms\\ no\\ account\\ is\\ currently\\ signed\\ in\\.\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The sign-in attempt could not be confirmed. SideStore could not confirm whether sign-in completed. %@", regex: try? NSRegularExpression(pattern: "^The\\ sign\\-in\\ attempt\\ could\\ not\\ be\\ confirmed\\.\\ SideStore\\ could\\ not\\ confirm\\ whether\\ sign\\-in\\ completed\\.\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The sign-in attempt could not be confirmed. SideStore currently reports an account as signed in. %@", regex: try? NSRegularExpression(pattern: "^The\\ sign\\-in\\ attempt\\ could\\ not\\ be\\ confirmed\\.\\ SideStore\\ currently\\ reports\\ an\\ account\\ as\\ signed\\ in\\.\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        // After the messages above: they may end with this one, and the first pattern that fits is used.
        DisplayFormat(key: "This request was cancelled: %@. It may already have taken effect, so check before you try again.", regex: try? NSRegularExpression(pattern: "^The\\ (.+?)\\ request\\ was\\ cancelled\\.\\ Its\\ result\\ may\\ need\\ reconciliation\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "Unknown (last known: %@)", regex: try? NSRegularExpression(pattern: "^Unknown\\ \\(last\\ known:\\ (.+?)\\)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "What happened: SideStore could not reach the configured Anisette server.\nWhat you can do: Check its address and your network, then try again. This does not show that LocalDevVPN is unavailable.\n%@", regex: try? NSRegularExpression(pattern: "^What\\ happened:\\ SideStore\\ could\\ not\\ reach\\ the\\ configured\\ Anisette\\ server\\.\\\nWhat\\ you\\ can\\ do:\\ Check\\ its\\ address\\ and\\ your\\ network,\\ then\\ try\\ again\\.\\ This\\ does\\ not\\ show\\ that\\ LocalDevVPN\\ is\\ unavailable\\.\\\n(.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "What happened: The Anisette Servers request was cancelled.\nWhat you can do: Reopen Anisette Servers to check the current state before trying again.\n%@", regex: try? NSRegularExpression(pattern: "^What\\ happened:\\ The\\ Anisette\\ Servers\\ request\\ was\\ cancelled\\.\\\nWhat\\ you\\ can\\ do:\\ Reopen\\ Anisette\\ Servers\\ to\\ check\\ the\\ current\\ state\\ before\\ trying\\ again\\.\\\n(.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "\"%@\" is not added. Add it, then the operation retries automatically.", regex: try? NSRegularExpression(pattern: "^\"(.+?)\"\\ is\\ not\\ added\\.\\ Add\\ it,\\ then\\ the\\ operation\\ retries\\ automatically\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "This needs %lld new App IDs.", regex: try? NSRegularExpression(pattern: "^This\\ needs\\ (\\d+)\\ new\\ App\\ IDs\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "Your Apple account has %lld left.", regex: try? NSRegularExpression(pattern: "^Your\\ Apple\\ account\\ has\\ (\\d+)\\ left\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "Your Apple account has at most %lld left.", regex: try? NSRegularExpression(pattern: "^Your\\ Apple\\ account\\ has\\ at\\ most\\ (\\d+)\\ left\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "Not enough App IDs: %lld needed, %lld left. With a free Apple account, each one is free again after 7 days.", regex: try? NSRegularExpression(pattern: "^Not\\ enough\\ App\\ IDs:\\ (\\d+)\\ needed,\\ (\\d+)\\ left\\.\\ With\\ a\\ free\\ Apple\\ account,\\ each\\ one\\ is\\ free\\ again\\ after\\ 7\\ days\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [true, true]),
        DisplayFormat(key: "Active apps: %lld of %lld", regex: try? NSRegularExpression(pattern: "^Active\\ apps:\\ (\\d+)\\ of\\ (\\d+)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [true, true]),
        DisplayFormat(key: "Active apps: %lld", regex: try? NSRegularExpression(pattern: "^Active\\ apps:\\ (\\d+)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "%@ may be from an earlier version", regex: try? NSRegularExpression(pattern: "^(LiveContainer\\d)\\ may\\ be\\ from\\ an\\ earlier\\ version$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Open %@ once", regex: try? NSRegularExpression(pattern: "^Open\\ (LiveContainer\\d)\\ once$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Look at %@ in Settings, under Multiple LiveContainers. A copy from an earlier version can disturb automatic refresh.", regex: try? NSRegularExpression(pattern: "^Look\\ at\\ (LiveContainer\\d)\\ in\\ Settings,\\ under\\ Multiple\\ LiveContainers\\.\\ A\\ copy\\ from\\ an\\ earlier\\ version\\ can\\ disturb\\ automatic\\ refresh\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Move %@ earlier", regex: try? NSRegularExpression(pattern: "^Move\\ (.+?)\\ earlier$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Move %@ later", regex: try? NSRegularExpression(pattern: "^Move\\ (.+?)\\ later$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "%lld selected", regex: try? NSRegularExpression(pattern: "^(\\d+)\\ selected$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "%lld apps", regex: try? NSRegularExpression(pattern: "^(\\d+)\\ apps$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "Install %@", regex: try? NSRegularExpression(pattern: "^Install\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Update %@", regex: try? NSRegularExpression(pattern: "^Update\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Back up %@", regex: try? NSRegularExpression(pattern: "^Back\\ up\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Restore %@", regex: try? NSRegularExpression(pattern: "^Restore\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Enable JIT for %@", regex: try? NSRegularExpression(pattern: "^Enable\\ JIT\\ for\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Remove %@ from library and erase its backups", regex: try? NSRegularExpression(pattern: "^Remove\\ (.+?)\\ from\\ library\\ and\\ erase\\ its\\ backups$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Delete %@ and erase its data and backups", regex: try? NSRegularExpression(pattern: "^Delete\\ (.+?)\\ and\\ erase\\ its\\ data\\ and\\ backups$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Refresh %@", regex: try? NSRegularExpression(pattern: "^Refresh\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "%@ completed successfully.", regex: try? NSRegularExpression(pattern: "^(.+?)\\ completed\\ successfully\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The portal holds certificates that block provisioning for a %@ team. Keep the existing certificates or revoke the selected ones.", regex: try? NSRegularExpression(pattern: "^The\\ portal\\ holds\\ certificates\\ that\\ block\\ provisioning\\ for\\ a\\ (.+?)\\ team\\.\\ Keep\\ the\\ existing\\ certificates\\ or\\ revoke\\ the\\ selected\\ ones\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The installed LiveContainer app needs to be refreshed with the active signing certificate (%@). Finish sign-in, then run Refresh All or Test Refresh in Setup Assistant. Sign-in alone does not re-sign the installed app.", regex: try? NSRegularExpression(pattern: "^The\\ installed\\ LiveContainer\\ app\\ needs\\ to\\ be\\ refreshed\\ with\\ the\\ active\\ signing\\ certificate\\ \\((.+?)\\)\\.\\ Finish\\ sign\\-in,\\ then\\ run\\ Refresh\\ All\\ or\\ Test\\ Refresh\\ in\\ Setup\\ Assistant\\.\\ Sign\\-in\\ alone\\ does\\ not\\ re\\-sign\\ the\\ installed\\ app\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
        DisplayFormat(key: "The app reports %@ but the active signing identity expects %@. Proceed anyway?", regex: try? NSRegularExpression(pattern: "^The\\ app\\ reports\\ (.+?)\\ but\\ the\\ active\\ signing\\ identity\\ expects\\ (.+?)\\.\\ Proceed\\ anyway\\?$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [false, false]),
        DisplayFormat(key: "%@ requests %lld permission(s):\n%@", regex: try? NSRegularExpression(pattern: "^(.+?)\\ requests\\ ([0-9]+)\\ permission\\(s\\):\\\n(.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false, false], integerArguments: [false, true, false]),
        DisplayFormat(key: "%@ contains %lld extension(s). Keep them using the main app's profile or register an App ID for each, or choose which to remove.", regex: try? NSRegularExpression(pattern: "^(.+?)\\ contains\\ ([0-9]+)\\ extension\\(s\\)\\.\\ Keep\\ them\\ using\\ the\\ main\\ app's\\ profile\\ or\\ register\\ an\\ App\\ ID\\ for\\ each,\\ or\\ choose\\ which\\ to\\ remove\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [false, true]),
        DisplayFormat(key: "%@ comes with %lld extension(s), for example a widget or a share button.\n\nIf you do not need them, tap Remove All. The app itself is still installed.\n\nTo keep them, tap one of the Keep All buttons. Keep All (Register Each Extension) needs one App ID for each of them, and a free Apple account gets only 10 App IDs in 7 days. The other button lets them share the App ID of the app. This is experimental and does not work with every extension.", regex: try? NSRegularExpression(pattern: "^(.+?)\\ contains\\ ([0-9]+)\\ extension\\(s\\)\\.\\ Experimental\\ ReuseMain\\ is\\ for\\ ordinary\\ apps\\ only,\\ not\\ host\\ self\\-install\\ or\\ self\\-refresh\\.\\ If\\ all\\ [0-9]+\\ extensions\\ pass\\ compatibility\\ checks,\\ ReuseMain\\ may\\ avoid\\ up\\ to\\ [0-9]+\\ additional\\ App\\ IDs\\.\\ If\\ any\\ extension\\ fails,\\ this\\ version\\ uses\\ separate\\ profiles\\ for\\ all\\ [0-9]+\\ extensions,\\ avoiding\\ 0\\ additional\\ App\\ IDs\\.\\ Existing\\ App\\ IDs\\ may\\ already\\ be\\ registered;\\ these\\ are\\ estimates,\\ not\\ measured\\ savings\\.\\ Separate\\ profiles\\ require\\ confirmation\\.\\ Extension\\ behavior\\ still\\ needs\\ device\\ validation\\.\\ You\\ can\\ also\\ register\\ each\\ extension\\ or\\ choose\\ which\\ to\\ remove\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [false, true]),
        DisplayFormat(key: "• %@: %@", regex: try? NSRegularExpression(pattern: "^•\\ ([A-Za-z0-9._-]+|\\[unrecognized\\ extension\\ identifier\\]):\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, true], integerArguments: [false, false]),
        DisplayFormat(key: "%@; %@", regex: try? NSRegularExpression(pattern: "^(extension\\ identifier\\ is\\ outside\\ its\\ container|main\\ signing\\ identity\\ is\\ unavailable|extension\\ application\\ identifier\\ does\\ not\\ match|debug\\ capability\\ differs|keychain\\ groups\\ differ|app\\ groups\\ differ|required\\ capabilities\\ differ|main\\ profile\\ has\\ expired|custom\\ entitlement\\ overrides\\ require\\ separate\\ profiles|compatibility\\ could\\ not\\ be\\ established);\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true, true], integerArguments: [false, false]),
        DisplayFormat(key: "Each of the %lld extension(s) gets its own App ID instead. This can use up to %lld App ID(s). Nothing is removed. If you cancel, nothing is installed.", regex: try? NSRegularExpression(pattern: "^This\\ version\\ falls\\ back\\ as\\ a\\ group:\\ all\\ ([0-9]+)\\ extensions\\ stay\\ installed\\ and\\ use\\ separate\\ profiles\\.\\ This\\ fallback\\ avoids\\ 0\\ additional\\ App\\ IDs\\ and\\ may\\ require\\ up\\ to\\ ([0-9]+)\\ separate\\ App\\ IDs\\ \\(some\\ may\\ already\\ exist\\)\\.\\ No\\ extension\\ is\\ removed\\ and\\ no\\ required\\ capability\\ is\\ discarded\\.\\ Continue\\ with\\ separate\\ provisioning\\?$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [true, true]),
        DisplayFormat(key: "Remove %@", regex: try? NSRegularExpression(pattern: "^Remove\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Download %@ %@", regex: try? NSRegularExpression(pattern: "^Download\\ (.+?)\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [false, false]),
        DisplayFormat(key: "This device is running iOS %@, but %@ requires iOS %@ or later.", regex: try? NSRegularExpression(pattern: "^This\\ device\\ is\\ running\\ iOS\\ (.+?),\\ but\\ (.+?)\\ requires\\ iOS\\ (.+?)\\ or\\ later\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false, false], integerArguments: [false, false, false]),
        DisplayFormat(key: "This device is running iOS %@, but %@ requires iOS %@ or earlier.", regex: try? NSRegularExpression(pattern: "^This\\ device\\ is\\ running\\ iOS\\ (.+?),\\ but\\ (.+?)\\ requires\\ iOS\\ (.+?)\\ or\\ earlier\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false, false], integerArguments: [false, false, false]),
        DisplayFormat(key: "This device is running iOS %@, but %@ does not support iOS %@.", regex: try? NSRegularExpression(pattern: "^This\\ device\\ is\\ running\\ iOS\\ (.+?),\\ but\\ (.+?)\\ does\\ not\\ support\\ iOS\\ (.+?)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false, false], integerArguments: [false, false, false]),
        DisplayFormat(key: "The app group %@ does not match the expected %@.", regex: try? NSRegularExpression(pattern: "^The\\ app\\ group\\ (.+?)\\ does\\ not\\ match\\ the\\ expected\\ (.+?)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [false, false]),
        DisplayFormat(key: "Use %@", regex: try? NSRegularExpression(pattern: "^Use\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Keep %@", regex: try? NSRegularExpression(pattern: "^Keep\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Would you like to add the source \"%@\"?", regex: try? NSRegularExpression(pattern: "^Would\\ you\\ like\\ to\\ add\\ the\\ source\\ \"(.+?)\"\\?$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
    ]
    private static func dynamicText(_ value: String, language: V3AppLanguage, bundle: Bundle, depth: Int) -> String {
        guard depth < 3 else { return value }
        for format in displayFormats {
            guard let regex = format.regex, let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { continue }
            let localized = string(format.key, language: language, bundle: bundle)
            guard localized != format.key else { continue }
            var arguments: [CVarArg] = []
            for index in format.localizeArguments.indices {
                guard let range = Range(match.range(at: index + 1), in: value) else { return value }
                let raw = String(value[range])
                if format.integerArguments[index] {
                    guard let count = Int64(raw) else { return value }
                    arguments.append(count)
                    continue
                }
                let argument: String
                if format.localizeArguments[index] {
                    let displayKey = ["interval": "Every six hours", "daily": "Daily", "weekly": "Weekly"][raw] ?? raw
                    let translated = string(displayKey, language: language, bundle: bundle)
                    argument = translated == displayKey ? dynamicText(displayKey, language: language, bundle: bundle, depth: depth + 1) : translated
                } else { argument = raw }
                arguments.append(argument)
            }
            return String(format: localized, locale: Locale(identifier: language.rawValue), arguments: arguments)
        }
        return value
    }
}


/// Deferred, app-authored presentation with a separate immutable diagnostic snapshot.
/// Locale changes never rewrite the underlying error or an already-captured copy payload.
struct V3DisplayMessage: LocalizedError, @unchecked Sendable {
    var errorDescription: String? { original }
    static func preserving(_ error: Error) -> Self {
        (error as? Self) ?? .raw(error.localizedDescription)
    }
    private enum Piece {
        case raw(String)
        case localized(String, [CVarArg])
        case diagnostic(String)
    }
    let original: String
    private let pieces: [Piece]
    static func raw(_ value: String) -> Self { Self(original: value, pieces: [.raw(value)]) }
    /// Arguments are opaque names/paths/numbers. Compose error prose as a .raw piece instead.
    static func localized(_ key: String, _ arguments: CVarArg...) -> Self {
        let format = V3Localization.string(key)
        let original = arguments.isEmpty ? format : String(format: format,
            locale: Locale(identifier: V3AppLanguage.selected.rawValue), arguments: arguments)
        return Self(original: original, pieces: [.localized(key, arguments)])
    }
    static func + (lhs: Self, rhs: Self) -> Self {
        Self(original: lhs.original + rhs.original, pieces: lhs.pieces + rhs.pieces)
    }
    func appendingDiagnostic(_ identifier: String) -> Self {
        Self(original: original + "\nError ID: " + identifier, pieces: pieces + [.diagnostic(identifier)])
    }
    func rendered(language: V3AppLanguage = .selected, bundle: Bundle = V3Localization.hostBundle) -> String {
        pieces.map { piece in
            switch piece {
            case .raw(let value): return V3Localization.prose(value, language: language, bundle: bundle)
            case .localized(let key, let arguments):
                let format = V3Localization.prose(key, language: language, bundle: bundle)
                return arguments.isEmpty ? format : String(format: format,
                    locale: Locale(identifier: language.rawValue), arguments: arguments)
            case .diagnostic(let identifier):
                return V3Localization.prose("\nError ID: " + identifier, language: language, bundle: bundle)
            }
        }.joined()
    }
}
