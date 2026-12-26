import AppKit
import CryptoKit
import XCTest

/// Exercise the shipped views and read back both the isolated hosts file and
/// the saved profile. The test owns one new process and a fresh private tree.
final class SaneHostsUITests: XCTestCase {
    private let profileID = UUID()
    private let syntheticHost = "customer.invalid"

    private func seed(_ home: URL, secondProfile: Bool = false) throws {
        let files = FileManager.default
        for folder in ["Profiles", "Backups", "Probes"] {
            try files.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
        }
        let row: [String: Any] = [
            "id": profileID.uuidString, "name": "Essentials", "sortOrder": 0,
            "entries": [[
                "id": UUID().uuidString, "ipAddress": "0.0.0.0", "hostnames": [syntheticHost],
                "isEnabled": true, "isUserAdded": true
            ]],
            "source": ["local": [String: String]()], "isActive": false,
            "colorTag": "gray", "createdAt": 780000000, "modifiedAt": 780000000
        ]
        let data = try JSONSerialization.data(withJSONObject: row)
        try data.write(to: savedProfile(home), options: .withoutOverwriting)
        if secondProfile {
            var second = row
            let id = UUID().uuidString
            second["id"] = id
            second["name"] = "Work"
            second["sortOrder"] = 1
            second["entries"] = [[String: Any]]()
            let file = home.appendingPathComponent("Profiles").appendingPathComponent(id + ".json")
            try JSONSerialization.data(withJSONObject: second).write(to: file, options: .withoutOverwriting)
        }
        try Data("127.0.0.1 localhost\n::1 localhost\n".utf8)
            .write(to: home.appendingPathComponent("isolated-hosts"), options: .withoutOverwriting)
    }

    private func savedProfile(_ home: URL) -> URL {
        home.appendingPathComponent("Profiles").appendingPathComponent(profileID.uuidString + ".json")
    }

    @MainActor
    private func capture(_ tag: String, app: XCUIApplication) throws {
        let window = app.windows.firstMatch
        _ = try XCTUnwrap(window.waitForExistence(timeout: 5) ? window : nil, "No application window for \(tag)")
        let sheet = window.sheets.firstMatch
        let attachment = XCTAttachment(screenshot: (sheet.exists ? sheet : window).screenshot())
        attachment.name = tag
        attachment.lifetime = .keepAlways
        add(attachment)
        print("HOSTS_UI captured \(tag)")
    }

    @MainActor
    private func button(_ label: String, in app: XCUIApplication) throws -> XCUIElement {
        let button = app.buttons[label].firstMatch
        // A button is in the hierarchy before the sheet animation exposes its hit point.
        guard button.exists || button.waitForExistence(timeout: 6),
              button.wait(for: \.isHittable, toEqual: true, timeout: 3), button.isEnabled else {
            try capture("diagnostic-missing-control", app: app)
            throw WorkflowError.missing(label)
        }
        return button
    }

    private enum WorkflowError: Error {
        case missing(String)
        case wrongBuild
        case activeInstance
    }

