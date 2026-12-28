// MicrophoneAccess.swift
// AVM — Accessible Virtual Machine

import AVFoundation

/// macOS's permission for AVM to use the microphone (issue 12).
///
/// HOW THE MICROPHONE REACHES THE GUEST: QEMU's hda-duplex device has always
/// had a microphone side. SPICE carries it to AVM on the record channel, and
/// spice-gtk opens the Mac's default microphone when a program in the guest
/// starts recording. Nothing new is needed inside Windows.
///
/// TWO GATES, both closed by default:
///   1. The user's choice (MicrophoneControl), off each time the guest
///      starts unless its Settings say to remember it.
///   2. macOS's permission, asked for here and nowhere else.
/// CocoaSpice's microphoneEnabled switch opens only when both are open. While
/// it is closed, AVM never opens the microphone and the guest records
/// silence. That also means macOS can never show its permission question by
/// surprise because a program in Windows started recording.
enum MicrophoneAccess {

    /// true when macOS hasn't asked the user yet, so request() will show its
    /// question.
    static var isUndecided: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
    }

    /// Asks macOS the first time. After that macOS remembers the answer and
    /// this returns it without asking again.
    static func request() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// What to say when macOS says no. `next` is what to do after AVM has
    /// been allowed.
    static func blockedMessage(guest: String, next: String) -> String {
        "\(guest) can't use the microphone, because macOS isn't letting AVM use it. "
            + "To fix this, open System Settings, choose Privacy & Security, then Microphone, and turn on AVM. "
            + next
    }
}
