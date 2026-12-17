import Foundation
@testable import SaneHostsFeature
import Testing

/// macOS shows a Touch ID / password prompt as "SaneHosts is trying to <reason>."
/// Old builds passed a full sentence ("SaneHosts needs to update your hosts file."),
/// so the prompt read "SaneHosts is trying to SaneHosts needs to update your hosts
/// file." Every reason must be a short verb phrase that finishes that sentence.
struct UnlockPromptWordingTests {
    private static var sourcesRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SaneHostsFeature")
    }

    static func finishesTheSentence(_ reason: String) -> Bool {
        guard let first = reason.unicodeScalars.first,
              CharacterSet.lowercaseLetters.contains(first) else { return false }
        return !reason.contains("SaneHosts") && !reason.hasSuffix(".") && !reason.contains("needs to")
    }

    /// Literal reasons passed to the prompt APIs anywhere in the package.
    static func literalReasons() throws -> [String] {
        let files = try #require(FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil))
        var reasons: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            let calls = source.matches(of: #/(?:authorize|unlock|authenticate)\("([^"]*)"/#)
            reasons += calls.map { String($0.output.1) }
        }
        return reasons
    }

    @Test("Every unlock reason finishes \"SaneHosts is trying to ...\"")
    func everyLiteralReasonIsAVerbPhrase() throws {
        let reasons = try Self.literalReasons()
        #expect(reasons.count >= 5, "expected the known prompt reasons, found \(reasons)")
        for reason in reasons {
            #expect(Self.finishesTheSentence(reason), "bad prompt reason: \(reason)")
        }
    }

    @Test("Profile switch reason is a verb phrase")
    func switchReason() {
        let a = Profile(name: "Essentials")
        let b = Profile(name: "Kitchen Sink")
        let reason = ProtectionController.unlockReason(activating: b, active: a)
        #expect(reason.map(Self.finishesTheSentence) == true)
    }

    @Test("The 1.1.3 sentence is caught")
    func oldSentenceIsRejected() {
        #expect(!Self.finishesTheSentence("SaneHosts needs to update your hosts file."))
    }
}
