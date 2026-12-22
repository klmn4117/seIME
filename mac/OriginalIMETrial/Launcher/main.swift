// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ApplicationServices
import Carbon
import Darwin
import InputMethodKit
#if ORIGINALIME_QA || ORIGINALIME_WEB_DIAGNOSTICS
import OSLog
#endif

private let inputID = "io.github.klmn4117.inputmethod.seIME"
private let japanID = inputID + ".Japanese"

// Candidate placement uses only caret geometry already supplied by InputMethodKit.
enum ModeIndicator {
    static func validCaret(_ rect: NSRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite &&
        rect.width >= 0 && rect.height > 0
    }
}


private func prop(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
    guard let value = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(value).takeUnretainedValue()
}
private func selectedID() -> String? {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
    return prop(source, kTISPropertyInputSourceID) as? String
}
private func sources(_ all: Bool) -> [TISInputSource] {
    TISCreateInputSourceList(nil, all)?.takeRetainedValue() as? [TISInputSource] ?? []
}
private func enabled() -> [String] {
    sources(false).compactMap { prop($0, kTISPropertyInputSourceID) as? String }
}
private func registerTrial() -> Int32 {
    let before = Set(enabled())
    let selected = selectedID()
    print("before:", before.sorted(), "selected:", selected ?? "unknown")
    let registered = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
    guard registered == noErr else { print("Registration OSStatus:", registered); return 1 }
    for id in [inputID, japanID] {
        if let source = sources(true).first(where: { prop($0,kTISPropertyInputSourceID) as? String == id }),
            !(prop(source,kTISPropertyInputSourceIsEnabled) as? Bool ?? false),
            (prop(source,kTISPropertyInputSourceIsEnableCapable) as? Bool ?? false) {
            let status = TISEnableInputSource(source)
            guard status == noErr else { print("Enable OSStatus:", status, id); return 1 }
        }
    }
    let after = Set(enabled())
    print("after:", after.sorted(), "selected:", selectedID() ?? "unknown")
    guard before.isSubset(of: after) else { return 3 }
    guard after.contains(japanID) else { return 2 }
    return 0
}

private typealias Initialize = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
private typealias Create = @convention(c) () -> UnsafeMutableRawPointer?
private typealias Handle = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
private typealias Release = @convention(c) (UnsafeMutableRawPointer?) -> Void
private typealias Shutdown = @convention(c) () -> Void

private final class TrialCore {
    static let shared = TrialCore()
    let dylib: UnsafeMutableRawPointer? = Bundle.main.privateFrameworksURL.flatMap {
        dlopen($0.appendingPathComponent("OriginalIMENative.dylib").path, RTLD_NOW | RTLD_LOCAL)
    }
    var ready = false
    func symbol<T>(_ name: String, _: T.Type) -> T? {
        guard let dylib, let addr = dlsym(dylib, name) else { return nil }
        return unsafeBitCast(addr, to: T.self)
    }
    func initialize(profile: URL) -> Bool {
        if ready { return true }
        guard let resources = Bundle.main.resourceURL, let initialize = symbol("originalime_init", Initialize.self) else { return false }
        do { try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { return false }
        ready = resources.appendingPathComponent("mozc/meltype_mozc_helper").path.withCString { helper in
            profile.path.withCString { directory in
                resources.appendingPathComponent("space-model.json").path.withCString { model in
                    initialize(helper, directory, model) == 1
                }
            }
        }
        return ready
    }
    func create() -> UnsafeMutableRawPointer? {
        guard ready else { return nil }
        return symbol("originalime_create", Create.self)?()
    }
    func destroy(_ handle: UnsafeMutableRawPointer?) { symbol("originalime_destroy", Release.self)?(handle) }
    func send(_ handle: UnsafeMutableRawPointer?, _ payload: [String: Any]) -> ImeOutput? {
        guard let handle, let call = symbol("originalime_handle", Handle.self),
              let free = symbol("originalime_free", Release.self),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8),
              let reply = json.withCString({ call(handle, $0) }) else { return nil }
        defer { free(UnsafeMutableRawPointer(reply)) }
        return try? JSONDecoder().decode(ImeOutput.self, from: Data(String(cString: reply).utf8))
    }
}

