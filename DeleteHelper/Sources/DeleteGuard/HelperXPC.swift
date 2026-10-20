import Foundation

/// Mach service the helper listens on. It carries the app-group prefix so the
/// sandboxed Mac App Store build of Sami is allowed to look it up.
/// Keep in sync with Sami/Services/DeleteHelper/DeleteHelperClient.swift.
public let samiDeleteHelperMachService = "group.com.blainemiller.ReSpace.uploadledger.sami-delete-helper"

public let samiDeleteHelperProtocolVersion = 1

/// What Sami (or the QA host) can ask of the helper. The helper never takes the app's
/// name or any button label from the caller: those come from the verified peer.
@objc public protocol SamiDeleteHelperXPC {
    /// (protocol version, whether Accessibility is granted to the helper)
    func ping(reply: @escaping (Int, Bool) -> Void)
    /// Cover exactly one upcoming deletion of `itemCount` items. `ttl` is clamped to 60 s.
    /// Replies (armed, reason).
    func arm(requestID: String, itemCount: Int, ttl: Double, reply: @escaping (Bool, String) -> Void)
    /// Stop covering `requestID` and report what happened (an `ArmOutcome` raw value).
    func disarm(requestID: String, reply: @escaping (String) -> Void)
}
