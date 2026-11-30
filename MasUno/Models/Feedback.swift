import Foundation
import UIKit

/// What Settings › Send feedback is about. The raw value is `feedback.kind` (`send_feedback`).
nonisolated enum FeedbackKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case bug, idea, other

    var id: Self { self }

    @MainActor var title: String {
        switch self {
        case .bug: String.app("Something's not working")
        case .idea: String.app("I have an idea")
        case .other: String.app("Something else")
        }
    }

    @MainActor var placeholder: String {
        switch self {
        case .bug: String.app("What happened, and what did you expect?")
        case .idea: String.app("What would make masUNO better for you?")
        case .other: String.app("Tell us anything")
        }
    }
}

extension FeedbackKind {
    /// "1.0 (42)": the version and build, so a bug can be traced to the build that had it.
    static var appVersion: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(AppConfig.currentVersion) (\(build))"
    }

    /// "iPhone17,1 iOS 27.2", or the simulated model in the simulator.
    @MainActor static var device: String {
        var model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
        if model == nil {
            var info = utsname()
            uname(&info)
            model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return "\(model ?? "iPhone") iOS \(UIDevice.current.systemVersion)"
    }
}