@objc(OriginalImeInputController)
final class OriginalImeInputController: IMKInputController {
    private static weak var active: OriginalImeInputController?
    private static let panel = CompositionPanel(choose: { index in
        active?.candidate("CandidateClicked", index)
    }, highlight: { index in active?.candidate("CandidateHighlighted", index) })
    private var host: UnsafeMutableRawPointer?
    private var field: AXUIElement?
    private var containerRoute = false
    private var marked = false
    private var markedLength = 0
    private var recheckMark = false
    private struct PendingOutput {
        let output: ImeOutput
        let client: IMKTextInput
        let field: AXUIElement
        let containerRoute: Bool
        let fence: OriginalImeInputGate.DeferredComposition
    }
    private var pendingOutput: PendingOutput?
    private let instance = UUID().uuidString

    private static weak var observingController: OriginalImeInputController?
    private static weak var activatingController: OriginalImeInputController?
    private var focusTimer: Timer?
    private var inputSourceObserver: NSObjectProtocol?
    private var observer: AXObserver?
    private var pid: pid_t = 0
    private var activeClient: ObjectIdentifier?
    private var fence = OriginalImeInputGate.FocusFence()
    private var observerFailures = 0
    private var observerRetryAt = 0.0
    private var observerUnavailable = false
    private var inFlight = false
    private var pendingFocus = false
    private var liveHost: (pid: pid_t, identity: ObjectIdentifier)?
    private var pendingActivation: DispatchWorkItem?
    private var snapshot: (field: AXUIElement, at: TimeInterval, ticket: UInt64, container: Bool)?
    private static let focusQueue = DispatchQueue(label: inputID + ".focus", qos: .userInitiated)

