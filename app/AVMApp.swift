// AVMApp.swift
// AVM — Accessible Virtual Machine

import SwiftUI
import AppKit

@main
struct AVMApp: App {

    // All app-wide observable objects are created here, at the root, and injected
    // into the view tree so every descendant can find them via @EnvironmentObject.
    // ContentView (and its children) read vmStore and focusLock, so BOTH must be
    // injected here — otherwise reading a missing one traps with
    // "No ObservableObject of type ... found".
    //
    // KeyboardInterceptor was REMOVED 2026-07-26. It was a system-wide
    // .cghidEventTap that was never started: start(vmView:) had no callers
    // anywhere in the tree, so tapCreate was never called, isActive was
    // permanently false, and Input Monitoring was never requested. Its header
    // claimed it intercepted Caps Lock "before macOS processes them" — not
    // achievable at any layer, since macOS resolves Caps Lock in the HID
    // driver before an event exists (this is the H17 root cause). Had the tap
    // ever run, its handleEvent stripped .maskAlphaShift at head-insert, which
    // would have made VMView's `flags.contains(.capsLock)` permanently false
    // and killed the legacy synthesis outright. Removing it drops an Input
    // Monitoring prompt and a system-wide keystroke tap from the bundle ahead
    // of notarization. The real Caps Lock fix is the F19 hidutil remap.
    //
    // FocusDebugLogger was REMOVED 2026-08-03 (Stage C): the temporary
    // 10 Hz first-responder tracer from the 2026-07-18 focus-lock "fight"
    // investigation, which wrote unsanitized window titles and responder
    // descriptions to ~/Desktop/avm_focus_trace.txt. The investigation is
    // long closed; its own header ordered removal before tester release.
    // File deleted from the project AND from disk (Xcode's "Remove
    // Reference" leaves the source file in place — verified gone with ls).
    @StateObject private var vmStore = VMStore()
    @StateObject private var focusLock = FocusLockManager()

    /// The microphone switch (issue 12). Observed here so its menu item's
    /// checkmark stays true.
    @StateObject private var microphone = MicrophoneControl.shared

    /// Sparkle updater (ADDED 2026-08-16). Created at the app root like the
    /// other app-wide objects, but NOT injected into the view tree — no view
    /// reads it; its only consumer is the Check for Updates menu item below.
    /// Construction starts the updater (startingUpdater: true), which owns
    /// the launch-time check schedule and the one-time consent dialog. Full
    /// design of record in AVMUpdater.swift's header.
    @StateObject private var updater = AVMUpdater()

    /// AVM's FIRST app delegate (added 2026-07-26). See AVMAppDelegate below
    /// for why one became necessary.
    @NSApplicationDelegateAdaptor(AVMAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(vmStore)
                .environmentObject(focusLock)
        }
        .windowStyle(.automatic)
        .commands {
            // Remove the default New Window menu item — AVM is single-window.
            CommandGroup(replacing: .newItem) { }

            // Check for Updates… (application menu, after About AVM) — ADDED
            // 2026-08-16. Placement is the macOS convention and therefore the
            // first place a VoiceOver user will look; this is an APP
            // operation, so it does not belong in the Virtual Machine menu
            // (machine operations). No keyboard chord: rare, deliberate
            // action — the same chord-budget rule as Save Diagnostic Log and
            // Reclaim Disk Space. Dimmed via Sparkle's own canCheckForUpdates
            // while a check or install is in flight (reactive dimming is fine
            // HERE, unlike the parked VM-state dimming — Sparkle provides the
            // observable). The action logs the invocation; every outcome,
            // including "you're up to date", is carried by Sparkle's standard
            // AppKit UI — native VoiceOver territory, nothing to self-voice.
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
            }

            // Save Diagnostic Log… (File menu) — STAGE D (2026-08-06). The
            // whole flow (gate, save panel, copy, announcements, log lines)
            // lives in DiagnosticLogExporter; this button only invokes it.
            // NO menu-action log line here, deliberately — the exporter
            // records every path itself: confirm writes the "saving" verdict
            // to the file log, nothing-to-save goes to NSLog (the documented
            // exception — writing "log is empty" into the log would unempty
            // it), and cancel is silent by design. A line here would
            // duplicate or contradict those records.
            // No keyboard chord: this is a rare, deliberate action used when
            // preparing a report, and the chord budget is spent on things
            // done during normal operation. The File menu is where save
            // actions live and where a VoiceOver user will look first.
            CommandGroup(after: .saveItem) {
                Button("Save Diagnostic Log…") {
                    Task { @MainActor in
                        await DiagnosticLogExporter.saveDiagnosticLog()
                    }
                }
            }

