// MicrophoneControl.swift
// AVM — Accessible Virtual Machine

import AppKit
import Carbon.HIToolbox
import Combine

/// Whether the running guest can use the Mac's microphone right now, and the
/// two ways to change it (issue 12, decided with Allison 2026-12-27):
///   - Virtual Machine > Let Windows Use the Microphone, with a checkmark.
///   - Control-Shift-Command-M, which works from inside Windows too.
/// Every change is spoken in the system voice, so it's heard with VoiceOver
/// off and with the keyboard in Windows.
///
/// OFF BY DEFAULT, EVERY TIME. The microphone goes off whenever the guest
/// stops, starts or restarts, unless the user checked "Remember whether the
/// microphone is on when Windows restarts" in that VM's Settings. Then it
/// comes back the way the user left it: on if it was on, off if it was off.
/// The box never turns it on by itself. When AVM brings it back on, or it's
/// still on after the guest restarts, AVM says so, so it's never on without
/// the user knowing.
///
/// THE SHORTCUT: Control-Command-M was the first idea, but Windows receives
/// that as Control-Windows-M, which opens Magnifier's settings. With Shift
/// added, no Windows use turned up in Microsoft's lists. It's a Carbon hotkey,
/// like Control-Command-Escape, so AVM gets it before Windows does. It's
/// registered only while a VM is running or paused, so other Mac apps have it
/// the rest of the time. The menu item carries the same shortcut, so the menu
/// shows it, and so it still says something when nothing is running.
///
/// isOn is the one source of truth. VMView passes it to CocoaSpice's
/// microphone switch. It's only ever true when macOS has given permission.
final class MicrophoneControl: ObservableObject {

    static let shared = MicrophoneControl()

    @Published private(set) var isOn = false

    /// The VM being followed: set while it's running or paused.
    private var runningVMID: UUID?
    private var guest: String { VMManager.currentGuestName }

    /// One press can arrive twice, through the hotkey and the menu.
    private var lastToggle = Date.distantPast
    private var askingForPermission = false
    /// One restart can reset the machine more than once (firmware does).
    private var lastStillOn = Date.distantPast

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    /// FocusLockManager's is id 1. Each handler acts only on its own id.
    private let hotKeyID = EventHotKeyID(signature: OSType(0x4156_4D00), id: 2)

    private init() {}

    // MARK: - Turning it on and off

    func toggle() {
        guard Date().timeIntervalSince(lastToggle) > 0.3 else { return }
        lastToggle = Date()

        guard runningVMID != nil else {
            Announcer.shared.announce(
                "The virtual machine is not running. Start it, then turn the microphone on.",
                tone: .failure)
            return
        }
        if isOn {
            turnOff(why: "turned off by the user")
        } else {
            Task { await turnOn(why: "turned on by the user") }
        }
    }

    private func turnOff(why: String) {
        guard isOn else { return }
        isOn = false
        saveLeftOn(false)
        AVMLog.write("MicrophoneControl: off (\(why))")
        Announcer.shared.announce("Microphone off", tone: .info)
    }

    private func turnOn(why: String) async {
        guard !isOn, !askingForPermission, let vm = runningVMID else { return }

        if MicrophoneAccess.isUndecided {
            // macOS is about to show its question on the Mac, so the
            // keyboard has to be on the Mac to answer it.
            FocusLockManager.shared?.unlock()
            Announcer.shared.announce(
                "macOS is asking if AVM can use the microphone. Choose Allow to turn it on.",
                tone: .info)
        }
        askingForPermission = true
        let granted = await MicrophoneAccess.request()
        askingForPermission = false

        // The guest may have stopped while the question was open.
        guard runningVMID == vm else { return }
        guard granted else {
            AVMLog.write("MicrophoneControl: stays off (\(why)); macOS permission refused")
            Announcer.shared.announce(
                MicrophoneAccess.blockedMessage(guest: guest, next: "Then turn the microphone on again."),
                tone: .failure)
            return
        }
        isOn = true
        saveLeftOn(true)
        AVMLog.write("MicrophoneControl: on (\(why))")
        Announcer.shared.announce("Microphone on", tone: .info)
    }

    // MARK: - Following the VM

    /// VMManager calls this on every state change.
    func vmStateChanged(_ state: VMRuntimeState, vmID: UUID?) {
        switch state {
        case .running, .paused:
            guard runningVMID == nil, let vmID else { return }
            runningVMID = vmID
            registerHotKey()
            if remembers(vmID) && saved(vmID)?.microphoneLeftOn == true {
                Task { await turnOn(why: "it was on when the guest last ran") }
            } else {
                saveLeftOn(false)
            }
        case .starting, .stopped, .error:
            // Silent: AVM already says that the guest stopped.
            if isOn { AVMLog.write("MicrophoneControl: off (the VM is no longer running)") }
            isOn = false
            // Not remembered, so it counts as off from here on, even if the
            // box is checked before the next start.
            if let vmID = runningVMID, !remembers(vmID) { saveLeftOn(false) }
            runningVMID = nil
            unregisterHotKey()
        case .stopping:
            break
        }
    }

    /// The guest restarted itself. QEMU keeps running, so no state changes,
    /// and a remembered microphone stays as it is. If that's on, say so.
    func guestRestarted() {
        guard isOn, let vmID = runningVMID else { return }
        guard remembers(vmID) else {
            turnOff(why: "the guest restarted")
            return
        }
        AVMLog.write("MicrophoneControl: still on after the guest restarted")
        guard Date().timeIntervalSince(lastStillOn) > 30 else { return }
        lastStillOn = Date()
        Announcer.shared.announce("Microphone still on", tone: .info)
    }

    /// Read from the saved settings each time, never from a copy.
    private func saved(_ vmID: UUID) -> VMConfiguration? {
        VMStore.shared?.configurations.first(where: { $0.id == vmID })
    }

    private func remembers(_ vmID: UUID) -> Bool {
        saved(vmID)?.remembersMicrophone ?? false
    }

    /// Saved at every change, whether or not the box is checked, so checking
    /// it while the microphone is on remembers that it's on.
    private func saveLeftOn(_ on: Bool) {
        guard let vmID = runningVMID, var configuration = saved(vmID),
              (configuration.microphoneLeftOn ?? false) != on else { return }
        configuration.microphoneLeftOn = on ? true : nil
        VMStore.shared?.save(configuration)
    }

    // MARK: - Control-Shift-Command-M

    private func registerHotKey() {
        guard hotKeyRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var pressed = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                guard status == noErr, pressed.id == 2 else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async { MicrophoneControl.shared.toggle() }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_M),
            UInt32(controlKey) | UInt32(shiftKey) | UInt32(cmdKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        AVMLog.write("MicrophoneControl: Control-Shift-Command-M \(status == noErr ? "registered" : "NOT registered, status \(status)")")
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