    #if ORIGINALIME_QA
    private var seenQA = Set<String>()
    #endif
    private func qa(_ value: String) {
        #if ORIGINALIME_QA
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "io.github.klmn4117.OriginalIME.ScratchQA",
              seenQA.insert(value).inserted else { return }
        Logger(subsystem: inputID, category: "AsyncScratchQA").notice("\(value, privacy: .public)")
        #endif
    }
    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        Self.observingController?.stopObserving()
        pendingActivation?.cancel()
        Self.activatingController?.pendingActivation?.cancel()
        Self.activatingController = nil
        guard let client = (sender as? IMKTextInput) ?? self.client(),
              let owner = client.bundleIdentifier(),
              !OriginalImeInputGate.passesThroughUnconverted(bundleID: owner) else { return }
        let identity = ObjectIdentifier(client as AnyObject)
        // Start field verification during activation when LaunchServices is
        // already current. Only the stale-foreground case needs a timer.
        Self.activatingController = self
        activateWhenFront(owner: owner, identity: identity, retry: 0)
    }

    private func activateWhenFront(owner: String, identity: ObjectIdentifier, retry: Int) {
        guard Self.activatingController === self else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == owner,
           selectedID() == japanID, AXIsProcessTrusted() {
            Self.activatingController = nil
            pendingActivation = nil
            if Self.observingController !== self { Self.observingController?.stopObserving() }
            liveHost = (front.processIdentifier, identity)
            Self.observingController = self
            pid = front.processIdentifier
            activeClient = identity
            startObserving()
            return
        }
        // Do not use the previous app's proof or inspect keys while waiting.
        guard let delay = OriginalImeInputGate.activationRetryDelay(retry) else {
            Self.activatingController = nil
            pendingActivation = nil
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.activateWhenFront(owner: owner, identity: identity, retry: retry + 1)
        }
        pendingActivation = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startObserving() {
        guard Self.observingController === self, pid != 0, focusTimer == nil else { return }
        // A source round trip can occur between polling ticks. Invalidate even when the
        // notification arrives after macOS has already returned to OriginalIME.
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, Self.observingController === self else { return }
            self.focusChanged()
            self.refreshFocus()
        }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in self?.refreshFocus() }
        focusTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        refreshFocus()
    }

    private func eligibleContext() -> Bool {
        Self.observingController === self && pid != 0 && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            && selectedID() == japanID && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
    }

    @discardableResult
    private func refreshFence() -> Bool {
        let eligible = eligibleContext()
        if fence.update(eligible: eligible) {
            snapshot = nil
            if !eligible { reset() }
        }
        return eligible
    }

    private func refreshFocus() {
        guard refreshFence(), !inFlight else { return }
        if observer != nil { probeFocus(); return }
        guard !observerUnavailable, ProcessInfo.processInfo.systemUptime >= observerRetryAt else { return }
        let expectedPID = pid, expectedGeneration = fence.generation
        inFlight = true
        Self.focusQueue.async { [weak self] in
            guard let self else { return }
            var subscription: AXObserver?
            let callback: AXObserverCallback = { _, _, _, context in
                guard let context else { return }
                Unmanaged<OriginalImeInputController>.fromOpaque(context).takeUnretainedValue().focusChanged()
            }
            let create = AXObserverCreate(expectedPID, callback, &subscription)
            let app = AXUIElementCreateApplication(expectedPID)
            AXUIElementSetMessagingTimeout(app, 0.025)
            let result = subscription.map { observer -> AXError in
                let context = Unmanaged.passUnretained(self).toOpaque()
                let focus = AXObserverAddNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString, context)
                guard focus == .success else { return focus }
                return AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, context)
            } ?? create
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlight = false
                guard Self.observingController === self, self.pid == expectedPID,
                      self.refreshFence(), self.fence.permits(ticket: expectedGeneration, eligibleNow: true) else { return }
                guard result == .success, let subscription else {
                    self.qa("observer registration \(result.rawValue)")
                    Self.webTrace("focus-observer-unavailable")
                    self.observerFailures += 1
                    let transient = result == .cannotComplete || result == .failure
                    if let delay = OriginalImeInputGate.observerDelay(transient ? .transient : .unavailable,
                                                                       consecutiveFailures: self.observerFailures) {
                        self.observerRetryAt = ProcessInfo.processInfo.systemUptime + delay
                    } else {
                        self.observerUnavailable = true
                    }
                    return
                }
                self.qa("observer active")
                self.observerFailures = 0
                self.observer = subscription
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(subscription), .commonModes)
                self.probeFocus()
            }
        }
    }

    private func focusChanged() {
        fence.invalidate()
        snapshot = nil
        reset()
        if inFlight { pendingFocus = true } else { probeFocus() }
    }

    private func stopObserving() {
        if Self.activatingController === self { Self.activatingController = nil }
        pendingActivation?.cancel()
        pendingActivation = nil
        pendingFocus = false
        liveHost = nil
        observerFailures = 0
        observerRetryAt = 0
        observerUnavailable = false
        _ = fence.update(eligible: false)
        fence.invalidate()
        snapshot = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        if let inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(inputSourceObserver)
        }
        inputSourceObserver = nil
        focusTimer?.invalidate()
        focusTimer = nil
        activeClient = nil
        pid = 0
        if Self.observingController === self { Self.observingController = nil }
        reset()
    }

    private func probeFocus() {
        guard !inFlight, observer != nil, Self.observingController === self, pid != 0 else { return }
        guard refreshFence() else { return }
        let expectedPID = pid, expectedGeneration = fence.generation
        inFlight = true
        Self.focusQueue.async { [weak self] in
            let candidate = Self.readOrdinaryField(owner: expectedPID)
            let now = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlight = false
                if self.pendingFocus {
                    self.pendingFocus = false
                    self.probeFocus()
                }
                guard self.pid == expectedPID, self.refreshFence(),
                      self.fence.permits(ticket: expectedGeneration, eligibleNow: true) else { return }
                switch candidate {
                case .verified(let target, let container):
                    self.qa("field verified")
                    if let field = self.field, !CFEqual(field, target) || self.containerRoute != container { self.reset() }
                    self.snapshot = (target, now, expectedGeneration, container)
                    self.resumePendingOutput()
                case .unavailable:
                    self.qa("field unavailable")
                    self.snapshot = nil
                    if let pending = self.pendingOutput,
                       ProcessInfo.processInfo.systemUptime > pending.fence.expiresAt {
                        self.reset()
                    }
                case .blocked:
                    self.snapshot = nil
                    self.reset()
                }
            }
        }
    }

    private func osRouteIsCurrent(_ client: IMKTextInput) -> Bool {
        // This reads only macOS routing state, never the input event or field contents.
        let identity = ObjectIdentifier(client as AnyObject)
        guard let host = liveHost, let front = NSWorkspace.shared.frontmostApplication,
              !OriginalImeInputGate.passesThroughUnconverted(bundleID: front.bundleIdentifier) else { return false }
        return OriginalImeInputGate.acceptsOSRoute(selectedJapanese: selectedID() == japanID,
            secureInput: IsSecureEventInputEnabled() ? .active : .inactive,
            sessionMatches: identity == host.identity && front.processIdentifier == host.pid)
    }

    private func safeField(_ client: IMKTextInput) -> AXUIElement? {
        guard osRouteIsCurrent(client) else { return nil }
        // No cross-process AX query while the host is waiting for a key response.
        let identity = ObjectIdentifier(client as AnyObject)
        if Self.observingController === self {
            guard refreshFence(), observer != nil, activeClient == identity, let snapshot,
                  fence.permits(ticket: snapshot.ticket, eligibleNow: true),
                  OriginalImeInputGate.acceptsSnapshot(age: ProcessInfo.processInfo.systemUptime - snapshot.at,
                      selected: selectedID() == japanID,
                      sameHost: NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      trusted: AXIsProcessTrusted(), secure: IsSecureEventInputEnabled()) else { return nil }
            if snapshot.container {
                // Route and AX evidence are checked before asking the OS text
                // client about its selection. Never obtain the selected text.
                let range = client.selectedRange()
                guard OriginalImeInputGate.acceptsRoutedTextRange(
                    selectionValid: range.location != NSNotFound && range.length != NSNotFound,
                    unicode: client.supportsUnicode(), routeStillMatches: osRouteIsCurrent(client),
                    currentTicket: fence.permits(ticket: snapshot.ticket, eligibleNow: true)) else { return nil }
            }
            return snapshot.field
        }
        return nil
    }

    private enum FieldProbe {
        case verified(AXUIElement, container: Bool), unavailable, blocked
    }

    private static func readOrdinaryField(owner pid: pid_t) -> FieldProbe {
        let source = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(source, 0.025)
        var element: CFTypeRef?
        let focused = AXUIElementCopyAttributeValue(source, kAXFocusedUIElementAttribute as CFString, &element)
        guard focused == .success else { return focused == .cannotComplete || focused == .failure ? .unavailable : .blocked }
        guard let element, CFGetTypeID(element) == AXUIElementGetTypeID() else { return .blocked }
        let input = element as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(input, &owner) == .success, owner == pid else { return .blocked }
        AXUIElementSetMessagingTimeout(input, 0.025)
        var role: CFTypeRef?, subrole: CFTypeRef?
        let roleStatus = AXUIElementCopyAttributeValue(input, kAXRoleAttribute as CFString, &role)
        guard roleStatus == .success else { return roleStatus == .cannotComplete || roleStatus == .failure ? .unavailable : .blocked }
        let status = AXUIElementCopyAttributeValue(input, kAXSubroleAttribute as CFString, &subrole)
        // An ordinary scroll container is not itself a password, text field,
        // or write permission. This narrow fallback delegates the presence
        // of an active text destination to the currently routed IMK client.
        let container = role as? String == kAXScrollAreaRole &&
            (status == .noValue || status == .attributeUnsupported)
        if container {
            // Do not override a more specific focused child or an AX failure.
            var child: CFTypeRef?
            let childStatus = AXUIElementCopyAttributeValue(input, kAXFocusedUIElementAttribute as CFString, &child)
            guard childStatus == .attributeUnsupported || childStatus == .noValue ||
                  (childStatus == .success && child.map { CFEqual(input, $0) } == true) else { return .blocked }
            var current: CFTypeRef?
            guard AXUIElementCopyAttributeValue(source, kAXFocusedUIElementAttribute as CFString, &current) == .success,
                  current.map({ CFGetTypeID($0) == AXUIElementGetTypeID() && CFEqual(input, $0) }) == true,
                  !IsSecureEventInputEnabled() else { return .blocked }
            return .verified(input, container: true)
        }
        let evidence: OriginalImeInputGate.SubroleEvidence
        if status == .success {
            if subrole as? String == kAXSecureTextFieldSubrole { evidence = .secure }
            else if subrole as? String == "AXStandardTextArea" || subrole as? String == "AXStandardTextField" { evidence = .standard }
            else { evidence = .other }
        } else if status == .noValue || status == .attributeUnsupported {
            // An omitted optional subrole is normal for text controls.
            evidence = .standard
        } else if status == .cannotComplete || status == .failure {
            return .unavailable
        } else { evidence = .unavailable }
        let classification = OriginalImeInputGate.classifyAX(role: role as? String, subrole: evidence)
        guard classification == .verifiedText else {
            Self.webTrace(classification == .protected ? "protected" : "unknown-role")
            return .blocked
        }
        let valuePermission = writePermission(input, kAXValueAttribute as CFString)
        // Only ask about replacing selected *text*, not about setting its range.
        // No values are read, written, or inferred from the presence of a caret.
        let selectionPermission = valuePermission == .notWritable
            ? writePermission(input, kAXSelectedTextAttribute as CFString) : .unverified
        let editPermission = OriginalImeInputGate.textEditPermission(value: valuePermission,
                                                                   selectedText: selectionPermission)
        if editPermission == .unavailable { return .unavailable }
        guard editPermission == .writable else {
            Self.webTrace("not-proven-editable")
            return .blocked
        }
        // Verify the very same focused object after reading its metadata.
        var current: CFTypeRef?
        let check = AXUIElementCopyAttributeValue(source, kAXFocusedUIElementAttribute as CFString, &current)
        if check == .cannotComplete || check == .failure { return .unavailable }
        let stillFocused = check == .success &&
            current.map { CFGetTypeID($0) == AXUIElementGetTypeID() && CFEqual(input, $0) } == true
        guard OriginalImeInputGate.acceptsFocusedEditingField(classification, editable: editPermission == .writable,
            fieldOwnerMatches: owner == pid, focusStillMatches: stillFocused,
            secureInput: IsSecureEventInputEnabled() ? .active : .inactive) else { return .blocked }
        return .verified(input, container: false)
    }

    private static func writePermission(_ field: AXUIElement, _ attribute: CFString)
        -> OriginalImeInputGate.EditPermission {
        var writable = DarwinBoolean(false)
        switch AXUIElementIsAttributeSettable(field, attribute, &writable) {
        case .success: return writable.boolValue ? .writable : .notWritable
        case .attributeUnsupported, .noValue: return .notWritable
        case .cannotComplete, .failure: return .unavailable
        default: return .unverified
        }
    }

    private static func webTrace(_ reason: String) {
        #if ORIGINALIME_WEB_DIAGNOSTICS
        // Opt-in QA only: fixed decision codes, no client identity, URL, key, content or field value.
        Logger(subsystem: inputID, category: "FieldProofQA").info("\(reason, privacy: .public)")
        #endif
    }

    override func recognizedEvents(_ sender: Any!) -> Int { Int(NSEvent.EventTypeMask.keyDown.rawValue) }
    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        // Do not inspect key contents before both the OS route and the field are verified.
        guard let event, event.type == .keyDown, let client = sender as? IMKTextInput,
              osRouteIsCurrent(client), refreshFence() else { reset(); return false }
        guard let target = safeField(client) else {
            // No input is read or sent while proof is missing. If a key is passed
            // to the app, do not apply a delayed edit on top of that key.
            if pendingOutput != nil { reset() }
            recheckMark = marked
            probeFocus()
            return false
        }
        resumePendingOutput()
        if pendingOutput != nil { reset() }
        validateMarkedRange(client)
        let mods = event.modifierFlags
        guard !mods.contains(.command), !mods.contains(.option),
              Int(event.keyCode) != kVK_JIS_Eisu, Int(event.keyCode) != kVK_JIS_Kana else { return false }
        if let field, !CFEqual(field, target) { reset() }
        field = target
        containerRoute = snapshot?.container == true
        Self.active = self
        if host == nil { host = TrialCore.shared.create() }
        // Match Meltype's key payload, after the OriginalIME field and OS route checks.
        // ABC, secure fields, OS language keys, and app shortcuts are still left untouched.
        var key: [String: Any] = ["vk": KeyMapping.virtualKey(for: event),
                                  "physical": ["type": "Mac", "keyCode": Int(event.keyCode)],
                                  "shift": mods.contains(.shift), "ctrl": mods.contains(.control),
                                  "alt": false, "command": false, "capsLock": mods.contains(.capsLock),
                                  "repeat": event.type == .keyDown && event.isARepeat]
        let text = KeyMapping.text(for: event)
        if text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first {
            let space = scalar.value == 0x20 || scalar.value == 0x3000 || scalar.value == 0xA0
            key["ch"] = space ? UInt32(0x20) : scalar.value
            if space { key["vk"] = 0x20 }
        } else if !text.isEmpty { key["text"] = text }
        return send("KeyPressed", ["key": key], to: client, target: target)
    }

    private func send(_ kind: String, _ additional: [String: Any], to client: IMKTextInput, target: AXUIElement) -> Bool {
        guard let admitted = safeField(client), CFEqual(target, admitted) else { return false }
        let ticket = fence.generation
        let routedThroughContainer = containerRoute
        guard (snapshot?.container == true) == routedThroughContainer else { return false }
        // Field admission already rejects protected inputs. The container path
        // does not itself indicate private input.
        let context: [String: Any] = ["composing": marked]
        var event: [String: Any] = ["type": kind, "version": 1, "instance": instance,
                                    "imeOpen": true, "field": context]
        event.merge(additional) { a, _ in a }
        guard let output = TrialCore.shared.send(host, event) else { reset(); return false }
        let invalid = output.result.commits.contains { $0.removeBefore != nil || ($0.moveCaretBack ?? 0) != 0 }
        guard !invalid else { reset(); return false }
        guard osRouteIsCurrent(client), refreshFence(), fence.permits(ticket: ticket, eligibleNow: true)
        else { reset(); return output.result.consumed }
        if let current = safeField(client) {
            guard CFEqual(target, current), (snapshot?.container == true) == routedThroughContainer else {
                reset(); return output.result.consumed
            }
            return apply(output, to: client)
        }
        // This key was admitted in an ordinary field. Keep its result, not the
        // keystroke, until a fresh probe proves the same route. Never feed it back
        // to the host as an unhandled key after the core has consumed it.
        if marked && output.result.consumed && kind != "CommitRequested" {
            pendingOutput = PendingOutput(output: output, client: client, field: target, containerRoute: routedThroughContainer,
                fence: .init(ticket: ticket, now: ProcessInfo.processInfo.systemUptime))
        } else if output.result.consumed {
            reset()
        } else {
            recheckMark = marked
        }
        probeFocus()
        return output.result.consumed
    }

    private func validateMarkedRange(_ client: IMKTextInput) {
        guard recheckMark else { return }
        recheckMark = false
        let range = client.markedRange()
        if marked && (range.location == NSNotFound || range.length != markedLength) { reset() }
    }

    private func resumePendingOutput() {
        guard let pending = pendingOutput else { return }
        let route = osRouteIsCurrent(pending.client) && refreshFence()
        let current = route ? safeField(pending.client) : nil
        switch pending.fence.decision(now: ProcessInfo.processInfo.systemUptime,
                                     routeMatches: route, generation: fence.generation,
                                     fieldMatches: current.map {
                                         CFEqual(pending.field, $0) && (snapshot?.container == true) == pending.containerRoute
                                     }) {
        case .wait:
            return
        case .discard:
            reset()
        case .apply:
            // Validate the old marked range before touching the client. No
            // surrounding text is ever fetched and no key is replayed.
            let range = pending.client.markedRange()
            guard marked, range.location != NSNotFound, range.length == markedLength,
                  let verified = safeField(pending.client), CFEqual(verified, pending.field) else {
                reset()
                return
            }
            pendingOutput = nil
            _ = apply(pending.output, to: pending.client)
        }
    }

    private func apply(_ output: ImeOutput, to client: IMKTextInput) -> Bool {
        let nowhere = NSRange(location: NSNotFound, length: 0)
        for edit in output.result.commits {
            client.insertText(NSAttributedString(string: edit.text), replacementRange: nowhere)
            marked = false
        }
        if let view = output.result.view, !view.text.isEmpty {
            let attribute = NSAttributedString.Key.underlineStyle
            let text = NSAttributedString(string: view.text, attributes: [attribute: NSUnderlineStyle.single.rawValue])
            client.setMarkedText(text, selectionRange: NSRange(location: max(0, text.length - view.caretBack), length: 0),
                                 replacementRange: nowhere)
            marked = true
            markedLength = text.length
            // Show only the current preedit's raw keystrokes, never document text.
            let guide = view.typedKeys ?? ""
            if !guide.isEmpty || view.candidates != nil {
                var bounds = NSRect.zero
                _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &bounds)
                if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: bounds.minX, y: bounds.midY)) }) ?? NSScreen.main {
                    let place = bounds.isEmpty ? CompositionPanelPlacement(bottomOf: screen.visibleFrame)
                        : CompositionPanelPlacement(start: bounds, end: bounds, visible: screen.visibleFrame)
                    if let place {
                        Self.panel.show(guide: guide, list: view.candidates, converting: view.converting, clause: view.selectedClause,
                                        placement: place, aboveWindowLevel: client.windowLevel())
                    } else { Self.panel.hide() }
                }
            } else { Self.panel.hide() }
        } else {
            if marked { client.setMarkedText(NSAttributedString(string: ""), selectionRange: NSRange(location: 0, length: 0), replacementRange: nowhere) }
            marked = false
            markedLength = 0
            Self.panel.hide()
        }
        return output.result.consumed
    }
    private func candidate(_ kind: String, _ index: Int) {
        guard pendingOutput == nil, let client = client(), let target = safeField(client),
              let field, CFEqual(target, field) else { return }
        validateMarkedRange(client)
        guard marked else { return }
        _ = send(kind, ["index": index], to: client, target: target)
    }
    override func commitComposition(_ sender: Any!) {
        guard pendingOutput == nil, marked, let client = (sender as? IMKTextInput) ?? self.client(),
              let target = safeField(client), let field, CFEqual(target, field) else { reset(); return }
        validateMarkedRange(client)
        guard marked else { return }
        _ = send("CommitRequested", [:], to: client, target: target)
    }
    override func deactivateServer(_ sender: Any!) {
        if marked { commitComposition(sender) }
        stopObserving()
        super.deactivateServer(sender)
    }
    private func reset() {
        if Self.active === self { Self.panel.hide(); Self.active = nil }
        TrialCore.shared.destroy(host)
        host = nil; marked = false; markedLength = 0; field = nil
        pendingOutput = nil; recheckMark = false; containerRoute = false
    }
    deinit {
        if let inputSourceObserver { DistributedNotificationCenter.default().removeObserver(inputSourceObserver) }
        focusTimer?.invalidate()
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        TrialCore.shared.destroy(host)
    }
}