            // Virtual Machine menu — machine-level actions and the "send
            // system key" family. Members:
            //
            // 1. Start Virtual Machine (Cmd-Shift-S) — ADDED 2026-07-19,
            //    part of the VO-OFF entry ritual (see item 2). Posts
            //    .avmStartVMFromMenu; ContentView owns the actual start path
            //    (VMSession creation lands in its activeSession @State, which
            //    only that view can write). HONEST SCOPE: ContentView starts
            //    the VM only when exactly ONE is configured and nothing is
            //    running; zero or multiple configurations beep with an
            //    explanatory status message rather than guessing which
            //    machine the user meant (a selection model for multiple VMs
            //    belongs to the dashboard redesign). Cmd-Shift-S deliberately
            //    avoids plain Cmd-S, which the dashboard's Setup Wizard
            //    button already owns.
            //
            // 2. Enter Windows (Cmd-Shift-E) — engages focus lock, same
            //    action as the dashboard's Enter Windows button, and the
            //    SINGLE documented chord for it (the button's old plain
            //    Cmd-E shortcut was removed 2026-07-19 — one chord, one
            //    action). ADDED 2026-07-19 to enable the VO-OFF entry
            //    ritual: the forwarding log proved that pressing Cmd-F5
            //    (VoiceOver toggle) WHILE LOCKED leaks a clean bare Command
            //    tap to the guest — macOS eats the F5 at the system level,
            //    but the Command flagsChanged still forwards, so Windows
            //    sees a bare Win tap and OPENS THE START MENU (three
            //    convicted down/up pairs in the 2026-07-19 log, right where
            //    the ritual said "now sleep VoiceOver"). With these
            //    shortcuts the ritual inverts and the leak never fires: on
            //    the dashboard, Cmd-F5 sleeps VoiceOver FIRST (nothing
            //    forwards — not locked), then Cmd-Shift-S starts the machine
            //    (or Cmd-Shift-E enters a running one), and the lock
            //    announcement "Windows keyboard on" is spoken by Announcer's
            //    system voice — audible without VO. Exit mirrors it:
            //    Control-Command-Escape → "Mac keyboard on" → Cmd-F5 wakes
            //    VO (forwards nothing — already unlocked). Deliberate
            //    Win-key taps for the Start menu keep working inside
            //    Windows, exactly as every Windows user expects.
            //    DOCS NOTE: toggling VoiceOver with Cmd-F5 while the
            //    keyboard is IN Windows may open the Start menu (Windows
            //    sees the Command key as a Windows-key tap); press Escape to
            //    close it.
            //    If no VM is running or paused, this beeps and does nothing.
            //
            // 3. Send Ctrl-Alt-Delete (Cmd-Shift-D) — the Windows secure
            //    attention sequence (lock screen, sign-out, Task Manager). On
            //    a Mac keyboard that chord is Control+Option+Forward Delete,
            //    and Control+Option is the VoiceOver modifier — VO consumes it
            //    even with the pass-through command (verified by test
            //    2026-07-11). Sent via QMP send-key at the virtual-hardware
            //    level, bypassing host keyboard forwarding.
            //
            // 4. Reset Virtual Machine… (Cmd-Shift-R) — the virtual reset
            //    button via QMP system_reset. Recovery experiment for the
            //    stochastic firmware reboot wedge (upstream QEMU/edk2 — UTM
            //    issue #7648; the install watchdog's spoken guidance offers
            //    this first, stop+restart as the proven fallback) and the
            //    general escape hatch for any hard-hung guest. CONFIRMATION
            //    REQUIRED (added 2026-07-12 after a reset during OOBE dropped
            //    the guest into WinRE — a hard reset mid-setup/mid-update can
            //    corrupt Windows, exactly like a physical reset button, and
            //    for a non-visual user the resulting WinRE screen is a
            //    silently different world with no audio). Cancel is the
            //    DEFAULT button so Return backs out; resetting requires
            //    deliberately choosing Reset. With no VM running, the dialog
            //    is skipped and resetVM's own guard no-ops with a console
            //    message — no confirming a no-op.
            //
            // 5. Reclaim Disk Space… (no chord) — ADDED 2026-08-15. Cleans
            //    up orphaned VM directories left behind by the pre-fix
            //    delete (issue #5). Posts .avmReclaimFromMenu; ContentView
            //    owns the response (fresh scan at invocation — announces
            //    "nothing to reclaim" when the scan is empty, opens the
            //    Reclaim sheet otherwise; sheet presentation needs the view
            //    tree, and the scan needs vmStore). No keyboard chord: rare,
            //    deliberate maintenance — the same chord-budget rule as Save
            //    Diagnostic Log. Placed after its own Divider: maintenance,
            //    not machine operation. Full design of record in
            //    ReclaimView.swift's header.
            //
            // Items 3 and 4 reach the manager through VMManager.shared (the
            // existing weak static VMSession sets at init for out-of-tree
            // handlers — same route the QEMU stderr/termination handlers
            // use); Enter Windows uses the app-root focusLock directly;
            // Start posts a notification to ContentView. Commands are always
            // enabled. (Reactive menu dimming needs an app-level VM-state
            // observable — parked with the UI redesign; audible feedback
            // arrives with the announcements work.)
            //
            // The shortcuts only fire when AVM has key focus OUTSIDE focus
            // lock (inside lock, keys forward to the guest), which is exactly
            // the intended flow. For Cmd-Shift-E and Cmd-Shift-S in
            // particular this is correct by construction — inside Windows,
            // those chords should be the guest's Win+Shift+E / Win+Shift+S
            // (File Explorer / snipping), not AVM commands.
            //
            // STAGE C (2026-08-03): the menu-action log lines below were
            // promoted from NSLog to AVMLog.write — a chord that "did
            // nothing" is a classic field report, and the file log is what
            // Stage D's diagnostic bundle will carry. Privacy check: these
            // lines name AVM menu commands and VM state only, never guest
            // keystrokes, so the key-naming prohibition does not apply.
            // 6. Attach USB Device… / Detach USB Device… (no key combos) —
            //    ADDED 2026-09-12 (USB increment 2a). Post notifications;
            //    ContentView owns the picker sheet for the same reason as
            //    Reclaim (sheet presentation needs the view tree). Empty
            //    lists are spoken, never shown. The redirection itself is
            //    USBRedirectController; the announcements are
            //    USBHelperClient's. Placed after their own Divider: they
            //    change what the guest can see, not the machine's state.
            //
            // Debug menu — DEBUG BUILDS ONLY. Test instruments for the USB
            // helper scaffold (2026-09-07). Nothing here ships. The version
            // probe is the first end-to-end proof of the privileged path:
            // lazy registration, Login Items approval, launchd start, the
            // helper's code-signing gate, and one reply. Every outcome is
            // spoken through Announcer; every failure names its step. The
            // Attach/Detach ATR2100x instruments and USBRedirectDebug.swift
            // were deleted 2026-09-12 when the real picker shipped.
            #if DEBUG
            CommandMenu("Debug") {
                Button("USB Helper: Version Probe") {
                    Task { @MainActor in
                        AVMLog.write("Debug menu: USB helper version probe", category: "USBHelper")
                        switch await USBHelperClient.shared.fetchHelperVersion() {
                        case .success(let version):
                            Announcer.shared.announce("USB helper answered: \(version)", tone: .success)
                        case .failure(.notEnabled):
                            // The approval dialog or the registration
                            // announcement already said what to do.
                            break
                        case .failure(let error):
                            Announcer.shared.announce("USB helper did not answer. Step: XPC call. Reason: \(error). Next: check Login Items, then the diagnostic log.", tone: .failure)
                        }
                    }
                }
                Button("USB Helper: Status") {
                    let s = USBHelperClient.shared.refreshStatus()
                    AVMLog.write("Debug menu: USB helper status \(s.rawValue)", category: "USBHelper")
                    Announcer.shared.announce("USB helper status: \(s.rawValue).", tone: .info)
                }
                Button("USB Helper: Open Login Items") {
                    USBHelperClient.shared.openLoginItems()
                }
                Button("USB Helper: Unregister") {
                    USBHelperClient.shared.unregister()
                }
                // Claim USB Accessory test (Handoff 68): listen for one
                // device at a time, and stop. Nothing listens at launch.
                if #available(macOS 27.0, *) {
                    Divider()
                    Button("Grant Test: Listen for a USB Device") {
                        AccessoryGrantTest.chooseDeviceToListen()
                    }
                    Button("Grant Test: Stop Listening") {
                        AccessoryGrantTest.chooseDeviceToStop()
                    }
                    Button("Grant Test: Status") {
                        AccessoryGrantTest.speakStatus()
                    }
                    // Handoff 69: can a running child use a later grant?
                    Button("Grant Test: Start Child Tool") {
                        AccessoryGrantTest.startChildTool()
                    }
                    Button("Grant Test: Child Tool Probe") {
                        AccessoryGrantTest.probeInChild()
                    }
                    Button("Grant Test: Send Grants to Child Tool") {
                        AccessoryGrantTest.sendGrantsToChild()
                    }
                    Button("Grant Test: Stop Child Tool") {
                        AccessoryGrantTest.stopChildTool()
                    }
                }
            }
            #endif
            CommandMenu("Virtual Machine") {
                Button("Start Virtual Machine") {
                    AVMLog.write("AVM: Start Virtual Machine menu — posting start request to ContentView.")
                    NotificationCenter.default.post(name: .avmStartVMFromMenu, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Enter \(focusLock.guestName)") {
                    // Same gate as the dashboard's Enter Windows button: only
                    // meaningful when a VM is running or paused. focusLock.lock()
                    // flips SessionGate to VMView and speaks "Windows keyboard
                    // on" (system voice — audible with VoiceOver off).
                    guard let manager = VMManager.shared else {
                        AVMLog.write("AVM: Enter Windows menu — no VMManager; beeping.")
                        NSSound.beep()
                        return
                    }
                    switch manager.state {
                    case .running, .paused:
                        AVMLog.write("AVM: Enter Windows menu — engaging focus lock.")
                        focusLock.lock()
                    default:
                        AVMLog.write("AVM: Enter Windows menu — VM not running/paused (state=\(manager.state)); beeping.")
                        NSSound.beep()
                    }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Divider()

                Button("Send Ctrl-Alt-Delete") {
                    Task { @MainActor in
                        await VMManager.shared?.sendCtrlAltDel()
                    }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                // A checkmark item. While Windows is running, the shortcut
                // arrives through MicrophoneControl's hotkey instead of this
                // menu; toggle() ignores a double delivery.
                Toggle("Let \(focusLock.guestName) Use the Microphone", isOn: Binding(
                    get: { microphone.isOn },
                    set: { _ in microphone.toggle() }
                ))
                .keyboardShortcut("m", modifiers: [.control, .shift, .command])

                // Hidden while the old USB path is off (macOS 27 Debug
                // builds, Handoff 68).
                if USBRedirectController.legacyPathActive {
                    Divider()

                    Button("Attach USB Device…") {
                        AVMLog.write("AVM: Attach USB Device menu — posting request to ContentView.", category: "USBHelper")
                        NotificationCenter.default.post(name: .avmAttachUSBFromMenu, object: nil)
                    }
                    Button("Detach USB Device…") {
                        AVMLog.write("AVM: Detach USB Device menu — posting request to ContentView.", category: "USBHelper")
                        NotificationCenter.default.post(name: .avmDetachUSBFromMenu, object: nil)
                    }
                }

                Divider()

                Button("Reset Virtual Machine…") {
                    Task { @MainActor in
                        guard let manager = VMManager.shared, case .running = manager.state else {
                            // Not running: skip the dialog; resetVM's guard
                            // emits the "isn't running" console message.
                            await VMManager.shared?.resetVM()
                            return
                        }
                        let alert = NSAlert()
                        alert.messageText = "Reset the virtual machine?"
                        let guest = VMManager.currentGuestName
                        alert.informativeText = "This is like pressing the reset button on a physical PC. \(guest) restarts immediately and unsaved work inside the virtual machine is lost. If \(guest) is installing or updating, a reset can damage it."
                        alert.alertStyle = .warning
                        alert.addButton(withTitle: "Cancel")
                        alert.addButton(withTitle: "Reset")
                        if alert.runModal() == .alertSecondButtonReturn {
                            await manager.resetVM()
                        }
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("Reclaim Disk Space…") {
                    AVMLog.write("AVM: Reclaim Disk Space menu — posting reclaim request to ContentView.")
                    NotificationCenter.default.post(name: .avmReclaimFromMenu, object: nil)
                }
            }

            // Help menu (2026-10-24, suggested by Victor Tsaran). The system's
            // own Help item only said help isn't available for AVM. This
            // replaces it with one item that opens the README, where the
            // help is. It goes straight to the README rather than the
            // repository's main page, so someone who's stuck lands where
            // they need to be. No key combo: Command-? would be the usual one,
            // but macOS keeps it for the Help menu's search, so this item
            // never received it (tested 2026-10-24). The search field is the
            // system's and stays.
            CommandGroup(replacing: .help) {
                Button("AVM README on GitHub") {
                    AVMLog.write("AVM: Help menu — opening the README on GitHub.")
                    if let url = URL(string: "https://github.com/allisonfm85/accessible-virtual-machine#readme") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}

// MARK: - App delegate

/// AVM's first app delegate, added 2026-07-26 for ONE reason: the Caps Lock
/// remap needs a lifecycle, and SwiftUI's App protocol has no hook that fires
/// at quit.
///
/// WHY THIS WAS NECESSARY (verified by grep 2026-07-26, not assumed):
///   FocusLockManager.cleanup() exists and has ZERO callers. AVM had no
///   NSApplicationDelegate, no
///   applicationWillTerminate, no lifecycle hooks of any kind. Nothing ran at
///   quit. For the Caps Lock remap that is not a cosmetic gap: quitting while
///   locked would strand the mapping EVERY TIME — not just on a crash — and
///   the user's Caps Lock would stay dead on their Mac, system-wide, with no
///   caps, no screen-reader modifier, and nothing connecting the symptom to
///   AVM. A blind user would experience their whole machine as broken.
///
/// SCOPE IS DELIBERATELY MINIMAL. This delegate did exactly two things, both
/// Caps Lock, until issue #264 gave it a second job (RUNNING VMs AT QUIT,
/// below). It does NOT wire up the two orphaned cleanup() methods, even
/// though this is now the natural place for them — that is a separate change
/// with separate risk (presentation options, hotkey teardown, USB device
/// release), and one variable per run. Those remain a known loose end.
///
/// THE TWO SAFETY NETS, and why both are needed:
///   - applicationWillTerminate covers the ORDINARY quit (Cmd-Q, menu Quit,
///     logout). Synchronous by necessity: there is no time for an async
///     completion to land, which is why CapsLockRemapper's hidutil calls are
///     synchronous Process invocations rather than async.
///   - recoverAtLaunch covers what termination cannot: crash, force quit,
///     power loss. It is gated on a UserDefaults flag, so if AVM did exit
///     cleanly it touches NOTHING — that is what protects a user who runs
///     their own persistent Caps Lock remap from having AVM wipe it at launch.
///   Reboot also clears any hidutil mapping, which is the last-resort remedy
///   and belongs in the tester guide's troubleshooting section.
///
/// ORDER AT LAUNCH: recovery runs in applicationDidFinishLaunching, BEFORE the
/// user can reach Enter Windows. A stranded remap is therefore cleared before
/// any new one could be applied on top of it.
///
/// TERMINATION-CONTEXT RULE (settled 2026-08-03, PERMANENT — Handoff 28):
/// the two NSLog lines below stay on NSLog. The AVMLog read resolved the
/// once-open question: FileHandle.write is an unbuffered syscall, so written
/// lines are durable and no flush path is needed — but AVMLog.write enqueues
/// via queue.async, and a write enqueued inside applicationWillTerminate can
/// be lost when the process exits before the block runs. Silently, which is
/// worse than not promoting. Lines that can fire during termination stay on
/// NSLog; the launch line stays with its partner for symmetry. This is the
/// same rule that shaped CapsLockRemapper.restore()'s context-split sink.
///
/// RUNNING VMs AT QUIT (issue #264, 2026-11-14): the delegate now does a
/// second job. Quitting used to leave QEMU running with nothing to show or
/// stop it, because the only teardown was VMManager.deinit, which never runs
/// at quit.
///   - applicationShouldTerminate asks, when a VM is running, starting or
///     shutting down: shut down and quit, force off and quit, or cancel. It
///     never returns .terminateLater. While that reply is pending, main-actor
///     Tasks don't run, so a shutdown could never finish (tested; the full
///     reasoning is in RunningVMGuard.swift). A shutdown cancels the quit,
///     and AVM quits itself once the VM has stopped.
///   - applicationWillTerminate, after Caps Lock (which must never be
///     skipped), stops any QEMU or swtpm this AVM started that is still
///     running. It is synchronous and logs with NSLog under the rule above.
///     It can block for about five seconds per process that ignores SIGTERM,
///     and normally finds nothing.
final class AVMAppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSLog("AVM: AppDelegate — applicationDidFinishLaunching; running Caps Lock recovery check.")
        MainActor.assumeIsolated {
            CapsLockRemapper.shared.recoverAtLaunch()
        }
    }

    /// A running VM is shut down or turned off before AVM quits, or the
    /// quit is cancelled (issue #264, 2026-11-14). Before this, quitting
    /// left QEMU running with nothing to show or stop it. The decision and
    /// the reasons it never returns .terminateLater are in
    /// RunningVMGuard.swift.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            RunningVMGuard.shared.applicationShouldTerminate()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSLog("AVM: AppDelegate — applicationWillTerminate; restoring Caps Lock if applied.")
        MainActor.assumeIsolated {
            CapsLockRemapper.shared.restoreForTermination()
        }
        // After Caps Lock, which must never be skipped: this can wait a few
        // seconds for a QEMU that is slow to exit. Issue #264: the safety
        // net for any VM process this AVM started that is still running.
        RunningVMGuard.terminateLeftoverVMProcesses()
    }
}
