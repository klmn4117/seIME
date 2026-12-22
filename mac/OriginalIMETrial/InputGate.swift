// SPDX-License-Identifier: GPL-3.0-or-later
enum OriginalImeInputGate {
    enum Field: CaseIterable { case verifiedText, protected, unknown }
    enum SecureInput: CaseIterable { case inactive, active, unknown }

    // Keep Apple Terminal command entry literal even when the OS routes it to the IME.
    static func passesThroughUnconverted(bundleID: String?) -> Bool {
        bundleID == "com.apple.Terminal"
    }

    // InputMethodKit delivery is necessary but not proof that a field is ordinary.
    static func acceptsOSRoute(selectedJapanese: Bool, secureInput: SecureInput,
                               sessionMatches: Bool) -> Bool {
        selectedJapanese && secureInput == .inactive && sessionMatches
    }

    // Adapted from Meltype v1.8.0's focusedFieldIsSecure, with an explicit unknown
    // result rather than treating failures or arbitrary AX subroles as ordinary.
    enum SubroleEvidence { case standard, secure, unavailable, other }
    static func classifyAX(role: String?, subrole: SubroleEvidence) -> Field {
        if subrole == .secure { return .protected }
        guard subrole == .standard, role == "AXTextArea" || role == "AXTextField" else { return .unknown }
        return .verifiedText
    }

    static func acceptsRoutedTextRange(selectionValid: Bool, unicode: Bool,
                                       routeStillMatches: Bool, currentTicket: Bool) -> Bool {
        selectionValid && unicode && routeStillMatches && currentTicket
    }

    enum EditPermission: CaseIterable { case writable, notWritable, unavailable, unverified }

    // The ability to select text is not permission to replace it. Only an explicit
    // positive setter capability on the already classified text field is evidence.
    static func textEditPermission(value: EditPermission, selectedText: EditPermission) -> EditPermission {
        switch value {
        case .writable, .unavailable, .unverified: return value
        case .notWritable: return selectedText
        }
    }

    // Current field evidence from macOS, independent of app and window shape.
    static func acceptsFocusedEditingField(_ field: Field, editable: Bool, fieldOwnerMatches: Bool,
                                           focusStillMatches: Bool, secureInput: SecureInput) -> Bool {
        field == .verifiedText && editable && fieldOwnerMatches && focusStillMatches && secureInput == .inactive
    }

    // Web hosts may omit or reshape the element's ancestor chain. Require direct
    // positive field evidence from the approved, frontmost IMK host instead.
    static func acceptsDirectWebField(_ field: Field, editable: Bool, fieldOwnerMatches: Bool,
                                      focusStillMatches: Bool, approvedWebHost: Bool,
                                      secureInput: SecureInput) -> Bool {
        field == .verifiedText && editable && fieldOwnerMatches && focusStillMatches &&
            approvedWebHost && secureInput == .inactive
    }

    // Only for an already-proven editable, ordinary multiline field in a Web area.
    // This does not treat an AX error or a nonstandard window as positive evidence.
    static func acceptsAlternativeWebWindow(subroleAbsent: Bool, focusedWindowMatches: Bool,
                                             isMain: Bool, nonModal: Bool) -> Bool {
        subroleAbsent && focusedWindowMatches && isMain && nonModal
    }

    enum WindowPath: CaseIterable { case native, topLevelWeb, nestedOrUnproven }
    static func allowsField(_ field: Field, editable: Bool, path: WindowPath,
                            webEnabled: Bool) -> Bool {
        guard field == .verifiedText, editable else { return false }
        switch path {
        case .native: return true
        case .topLevelWeb: return webEnabled
        case .nestedOrUnproven: return false
        }
    }

    static func accepts(selected: Bool, japanese: Bool, focusedAppMatches: Bool,
                        field: Field, secureInput: SecureInput) -> Bool {
        selected && japanese && focusedAppMatches && field == .verifiedText && secureInput == .inactive
    }
    static func acceptsSnapshot(age: Double, selected: Bool, sameHost: Bool, trusted: Bool, secure: Bool) -> Bool {
        age >= 0 && age <= 0.20 && selected && sameHost && trusted && !secure
    }
    // Apple system editors; never infer trust merely from an Apple-looking bundle ID.
    static func approvedNativeHost(_ id: String) -> Bool {
        switch id {
        case "com.apple.TextEdit", "com.apple.Notes", "com.apple.Stickies", "com.apple.mail", "com.apple.iWork.Pages":
            return true
        default:
            return false
        }
    }

    static func acceptsField(multipleLines: Bool, editable: Bool, password: Bool,
                             nativeAncestry: Bool, matchingOwner: Bool) -> Bool {
        multipleLines && editable && !password && nativeAncestry && matchingOwner
    }
    static func acceptsLiveField(selected: Bool, trusted: Bool, secure: Bool, sameHost: Bool,
                                 fieldVerified: Bool, budgetRemaining: Bool) -> Bool {
        selected && trusted && !secure && sameHost && fieldVerified && budgetRemaining
    }
    // Secure Event Input is global; never assume it is off because the foreground client changed.
    enum ObserverDisposition { case transient, unavailable }
    static func observerDelay(_ kind: ObserverDisposition, consecutiveFailures: Int) -> Double? {
        guard kind == .transient else { return nil }
        let delays: [Double] = [0.08, 0.16, 0.32, 0.64, 1.0]
        return delays[min(max(consecutiveFailures - 1, 0), delays.count - 1)]
    }

    // Freshness can expire while conversion blocks the event callback. Recovery
    // requires new positive proof for the same field and the same focus generation.
    struct DeferredComposition {
        enum Decision { case wait, apply, discard }
        let ticket: UInt64
        let expiresAt: Double

        init(ticket: UInt64, now: Double) {
            self.ticket = ticket
            expiresAt = now + 1.0
        }

        func decision(now: Double, routeMatches: Bool, generation: UInt64,
                      fieldMatches: Bool?) -> Decision {
            guard routeMatches, generation == ticket, now <= expiresAt else { return .discard }
            guard let fieldMatches else { return .wait }
            return fieldMatches ? .apply : .discard
        }
    }

    // Try immediately, then retry quickly while the OS foreground state settles.
    static func activationRetryDelay(_ retry: Int) -> Double? {
        let delays = [0.008, 0.012, 0.020, 0.025, 0.035]
        return delays.indices.contains(retry) ? delays[retry] : nil
    }

    struct FocusFence {
        private(set) var generation: UInt64 = 0
        private(set) var suspended = true

        @discardableResult mutating func update(eligible: Bool) -> Bool {
            guard eligible == suspended else { return false }
            suspended = !eligible
            invalidate()
            return true
        }

        mutating func invalidate() { generation &+= 1 }

        func permits(ticket: UInt64, eligibleNow: Bool) -> Bool {
            eligibleNow && !suspended && ticket == generation
        }
    }
}