if CommandLine.arguments.contains("--list-trial") {
    print("current:", selectedID() ?? "unknown", "enabled:", enabled().sorted(), "AX trusted:", AXIsProcessTrusted())
    exit(0)
}
if CommandLine.arguments.contains("--register-trial") { exit(registerTrial()) }
if CommandLine.arguments.contains("--smoke-test") {
    let profile = FileManager.default.temporaryDirectory.appendingPathComponent("OriginalIME-smoke-\(UUID())")
    defer { try? FileManager.default.removeItem(at: profile) }
    let core = TrialCore.shared
    guard core.initialize(profile: profile), let host = core.create() else { print("Core/model init failed"); exit(1) }
    let inputs: [UInt32] = [107, 97]
    var spelling = ""
    for (i, scalar) in inputs.enumerated() {
        let e: [String: Any] = ["version":1, "type":"KeyPressed", "instance":"synthetic",
                                "imeOpen":true, "field":["composing":i > 0], "key":["vk":0,"ch":Int(scalar)]]
        guard let result = core.send(host,e), result.result.consumed else { print("Synthetic input failed"); exit(2) }
        spelling = result.result.view?.text ?? ""
    }
    let e: [String: Any] = ["version":1, "type":"CommitRequested", "instance":"synthetic", "imeOpen":true, "field":["composing":true]]
    let committed = core.send(host,e)?.result.commits.map(\.text).joined()
    let rejected: [String: Any] = ["version":1, "type":"KeyPressed", "instance":"synthetic",
        "imeOpen":true, "field":["traits":["Password"]], "key":["vk":0,"ch":97]]
    let negative = core.send(host,rejected) == nil
    core.destroy(host); core.symbol("originalime_shutdown", Shutdown.self)?()
    guard spelling == "か", committed == "か", negative else { print("Native smoke checks failed"); exit(3) }
    print("NativeAOT + verified model + Mozc: composition, commit and protected-payload rejection passed.")
    exit(0)
}

let profile = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/seIME", isDirectory: true)
guard TrialCore.shared.initialize(profile: profile) else { exit(1) }
let server = IMKServer(name: inputID + "_Connection", bundleIdentifier: inputID)
withExtendedLifetime(server) { NSApplication.shared.run() }
