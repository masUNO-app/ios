import Accessibility
import ImageIO
import SwiftUI

/// A GIF from the chat's library, loaded and playing. Under Reduce Motion, or with "Auto-play
/// animated images" off, it holds on its first frame.
struct AnimatedGIF: View {
    @Environment(\.gifLibrary) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var id: String

    private enum Phase {
        case loading, failed
        case loaded(Data)
    }
    @State private var phase = Phase.loading
    @State private var attempt = 0
    @State private var animatesImages = AccessibilitySettings.animatedImagesEnabled

    private struct Load: Hashable {
        let id: String
        let attempt: Int
    }

    var body: some View {
        ZStack {
            Theme.separator
            switch phase {
            case .loading:
                ProgressView().accessibilityHidden(true)
            case .failed:
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
                    .onTapGesture { attempt += 1 }
            case .loaded(let data):
                GIFPlayer(data: data, isAnimating: animatesImages && !reduceMotion)
            }
        }
        .clipped()
        .task(id: Load(id: id, attempt: attempt)) {
            if case .loaded = phase { return }
            phase = .loading
            do {
                guard let library else { throw DomainError.gifsDisabled }
                phase = .loaded(try await library.data(for: id))
            } catch {
                if !OperationCancellation.isCancellation(error) { phase = .failed }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AccessibilitySettings.animatedImagesEnabledDidChangeNotification)) { _ in
            animatesImages = AccessibilitySettings.animatedImagesEnabled
        }
    }
}

/// Plays a GIF a frame at a time with ImageIO, so a long one never sits in memory decoded.
private struct GIFPlayer: UIViewRepresentable {
    let data: Data
    let isAnimating: Bool

    @MainActor final class Coordinator {
        var data: Data?
        var isAnimating: Bool?
        /// Frames from an earlier play stop when this moves on.
        var play = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.accessibilityIgnoresInvertColors = true
        // SwiftUI's frame decides the size, not the picture's.
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            view.setContentHuggingPriority(.defaultLow, for: axis)
            view.setContentCompressionResistancePriority(.init(1), for: axis)
        }
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.data != data || coordinator.isAnimating != isAnimating else { return }
        coordinator.data = data
        coordinator.isAnimating = isAnimating
        coordinator.play += 1
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        if let first = CGImageSourceCreateImageAtIndex(source, 0, nil) { view.image = UIImage(cgImage: first) }
        guard isAnimating, CGImageSourceGetCount(source) > 1 else { return }
        let play = coordinator.play
        _ = CGAnimateImageDataWithBlock(data as CFData, nil) { [weak view, weak coordinator] _, frame, stop in
            // ImageIO calls this on the main thread.
            let ends = MainActor.assumeIsolated {
                guard let view, let coordinator, coordinator.play == play else { return true }
                view.image = UIImage(cgImage: frame)
                return false
            }
            if ends { stop.pointee = true }
        }
    }

    static func dismantleUIView(_ view: UIImageView, coordinator: Coordinator) {
        coordinator.play += 1
    }
}