    @MainActor
    private func readBack(_ home: URL, active: Bool) throws {
        let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: savedProfile(home)))
        let row = try XCTUnwrap(payload as? [String: Any])
        XCTAssertEqual(row["id"] as? String, profileID.uuidString)
        XCTAssertEqual(row["isActive"] as? Bool, active)
        let text = try String(contentsOf: home.appendingPathComponent("isolated-hosts"), encoding: .utf8)
        XCTAssertTrue(text.contains("localhost"))
        XCTAssertEqual(text.contains(syntheticHost), active)
        print("HOSTS_UI readback active=\(active) profile and generated file")
    }

    @MainActor
    private func exerciseEntrySave(_ home: URL, app: XCUIApplication) throws {
        try button("Add new host entry", in: app).click()
        let field = app.textFields["add-entry-hostname"].firstMatch
        guard field.waitForExistence(timeout: 6), field.isHittable else {
            try capture("diagnostic-add-entry", app: app)
            throw WorkflowError.missing("New hostname")
        }
        field.click()
        field.typeText("invalid/")
        let submit = app.buttons["Add Entry"].firstMatch
        XCTAssertFalse(submit.isEnabled)
        try capture("entry-invalid", app: app)
        field.typeKey("a", modifierFlags: .command)
        field.typeText("edit.invalid")
        XCTAssertEqual(field.value as? String, "edit.invalid")
        XCTAssertTrue(submit.isEnabled)
        let saved = savedProfile(home)
        let parked = home.appendingPathComponent("parked-profile")
        let files = FileManager.default
        try files.moveItem(at: saved, to: parked)
        submit.click()
        let failure = app.descendants(matching: .any)["entry-save-error"].firstMatch
        let sawError = failure.waitForExistence(timeout: 3)
        try capture(sawError ? "entry-save-failed" : "diagnostic-entry-dismissed", app: app)
        guard !files.fileExists(atPath: saved.path), files.fileExists(atPath: parked.path) else {
            throw WorkflowError.missing("The save must not recreate a removed file")
        }
        try files.moveItem(at: parked, to: saved)
        guard sawError, field.exists, field.value as? String == "edit.invalid" else {
            throw WorkflowError.missing("A failed save must leave this sheet and its typed hostname intact")
        }
        submit.click()
        guard field.waitForNonExistence(timeout: 5) else { throw WorkflowError.missing("Save did not finish") }
        let data = try Data(contentsOf: saved)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try XCTUnwrap(payload["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.last?["hostnames"] as? [String], ["edit.invalid"])
        try capture("entry-saved", app: app)
        print("HOSTS_UI add entry rejected invalid hostname, retained failed save and persisted retry")
    }

    @MainActor
    private func entryRow(_ host: String, app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["entry-row-" + host].firstMatch
    }

    @MainActor
    private func chooseEntryAction(_ title: String, host: String, app: XCUIApplication) throws {
        let row = entryRow(host, app: app)
        guard row.waitForExistence(timeout: 4), row.isHittable else {
            try capture("diagnostic-entry-row", app: app)
            throw WorkflowError.missing("Entry row for " + title)
        }
        row.rightClick()
        // macOS can also expose the disabled Delete command in the Edit menu.
        // Click only the unique live item from the newly opened context menu.
        let items = app.menuItems.matching(identifier: title)
        _ = items.firstMatch.waitForExistence(timeout: 3)
        let visible = items.allElementsBoundByIndex.filter { $0.isEnabled && $0.isHittable }
        guard visible.count == 1, let item = visible.first else {
            try capture("diagnostic-entry-menu", app: app)
            throw WorkflowError.missing("Entry menu " + title)
        }
        item.click()
    }

    @MainActor
    private func replace(_ field: XCUIElement, with text: String) throws {
        guard field.waitForExistence(timeout: 4), field.isHittable else { throw WorkflowError.missing("Text field") }
        field.click()
        field.typeKey("a", modifierFlags: .command)
        if text.isEmpty {
            field.typeKey(.delete, modifierFlags: [])
        } else {
            field.typeText(text)
        }
        XCTAssertEqual(field.value as? String, text)
    }

    private struct StoredEntry: Decodable {
        let id: UUID
        let hostnames: [String]
        let ipAddress: String
        let isEnabled: Bool
        let comment: String?
    }

    private struct StoredProfile: Decodable {
        let id: UUID
        let entries: [StoredEntry]
    }

    @MainActor
    @discardableResult
    private func entries(_ home: URL, satisfying expected: @escaping @Sendable ([StoredEntry]) -> Bool) throws -> [StoredEntry] {
        let file = savedProfile(home)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let data = try? Data(contentsOf: file),
                  let row = try? JSONDecoder().decode(StoredProfile.self, from: data) else { return false }
            return expected(row.entries)
        }, object: nil)
        guard XCTWaiter.wait(for: [changed], timeout: 4) == .completed else {
            throw WorkflowError.missing("Saved entries did not match the requested change")
        }
        let row = try JSONDecoder().decode(StoredProfile.self, from: Data(contentsOf: file))
        XCTAssertEqual(row.id, profileID)
        XCTAssertTrue(expected(row.entries))
        XCTAssertEqual(row.entries.first?.hostnames, [syntheticHost])
        XCTAssertEqual(row.entries.first?.isEnabled, true)
        return row.entries
    }

    @MainActor
    private func exerciseEdits(_ home: URL, app: XCUIApplication) throws {
        try chooseEntryAction("Edit", host: "edit.invalid", app: app)
        let ip = app.textFields["edit-entry-ip"].firstMatch
        let host = app.textFields["edit-entry-hostname"].firstMatch
        let comment = app.textFields["edit-entry-comment"].firstMatch
        try replace(ip, with: "999.0.0.1")
        let save = app.buttons["Save"].firstMatch
        XCTAssertFalse(save.isEnabled)
        try replace(ip, with: "127.0.0.2")
        try replace(host, with: "local.invalid alias.invalid")
        try replace(comment, with: "Local test")
        XCTAssertTrue(save.isEnabled)
        try capture("entry-edit", app: app)
        save.click()
        guard host.waitForNonExistence(timeout: 5) else { throw WorkflowError.missing("Edit failed") }
        let before = try entries(home) { rows in
            rows.count == 2 && rows[1].ipAddress == "127.0.0.2" && rows[1].hostnames == ["local.invalid", "alias.invalid"]
                && rows[1].comment == "Local test"
        }
        let search = app.searchFields.firstMatch
        try replace(search, with: "ALIAS")
        XCTAssertTrue(entryRow(syntheticHost, app: app).waitForNonExistence(timeout: 4))
        XCTAssertTrue(entryRow("local.invalid", app: app).exists)
        try capture("entry-filter", app: app)
        try replace(search, with: "")
        XCTAssertTrue(entryRow(syntheticHost, app: app).waitForExistence(timeout: 4))
        try button("Disable local.invalid", in: app).click()
        try entries(home) { $0.count == 2 && !$0[1].isEnabled }
        try chooseEntryAction("Duplicate", host: "local.invalid", app: app)
        let copies = try entries(home) { rows in
            rows.count == 3 && rows[2].hostnames == rows[1].hostnames && !rows[2].isEnabled
        }
        XCTAssertEqual(Set(copies.map(\.id)).count, 3)
        try capture("entry-duplicate", app: app)
        try chooseEntryAction("Delete", host: "local.invalid", app: app)
        let remaining = try entries(home) { $0.count == 2 }
        XCTAssertEqual(remaining.first?.id, before.first?.id)
        XCTAssertEqual(remaining.last?.id, copies.last?.id)
        print("HOSTS_UI edit, invalid IP, alias search, toggle, unique duplicate, delete and untouched neighbour verified")
    }

    @MainActor
    private func exerciseBulk(_ home: URL, app: XCUIApplication) throws {
        try button("Enter selection mode", in: app).click()
        try button("Select local.invalid", in: app).click()
        try button("Deselect local.invalid", in: app).click()
        XCTAssertFalse(app.buttons["Delete selected entries"].firstMatch.isEnabled)
        try button("Select customer.invalid", in: app).click()
        let search = app.searchFields.firstMatch
        try replace(search, with: "alias")
        XCTAssertTrue(app.buttons["Select customer.invalid"].firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Delete selected entries"].firstMatch.isEnabled)
        try replace(search, with: "")
        _ = try button("Select customer.invalid", in: app)
        try button("Select all entries", in: app).click()
        try button("Deselect customer.invalid", in: app).click()
        try capture("bulk-selected", app: app)
        try button("Enable selected entries", in: app).click()
        try entries(home) { $0.count == 2 && $0[1].isEnabled }
        try button("Enter selection mode", in: app).click()
        try button("Select local.invalid", in: app).click()
        try button("Disable selected entries", in: app).click()
        try entries(home) { $0.count == 2 && !$0[1].isEnabled }
        try button("Enter selection mode", in: app).click()
        try button("Select local.invalid", in: app).click()
        let question = app.windows.firstMatch.sheets.firstMatch
        for answer in ["Cancel", "Delete"] {
            try button("Delete selected entries", in: app).click()
            let choice = question.buttons[answer].firstMatch
            guard choice.waitForExistence(timeout: 4), choice.wait(for: \.isHittable, toEqual: true, timeout: 3) else {
                try capture("diagnostic-bulk-delete", app: app)
                throw WorkflowError.missing("Bulk delete " + answer)
            }
            if answer == "Cancel" { try capture("bulk-delete-question", app: app) }
            choice.click()
            XCTAssertTrue(question.waitForNonExistence(timeout: 4))
            try entries(home) { $0.count == (answer == "Cancel" ? 2 : 1) }
        }
        try button("Enter selection mode", in: app).click()
        XCTAssertFalse(app.buttons["Delete selected entries"].firstMatch.isEnabled)
        try button("Done selecting", in: app).click()
        _ = try button("Enter selection mode", in: app)
        try capture("bulk-finished", app: app)
        print("HOSTS_UI selected, deselected, enabled, disabled, removed and exited without stale IDs")
    }

    @MainActor
    private func performMenu(_ itemName: String, in title: String, app: XCUIApplication) throws {
        let heading = app.menuBars.menuBarItems[title].firstMatch
        guard heading.waitForExistence(timeout: 4), heading.isHittable else {
            throw WorkflowError.missing("Application menu " + title)
        }
        heading.click()
        let items = heading.menuItems.matching(identifier: itemName)
        _ = items.firstMatch.waitForExistence(timeout: 3)
        let visible = items.allElementsBoundByIndex.filter { $0.isEnabled && $0.isHittable }
        guard visible.count == 1, let command = visible.first else {
            throw WorkflowError.missing("Menu command " + itemName)
        }
        command.click()
    }

    @MainActor
    private func hasCopy(_ text: String, app: XCUIApplication) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@ OR title CONTAINS[c] %@", text, text, text)
        return app.descendants(matching: .any).matching(predicate).firstMatch.exists
    }

    @MainActor
    private func exerciseOnboarding(_ home: URL, app: XCUIApplication) throws {
        let sheet = app.windows.firstMatch.sheets.firstMatch
        guard sheet.waitForExistence(timeout: 8) else {
            try capture("diagnostic-first-window", app: app)
            throw WorkflowError.missing("First-run sheet")
        }
        var sawTrial = false
        var sawPurchase = false
        var sawFeatures = false
        for page in 1...7 {
            let next = app.buttons["welcome-next"].firstMatch
            if page < 7 {
                guard next.waitForExistence(timeout: 5), next.isHittable else {
                    try capture("diagnostic-welcome-\(page)", app: app)
                    throw WorkflowError.missing("Next control on page \(page)")
                }
            }
            try capture("welcome-\(page)", app: app)
            if !sawTrial { sawTrial = hasCopy("14 days", app: app) || hasCopy("14-day", app: app) }
            if !sawPurchase { sawPurchase = hasCopy("buy once", app: app) }
            if !sawFeatures { sawFeatures = hasCopy("every feature", app: app) || hasCopy("all features", app: app) }
            if page < 7 { next.click() }
        }
        XCTAssertTrue(sawTrial, "The welcome flow must state the trial length")
        XCTAssertTrue(sawPurchase, "Show one-time purchase terms before entering the workspace")
        XCTAssertTrue(sawFeatures, "Explain full access during the trial")
        try button("Continue Trial", in: app).click()
        guard sheet.waitForNonExistence(timeout: 5) else { throw WorkflowError.missing("Welcome stayed open") }
        _ = try button("Activate profile", in: app)
        XCTAssertTrue(hasCopy("14 days left in trial", app: app))
        XCTAssertTrue(entryRow(syntheticHost, app: app).exists)
        try capture("welcome-completed", app: app)
        try performMenu("Show Tutorial", in: "Help", app: app)
        let nextStep = try button("Next step", in: app)
        try capture("tutorial-first", app: app)
        nextStep.click()
        let finish = try button("Finish tutorial", in: app)
        try capture("tutorial-second", app: app)
        finish.click()
        XCTAssertTrue(finish.waitForNonExistence(timeout: 4))
        try performMenu("Show Tutorial", in: "Help", app: app)
        let skip = try button("Skip tutorial", in: app)
        skip.click()
        XCTAssertTrue(skip.waitForNonExistence(timeout: 4))
        try readBack(home, active: false)
        try entries(home) { $0.count == 1 }
        print("HOSTS_UI real welcome sheet, seven pages, trial, purchase copy, Essentials, Help tutorial finish and skip")
    }

    private enum Scenario { case paid, welcome, activeTrial, lastDay, unpaid, expired }

    @MainActor
    private func withTestHost(_ scenario: Scenario, perform: @MainActor (URL, XCUIApplication) throws -> Void) throws {
        let testID = "com.mrsane.SaneHosts.UITestHost"
        var products = Bundle(for: Self.self).bundleURL
        while products.pathComponents.count > 1, products.lastPathComponent != "Debug-UI" {
            products.deleteLastPathComponent()
        }
        let host = products.appendingPathComponent("SaneHosts.app", isDirectory: true)
        guard products.lastPathComponent == "Debug-UI", Bundle(url: host)?.bundleIdentifier == testID else {
            throw WorkflowError.wrongBuild
        }
        let app = XCUIApplication()
        guard app.state == .notRunning,
              NSRunningApplication.runningApplications(withBundleIdentifier: testID).isEmpty,
              NSRunningApplication.runningApplications(withBundleIdentifier: "com.mrsane.SaneHosts").isEmpty
        else { throw WorkflowError.activeInstance }
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent("sanehosts-fixture-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let before = try files.attributesOfItem(atPath: home.path)[.systemFileNumber] as? NSNumber
        var owned: NSRunningApplication?
        defer {
            if let owned, !owned.isTerminated, app.state != .notRunning {
                app.terminate()
            }
            if app.state == .notRunning,
               let before, let info = try? files.attributesOfItem(atPath: home.path),
               info[.type] as? FileAttributeType == .typeDirectory, info[.systemFileNumber] as? NSNumber == before {
                do { try files.removeItem(at: home) } catch { XCTFail("Cannot release the temporary SaneHosts test folder") }
            } else {
                XCTFail("Could not confirm fixture ownership at exit")
            }
        }
        try seed(home, secondProfile: scenario == .activeTrial)
        try readBack(home, active: false)
        app.launchEnvironment = [
            "SANEHOSTS_CUSTOMER_UI_FIXTURE": "1", "SANEHOSTS_FIXTURE_STORAGE": home.path,
            "SANEAPPS_PERMISSIONLESS_AUTOMATION": "1", "SANEAPPS_DISABLE_KEYCHAIN": "1",
            "CFFIXED_USER_HOME": home.path
        ]
        app.launchArguments = ["-protectionLockEnabled", "NO", "-autoUpdateLists", "NO", "-NSQuitAlwaysKeepsWindows", "NO"]
        switch scenario {
        case .paid:
            app.launchEnvironment["SANEAPPS_FORCE_PRO_MODE"] = "1"
        case .unpaid:
            app.launchEnvironment["SANEAPPS_FORCE_FREE_MODE"] = "1"
        case .welcome, .activeTrial, .lastDay, .expired:
            app.launchEnvironment["SANEAPPS_FORCE_LICENSE_CHECK"] = "1"
            if scenario == .welcome { app.launchEnvironment["SANEHOSTS_CUSTOMER_UI_WELCOME"] = "1" }
            let elapsed: Int
            switch scenario {
            case .expired: elapsed = 16 * 86400
            case .lastDay: elapsed = 13 * 86400 + 60
            case .activeTrial: elapsed = 4 * 86400 + 60
            default: elapsed = 30
            }
            let started = Int(Date().timeIntervalSince1970) - elapsed
            app.launchArguments += ["-sanehosts.pro_trial.started_at", String(started)]
        }
        app.launch()
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: testID)
        guard instances.count == 1, let instance = instances.first else { throw WorkflowError.activeInstance }
        owned = instance
        guard instance.bundleURL?.resolvingSymlinksInPath().path == host.resolvingSymlinksInPath().path else {
            throw WorkflowError.wrongBuild
        }
        let executable = try XCTUnwrap(Bundle(url: host)?.executableURL)
        let sha = SHA256.hash(data: try Data(contentsOf: executable, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        let library = executable.deletingLastPathComponent().appendingPathComponent("SaneHosts.debug.dylib")
        let librarySHA = SHA256.hash(data: try Data(contentsOf: library, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        let receipt = XCTAttachment(string: [testID, sha, librarySHA, String(describing: scenario)].joined(separator: " "))
        receipt.name = "trial-host-" + String(describing: scenario)
        receipt.lifetime = .keepAlways
        add(receipt)
        try perform(home, app)
    }

    private func probeMethods(_ home: URL) throws -> [String] {
        let path = home.appendingPathComponent("Probes")
        let paths = try FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)
        return try paths.map { try String(contentsOf: $0, encoding: .utf8) }
    }

    @MainActor
    func testBlocklistRequestBoundary() throws {
        try withTestHost(.paid) { home, app in
            try button("Import Blocklist", in: app).click()
            let sheet = app.windows.firstMatch.sheets.firstMatch
            guard sheet.waitForExistence(timeout: 6) else { throw WorkflowError.missing("Import sheet") }
            XCTAssertTrue(hasCopy("Import Blocklists", app: app))
            try capture("catalog-open", app: app)
            let initial = try probeMethods(home)
            print("HOSTS_UI availability on open \(initial.count), HEAD \(initial.filter { $0 == "HEAD" }.count)")
            XCTAssertTrue(initial.isEmpty, "Browsing the catalog must not send requests")
            XCTAssertTrue(hasCopy("3 blocklists will be merged", app: app))
            try button("Check All", in: app).click()
            _ = try button("Recheck", in: app)
            let checked = try probeMethods(home)
            XCTAssertGreaterThan(checked.count, 3)
            XCTAssertTrue(checked.allSatisfy { $0 == "HEAD" })
            XCTAssertTrue(hasCopy("\(checked.count) checked", app: app))
            print("HOSTS_UI requested availability \(checked.count), HEAD only")
            try capture("catalog-checked", app: app)
            try button("Cancel", in: app).click()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
            XCTAssertEqual(try probeMethods(home).count, checked.count)
            try readBack(home, active: false)
        }
    }

    @MainActor
    func testAccessBoundaries() throws {
        try withTestHost(.expired) { home, app in
            let enter = try button("Enter License", in: app)
            XCTAssertTrue(hasCopy("Your 14-day trial has ended", app: app))
            XCTAssertTrue(hasCopy("Buy SaneHosts", app: app))
            XCTAssertFalse(app.buttons["Activate profile"].firstMatch.exists)
            XCTAssertFalse(app.buttons["Not now"].firstMatch.exists)
            try capture("expired-gate", app: app)
            enter.click()
            let back = try button("Back", in: app)
            let activate = app.buttons["Activate"].firstMatch
            XCTAssertTrue(activate.exists && !activate.isEnabled)
            try capture("license-entry-empty", app: app)
            back.click()
            _ = try button("Enter License", in: app)
            try readBack(home, active: false)
            XCTAssertTrue(try probeMethods(home).isEmpty)
            print("HOSTS_UI expired trial excludes workspace, license entry rejects empty key, Back returns to gate")
        }
        try withTestHost(.unpaid) { home, app in
            let original = try Data(contentsOf: savedProfile(home))
            let sheet = app.windows.firstMatch.sheets.firstMatch
            _ = try button("Enable Protection", in: app)
            let checks = [
                ("Bulk operations — paid feature", "Bulk Operations", "bulk"),
                ("Import Blocklist", "Import from File / URL", "import"),
                ("New Empty Profile", "Multiple Profiles", "profiles"),
                ("From Template", "Downloadable Presets", "templates"),
                ("Merge Profiles", "Merge Profiles", "merge"),
                ("Family Safe protection level", "Downloadable Presets", "preset")
            ]
            for (control, feature, tag) in checks {
                try button(control, in: app).click()
                guard sheet.waitForExistence(timeout: 4) else {
                    try capture("diagnostic-no-gate-" + tag, app: app)
                    throw WorkflowError.missing(feature)
                }
                try capture("unpaid-" + tag, app: app)
                XCTAssertTrue(sheet.staticTexts[feature].firstMatch.exists, feature)
                XCTAssertTrue(hasCopy("One-time purchase", app: app))
                XCTAssertTrue(hasCopy("Buy SaneHosts", app: app))
                app.typeKey(.escape, modifierFlags: [])
                guard sheet.waitForNonExistence(timeout: 4) else { throw WorkflowError.missing("Dismiss " + feature) }
                XCTAssertEqual(try Data(contentsOf: savedProfile(home)), original)
            }
            XCTAssertTrue(try probeMethods(home).isEmpty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Profiles").path).count, 1)
            try readBack(home, active: false)
            print("HOSTS_UI six paid gates matched, dismissed, no profile writes or downloads")
        }
    }

    @MainActor
    func testTrialToolsAndLastDay() throws {
        try withTestHost(.activeTrial) { home, app in
            _ = try button("Enable Protection", in: app)
            XCTAssertTrue(hasCopy("10 days left in trial", app: app))
            try capture("trial-active", app: app)
            let sheet = app.windows.firstMatch.sheets.firstMatch
            for (label, tag) in [("New Empty Profile", "new"), ("Import Blocklist", "import"),
                                 ("From Template", "template"), ("Merge Profiles", "merge")] {
                try button(label, in: app).click()
                guard sheet.waitForExistence(timeout: 5) else { throw WorkflowError.missing(label) }
                XCTAssertFalse(hasCopy("One-time purchase", app: app))
                try capture("trial-" + tag, app: app)
                if tag == "merge" {
                    XCTAssertTrue(hasCopy("Merge Profiles", app: app))
                    XCTAssertTrue(hasCopy("Work", app: app))
                    try button("Cancel", in: app).click()
                } else {
                    app.typeKey(.escape, modifierFlags: [])
                }
                guard sheet.waitForNonExistence(timeout: 5) else { throw WorkflowError.missing("Dismiss " + label) }
            }
            // The second profile and trial banner push the presets below the sidebar fold.
            let family = app.buttons["Family Safe protection level"].firstMatch
            if !family.isHittable {
                let sidebar = try button("Merge Profiles", in: app)
                sidebar.hover()
                sidebar.scroll(byDeltaX: 0, deltaY: -400)
            }
            try button("Family Safe protection level", in: app).click()
            XCTAssertTrue(app.buttons["Add Family Safe"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(hasCopy("Add Family Safe", app: app))
            try capture("trial-family", app: app)
            try readBack(home, active: false)
        }
        try withTestHost(.lastDay) { home, app in
            _ = try button("Enable Protection", in: app)
            XCTAssertTrue(hasCopy("1 day left in trial", app: app))
            try capture("trial-last-day", app: app)
            try readBack(home, active: false)
        }
    }

    @MainActor
    func testOnboardingAndTutorial() throws {
        try withTestHost(.welcome, perform: exerciseOnboarding)
    }

    @MainActor
    func testProtectionRoundTrip() throws {
        try withTestHost(.paid, perform: exerciseProtection)
    }

    @MainActor
    private func exerciseProtection(_ home: URL, app: XCUIApplication) throws {
        let activate = try button("Activate profile", in: app)
        try capture("protection-off", app: app)
        activate.click()
        let deactivate = try button("Turn Off Protection…", in: app)
        try readBack(home, active: true)
        try capture("protection-on", app: app)
        deactivate.click()
        _ = try button("Activate profile", in: app)
        try readBack(home, active: false)
        try capture("protection-off-again", app: app)
        try exerciseEntrySave(home, app: app)
        try exerciseEdits(home, app: app)
        try exerciseBulk(home, app: app)
    }
}
