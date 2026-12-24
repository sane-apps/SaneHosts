import Darwin
import Foundation
import os

// SaneHostsHelper - Privileged helper daemon for SaneHosts
//
// This helper runs as a LaunchDaemon with root privileges.
// It handles operations that require elevated permissions:
// - Writing to /etc/hosts
// - Flushing DNS cache
//
// Communication happens via XPC from the main SaneHosts app.
// Registered via SMAppService.daemon on macOS 14+.

private let logger = Logger(subsystem: "com.mrsane.SaneHostsHelper", category: "Helper")

// MARK: - Identity (one helper per build)

/// The direct and Setapp builds each ship their own helper under their own launchd
/// label and Mach service. launchd has one slot per label: when both builds shared
/// `com.mrsane.SaneHostsHelper`, a Mac that already had the released direct app
/// kept the direct helper, the Setapp app saw it as "already enabled", never
/// registered its own copy, and the direct helper refused it.
///
/// Each helper accepts only its own app: Apple-issued certificate, our team, and
/// that build's bundle ID. The direct helper's requirement and label are exactly
/// what 1.1.29 shipped. The Setapp helper follows Setapp's rule for extra
/// executables (`<app bundle ID>-setapp.<name>`).
/// WARNING: the team ID MUST match the DEVELOPMENT_TEAM in Helper.xcconfig.
enum HelperIdentity {
    static let directClientRequirement =
        "anchor apple generic and certificate leaf[subject.OU] = \"M78L6FXD48\" and identifier \"com.mrsane.SaneHosts\""
    static let directMachServiceName = "com.mrsane.SaneHostsHelper"

    static let setappClientRequirement =
        "anchor apple generic and certificate leaf[subject.OU] = \"M78L6FXD48\" and identifier \"com.mrsane.SaneHosts-setapp\""
    static let setappMachServiceName = "com.mrsane.SaneHosts-setapp.SaneHostsHelper"

    #if SETAPP
        static let clientRequirement = setappClientRequirement
        static let machServiceName = setappMachServiceName
    #else
        static let clientRequirement = directClientRequirement
        static let machServiceName = directMachServiceName
    #endif
}

// MARK: - XPC Listener Delegate

class HelperDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        // Let the system check the caller's code signature against the connection itself
        // (its audit token) on every message. A process ID can be reused by another
        // process, so the helper no longer looks the caller up by PID.
        newConnection.setCodeSigningRequirement(HelperIdentity.clientRequirement)

        newConnection.exportedInterface = NSXPCInterface(with: HostsHelperProtocol.self)
        newConnection.exportedObject = HostsHelperService()

        newConnection.invalidationHandler = {
            logger.info("Connection invalidated (closed, or the caller failed the code signing requirement)")
        }

        newConnection.interruptionHandler = {
            logger.warning("Connection interrupted")
        }

        newConnection.resume()
        logger.info("Accepted new connection; code signing requirement enforced per message")
        return true
    }
}

// MARK: - Helper Service Implementation

class HostsHelperService: NSObject, HostsHelperProtocol {
    private let hostsPath = "/etc/hosts"

    func writeHostsFile(content: String, reply: @escaping (Bool, String?) -> Void) {
        logger.info("writeHostsFile called, content length: \(content.utf8.count)")

        do {
            try HostsFileReplacer(hostsPath: hostsPath).replace(with: content)
            logger.info("Successfully wrote hosts file")
            reply(true, nil)
        } catch {
            logger.error("Failed to write hosts file: \(error)")
            reply(false, error.localizedDescription)
        }
    }

    func flushDNSCache(reply: @escaping (Bool, String?) -> Void) {
        logger.info("flushDNSCache called")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/dscacheutil")
        process.arguments = ["-flushcache"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
            process.waitUntilExit()

            // Also signal mDNSResponder to flush its cache
            let killProcess = Process()
            killProcess.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            killProcess.arguments = ["-HUP", "mDNSResponder"]
            try killProcess.run()
            killProcess.waitUntilExit()

            if process.terminationStatus == 0, killProcess.terminationStatus == 0 {
                logger.info("Successfully flushed DNS cache")
                reply(true, nil)
            } else if process.terminationStatus == 0 {
                reply(false, "mDNSResponder HUP returned status \(killProcess.terminationStatus)")
            } else {
                reply(false, "dscacheutil returned status \(process.terminationStatus)")
            }
        } catch {
            logger.error("Failed to flush DNS: \(error)")
            reply(false, error.localizedDescription)
        }
    }

    func readHostsFile(reply: @escaping (String?, String?) -> Void) {
        logger.info("readHostsFile called")

        do {
            let content = try String(contentsOfFile: hostsPath, encoding: .utf8)
            reply(content, nil)
        } catch {
            logger.error("Failed to read hosts file: \(error)")
            reply(nil, error.localizedDescription)
        }
    }

    func getVersion(reply: @escaping (String) -> Void) {
        reply(HelperConstants.version)
    }
}

// MARK: - Constants

enum HelperConstants {
    static let version = "1.0.2"
}

// MARK: - Protocol (duplicated for standalone compilation)

// This must match HostsHelperProtocol in the main app's SaneHostsFeature package.

@objc(HostsHelperProtocol)
protocol HostsHelperProtocol {
    func writeHostsFile(content: String, reply: @escaping (Bool, String?) -> Void)
    func flushDNSCache(reply: @escaping (Bool, String?) -> Void)
    func readHostsFile(reply: @escaping (String?, String?) -> Void)
    func getVersion(reply: @escaping (String) -> Void)
}

// MARK: - Main

let delegate = HelperDelegate()
let listener = NSXPCListener(machServiceName: HelperIdentity.machServiceName)
listener.delegate = delegate
listener.resume()

logger.info("SaneHostsHelper v\(HelperConstants.version) started, listening on \(HelperIdentity.machServiceName)")

RunLoop.main.run()
