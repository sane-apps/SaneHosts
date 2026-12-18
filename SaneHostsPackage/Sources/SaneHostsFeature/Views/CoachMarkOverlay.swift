import SaneUI
import SwiftUI

// MARK: - Tutorial State

@MainActor
@Observable
public class TutorialState {
    public static let shared = TutorialState()

    public var currentStep: TutorialStep = .none
    public var isActive: Bool = false

    // Anchor positions for UI elements (set by views)
    public var essentialsProfileFrame: CGRect = .zero
    public var activateButtonFrame: CGRect = .zero

    private init() {}

    public func startTutorial() {
        isActive = true
        currentStep = .essentialsReady
    }

    public func advanceToActivate() {
        currentStep = .activateProfile
    }

    public func completeTutorial() {
        currentStep = .complete
        isActive = false
        UserDefaults.standard.set(true, forKey: "hasCompletedTutorial")
    }

    public func skipTutorial() {
        currentStep = .none
        isActive = false
        UserDefaults.standard.set(true, forKey: "hasCompletedTutorial")
    }

    public static var hasCompletedTutorial: Bool {
        UserDefaults.standard.bool(forKey: "hasCompletedTutorial")
    }

    public func resetTutorial() {
        currentStep = .none
        isActive = false
        UserDefaults.standard.set(false, forKey: "hasCompletedTutorial")
    }
}

public enum TutorialStep {
    case none
    case essentialsReady
    case activateProfile
    case complete
}

// MARK: - Coach Mark Overlay

public struct CoachMarkOverlay: View {
    @Bindable var tutorial: TutorialState

    public init(tutorial: TutorialState) {
        self.tutorial = tutorial
    }

    public var body: some View {
        if tutorial.isActive && tutorial.currentStep != .none && tutorial.currentStep != .complete && currentGlobalFrame != .zero {
            GeometryReader { proxy in
                // Measured against the overlay itself, which also covers the title bar.
                // Measuring against the content below it put the spotlight one row too low.
                let highlightFrame = Self.localFrame(currentGlobalFrame, in: proxy.frame(in: .global))
                ZStack {
                    SpotlightBackground(
                        highlightFrame: highlightFrame,
                        cornerRadius: 12
                    )

                    CoachMarkTooltip(
                        step: tutorial.currentStep,
                        highlightFrame: highlightFrame,
                        containerSize: proxy.size,
                        onNext: handleNext,
                        onSkip: { tutorial.skipTutorial() }
                    )
                    .zIndex(1)
                }
            }
            .ignoresSafeArea()
            .transition(.opacity)
            .animation(.easeIn(duration: 0.3), value: currentGlobalFrame)
        }
    }

    private var currentGlobalFrame: CGRect {
        switch tutorial.currentStep {
        case .essentialsReady:
            return tutorial.essentialsProfileFrame
        case .activateProfile:
            return tutorial.activateButtonFrame
        default:
            return .zero
        }
    }

    static func localFrame(_ globalFrame: CGRect, in windowFrame: CGRect) -> CGRect {
        guard globalFrame != .zero else { return .zero }
        return CGRect(
            x: globalFrame.origin.x - windowFrame.origin.x,
            y: globalFrame.origin.y - windowFrame.origin.y,
            width: globalFrame.width,
            height: globalFrame.height
        )
    }

    private func handleNext() {
        switch tutorial.currentStep {
        case .essentialsReady:
            tutorial.advanceToActivate()
        case .activateProfile:
            tutorial.completeTutorial()
        default:
            break
        }
    }
}

// MARK: - Spotlight Background (Dimmed with Cutout)

struct SpotlightBackground: View {
    let highlightFrame: CGRect
    let cornerRadius: CGFloat

    var body: some View {
        GeometryReader { _ in
            Canvas { context, size in
                context.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .color(.black.opacity(0.45))
                )

                // Cut out the highlight area
                if highlightFrame != .zero {
                    let expandedFrame = highlightFrame.insetBy(dx: -8, dy: -8)
                    let cutoutPath = Path(roundedRect: expandedFrame, cornerRadius: cornerRadius + 4)
                    context.blendMode = .destinationOut
                    context.fill(cutoutPath, with: .color(.white))
                }
            }
            .compositingGroup()
        }
        .allowsHitTesting(false) // Let clicks through to the highlighted element
    }
}

// MARK: - Coach Mark Tooltip

struct CoachMarkTooltip: View {
    let step: TutorialStep
    let highlightFrame: CGRect
    let containerSize: CGSize
    let onNext: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(titleForStep)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)

            Text(descriptionForStep)
                .font(.system(size: 15))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Button("Skip Tutorial") {
                    onSkip()
                }
                .buttonStyle(.plain)
                .foregroundColor(.white)
                .font(.system(size: 13, weight: .medium))
                .accessibilityLabel("Skip tutorial")

                Spacer()

                Button(step == .essentialsReady ? "Next" : "Got it!") {
                    onNext()
                }
                .buttonStyle(SaneActionButtonStyle(prominent: true))
                .accessibilityLabel(step == .essentialsReady ? "Next step" : "Finish tutorial")
            }
        }
        .padding(20)
        .frame(width: Self.width)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(SanePalette.navy)
                .shadow(color: .black.opacity(0.45), radius: 20, y: 10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        )
        .padding(.leading, leadingInset)
        .padding(fitsBelow ? .top : .bottom, fitsBelow ? highlightFrame.maxY + Self.gap : containerSize.height - highlightFrame.minY + Self.gap)
        .frame(width: containerSize.width, height: containerSize.height, alignment: fitsBelow ? .topLeading : .bottomLeading)
    }

    private var titleForStep: String {
        switch step {
        case .essentialsReady:
            return "Essentials Is Ready"
        case .activateProfile:
            return "Activate to Start Blocking"
        default:
            return ""
        }
    }

    private var descriptionForStep: String {
        switch step {
        case .essentialsReady:
            return "This profile blocks ads, trackers, and malware. Want more? Choose a different protection level below, or import your own blocklists."
        case .activateProfile:
            return "Click Activate to apply your profile. The first time, macOS asks you to allow SaneHosts in Login Items."
        default:
            return ""
        }
    }

    private static let gap: CGFloat = 20
    private static let width: CGFloat = 320

    /// Room for the tallest step; otherwise the tooltip goes above what it points at.
    private var fitsBelow: Bool {
        highlightFrame.maxY + Self.gap + 220 <= containerSize.height
    }

    private var leadingInset: CGFloat {
        min(max(highlightFrame.midX - Self.width / 2, 20), max(20, containerSize.width - Self.width - 20))
    }
}

// MARK: - Preference Key for Anchor Frames

struct EssentialsProfileFrameKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

struct ActivateButtonFrameKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

// MARK: - View Extension for Tutorial Anchors

public extension View {
    func essentialsProfileAnchor(enabled: Bool = true) -> some View {
        background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear {
                        if enabled {
                            TutorialState.shared.essentialsProfileFrame = geometry.frame(in: .global)
                        }
                    }
                    .onChange(of: geometry.frame(in: .global)) { _, newFrame in
                        if enabled {
                            TutorialState.shared.essentialsProfileFrame = newFrame
                        }
                    }
            }
        )
    }

    func activateButtonAnchor() -> some View {
        background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear {
                        TutorialState.shared.activateButtonFrame = geometry.frame(in: .global)
                    }
                    .onChange(of: geometry.frame(in: .global)) { _, newFrame in
                        TutorialState.shared.activateButtonFrame = newFrame
                    }
            }
        )
    }
}
