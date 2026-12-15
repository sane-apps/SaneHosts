import Foundation
import Testing

/// Regression check for the private #2215 report: the privileged helper must let
/// the system check each caller's code signature on the connection itself, and must
/// not identify callers by process ID (a PID can be reused by another process).
struct HelperXPCSourceTests {
    private var helperSource: String {
        get throws {
            let projectRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            return try String(
                contentsOf: projectRoot.appendingPathComponent("SaneHostsHelper/main.swift"),
                encoding: .utf8
            )
        }
    }

    @Test("Helper sets a code signing requirement before resuming each connection")
    func helperSetsRequirementBeforeResume() throws {
        let source = try helperSource
        let requirementCall = try #require(source.range(of: "newConnection.setCodeSigningRequirement("))
        let resumeCall = try #require(source.range(of: "newConnection.resume()"))
        #expect(requirementCall.lowerBound < resumeCall.lowerBound)
        #expect(source.contains("certificate leaf[subject.OU] = \\\"M78L6FXD48\\\""))
        #expect(source.contains("identifier \\\"com.mrsane.SaneHosts\\\""))
    }

    @Test("Helper does not look the caller up by process ID")
    func helperDoesNotUsePIDLookup() throws {
        let source = try helperSource
        #expect(!source.contains("kSecGuestAttributePid"))
        #expect(!source.contains("processIdentifier"))
    }
}
