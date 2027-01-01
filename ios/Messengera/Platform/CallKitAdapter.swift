import AVFoundation
import CallKit
import UIKit

/// Thin layer over CallKit. The delegate is called on the main queue, the completion blocks are not.
@MainActor
final class CallKitAdapter: NSObject {
    enum Event {
        /// Call the closure once the connection to the relay is being opened.
        case answer(UUID, fulfill: () -> Void)
        case start(UUID, fulfill: () -> Void)
        case end(UUID)
        case mute(UUID, Bool)
        case activated, deactivated
        case reset
    }

    enum Report: Equatable {
        case ringing
        /// The same call was reported before. This answer can come sooner than the one to the first report.
        case known
        /// `filtered` when a Focus or block rule stopped it.
        case refused(filtered: Bool)
    }

    var onEvent: (Event) -> Void = { _ in }
    private let provider: CXProvider
    private let controller = CXCallController()

    override init() {
        provider = CXProvider(configuration: Self.configuration())
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    private static func configuration() -> CXProviderConfiguration {
        let c = CXProviderConfiguration()
        c.supportsVideo = true
        c.maximumCallGroups = 1
        c.maximumCallsPerCallGroup = 1
        c.supportedHandleTypes = [.generic]
        c.includesCallsInRecents = true
        c.iconTemplateImageData = UIImage(named: "CallKitIcon")?.pngData()
        return c
    }

    /// `sessionId` becomes the handle, so tapping the entry in Recents can open the right chat.
    func report(_ id: UUID, caller: String, sessionId: String, hasVideo: Bool, completion: @escaping @MainActor (Report) -> Void) {
        // iOS 27 can lose didActivate when the provider was configured before the first unlock; Apple's advice is to set it again.
        provider.configuration = Self.configuration()
        let u = Self.update(caller: caller, sessionId: sessionId, hasVideo: hasVideo)
        provider.reportNewIncomingCall(with: id, update: u) { @Sendable error in
            onMain {
                switch (error as? CXErrorCodeIncomingCallError)?.code {
                case nil where error == nil: completion(.ringing)
                case .callUUIDAlreadyExists: completion(.known)
                case .filteredByDoNotDisturb, .filteredByBlockList, .filteredDuringRestrictedSharingMode, .filteredBySensitiveParticipants:
                    completion(.refused(filtered: true))
                default:
                    Log.call.error("report: \(error?.localizedDescription ?? "", privacy: .public)")
                    completion(.refused(filtered: false))
                }
            }
        }
    }

    private static func update(caller: String, sessionId: String, hasVideo: Bool) -> CXCallUpdate {
        let u = CXCallUpdate()
        u.remoteHandle = CXHandle(type: .generic, value: sessionId)
        u.localizedCallerName = caller
        u.hasVideo = hasVideo
        u.supportsHolding = false
        u.supportsGrouping = false
        u.supportsUngrouping = false
        u.supportsDTMF = false
        return u
    }

    /// A call that the user makes.
    func start(_ id: UUID, caller: String, sessionId: String, hasVideo: Bool, failed: @escaping @MainActor () -> Void) {
        provider.configuration = Self.configuration()
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: sessionId))
        action.isVideo = hasVideo
        controller.request(CXTransaction(action: action)) { @Sendable error in
            onMain { [self] in
                if let error {
                    Log.call.error("start: \(error.localizedDescription, privacy: .public)")
                    return failed()
                }
                provider.reportCall(with: id, updated: Self.update(caller: caller, sessionId: sessionId, hasVideo: hasVideo))
                provider.reportOutgoingCall(with: id, startedConnectingAt: nil)
            }
        }
    }

    /// The system shows the call as one with or without a picture.
    func update(_ id: UUID, caller: String, sessionId: String, hasVideo: Bool) {
        provider.reportCall(with: id, updated: Self.update(caller: caller, sessionId: sessionId, hasVideo: hasVideo))
    }

    func reportConnected(_ id: UUID) { provider.reportOutgoingCall(with: id, connectedAt: nil) }

    func reportEnded(_ id: UUID, _ reason: CXCallEndedReason) { provider.reportCall(with: id, endedAt: nil, reason: reason) }

    /// These go through CallKit so that the lock screen and the app always agree. `failed` runs when CallKit no longer knows the call.
    func requestEnd(_ id: UUID, failed: @escaping @MainActor () -> Void) { request(CXEndCallAction(call: id), failed) }
    func requestMute(_ id: UUID, _ muted: Bool, failed: @escaping @MainActor () -> Void) { request(CXSetMutedCallAction(call: id, muted: muted), failed) }
    func requestAnswer(_ id: UUID) { request(CXAnswerCallAction(call: id)) {} }

    private func request(_ action: CXAction, _ failed: @escaping @MainActor () -> Void) {
        controller.request(CXTransaction(action: action)) { @Sendable error in
            guard error != nil else { return }
            onMain { failed() }
        }
    }
}

/// For callbacks that the system makes on a queue of its own choice: at once on the main thread, otherwise a moment later.
nonisolated func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async(execute: work) }
}

extension CallKitAdapter: @preconcurrency CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) { onEvent(.reset) }
    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        onEvent(.answer(action.callUUID) { action.fulfill() })
    }
    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        onEvent(.start(action.callUUID) { action.fulfill() })
    }
    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        onEvent(.end(action.callUUID))
        action.fulfill()
    }
    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        onEvent(.mute(action.callUUID, action.isMuted))
        action.fulfill()
    }
    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) { onEvent(.activated) }
    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) { onEvent(.deactivated) }
}
