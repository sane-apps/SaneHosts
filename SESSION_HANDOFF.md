# Session Handoff — SaneHosts

> Compacted 14 Dec 2026 for the docs check; no product work was done. Older notes (original lines 194-921) were moved word for word to [docs/archive/SESSION_HANDOFF_ARCHIVE.md](docs/archive/SESSION_HANDOFF_ARCHIVE.md). Newest notes stay below, newest first.

## Current state (15 Dec 2026)

- Direct download 1.1.28 is live: the repo appcast and https://sanehosts.com/appcast.xml list it (published 18 Nov 2026, tag v1.1.28). The 18 Nov 5:20 PM note below says "not released yet"; the release finished later that day.
- On main, unreleased: the #2216 fix (list updates keep hand-added blocks), 12 Dec 2026, and the #2258 fix (edits made while a list update downloads are kept), `9444c38`, 15 Dec 2026.
- #2215 security report (the privileged helper identifies its caller by process ID) is confirmed by code reading and not fixed.

## Next actions

- Setapp: swap build 1130 (`archive-1.1.29-b2` on Blink) into the draft (never Submit). The helper handshake is still unproven: Setapp's server answers "app-not-purchased" for the draft. Owner decides whether to write to developers@setapp.com (see the 9:45 PM entry).
- 16 Dec 2026, 9:06 PM ET (claude, Mini): helper handshake test NOT proven. Setapp desktop 4.0.4 is now installed on the Mini and signed in to the developer account. The build was refused twice: `api.macpaw.com/entitlement/v1/activations` returned 400 "app-not-purchased" (-412003), because the store does not list app 2200 yet, and the app quits before any helper call. Also, the shared helper label means a Mac that already has a released direct helper (which accepts only `com.mrsane.SaneHosts`) would refuse the Setapp app. `/etc/hosts` is byte-identical, and the direct app still reaches its helper. Proof: `~/SaneApps/outputs/sanehosts-icon-20261216/setapp-first-version/handshake-proof/README.md`.

- Fix #2215 with setCodeSigningRequirement on the helper connection, then ship it with the #2216 and #2258 fixes in the next release.
- #2258 residual: serialize per-profile mutations so a toggle made during the active profile's hosts write is not overwritten (plan in the 15 Dec 9:10 entry).
- Owner decides on the reply to the reporter (draft in the 11 Dec note) and on SECURITY.md, which offers GitHub private vulnerability reporting while it is switched off.

## 2026-12-16 9:45 PM ET (claude, Mini): Setapp build gets its own helper; Setapp framework 5.6.0; build 1130 notarized and copied to Blink. NOT uploaded, NOT submitted.

- Problem: both builds registered launchd label `com.mrsane.SaneHostsHelper`. launchd keeps one job per label, so on a Mac with the released direct helper, the Setapp app saw the direct helper as already registered, and that helper accepts only `com.mrsane.SaneHosts`.
- Fix (commit `acb607c`): the Setapp build ships its own helper, `com.mrsane.SaneHosts-setapp.SaneHostsHelper` (bundle ID, launchd label and Mach service; plist `Setapp/com.mrsane.SaneHosts-setapp.SaneHostsHelper.plist`, `Config/HelperSetapp.xcconfig`). The name follows Setapp's rule for extra executables (`<bundle id>-setapp.<name>`). Each helper accepts only its own app: same Apple anchor, team M78L6FXD48, one bundle ID. The direct helper requirement is back to the exact v1.1.29 string. We rejected detecting and re-registering the other app's job: an app cannot unregister another bundle's job, and with both apps installed they would keep taking the label from each other. The direct helper's identity must not change either, because changing a daemon's signing identifier breaks launch constraints on upgrade (Apple forum 795022).
- App side: `HostsHelperIdentity` (`HostsHelperProtocol.swift`) picks the label from the running bundle ID. The direct app resolves to the same values as before.
- Direct build unchanged: `-showBuildSettings` for the direct app and helper (Release and Debug) are identical to v1.1.29 and 4a7fab3. Proof: `~/SaneApps/outputs/sanehosts-icon-20261216/setapp-first-version/helper-split-proof/build-settings/SUMMARY.txt`.
- Tests: new tests fail on the old code (25 issues; `helper-split-proof/01-verify-old-code-new-tests.log`). After the fix, verify passed 189 tests, up from 179 (`HelperCallerRequirementTests`, `HelperLabelSplitTests`, `UnlockPromptWordingTests`). Both helpers refuse unsigned, ad-hoc, Apple, other-team and our-other-app callers.
- Setapp framework 5.0.1 -> 5.6.0 via SPM (tag commit `0eac0416`). Changelog checked: 5.6.0 requires hardened runtime and a team ID on release builds and quits ad-hoc Debug builds. That matters only for local Debug runs of the Setapp scheme. 5.4.0 renamed `SetappError` codes, which we do not use.
- Setapp build number 1130 (`Config/Setapp.xcconfig`), version 1.1.29. The direct build stays 1129.
- Archive: `~/SaneApps/outputs/setapp_review/20261217T022359Z-sanehosts-1.1.29-setapp/SaneHosts-Setapp-1.1.29.zip`, sha256 `05f671b3bfd46135279cda539b9e02846ecc7c4a32be49a9ae85270b18e6d7ee`. Notarization Accepted (`26c6f95d-0708-4b18-b531-ecea9641280e`), stapled, spctl "Notarized Developer ID". `setapp_upload.rb --validate-only` passed ("SaneHosts 1.1.29 (1130)"). The archive's only LaunchDaemon is the Setapp plist; the helper is Developer ID, hardened runtime, timestamp, universal.
- Copied to Blink: `~/SaneApps/outputs/sanehosts-icon-20261216/setapp-first-version/archive-1.1.29-b2/` (33 files, `sha256sum -c` OK).
- Handshake: FAILED at Setapp licensing again. `api.macpaw.com/entitlement/v1/activations` returned 400 "This app is not purchased" (`error.license.app-not-purchased`, -1008 / -412003). Request ids: `bda66469-aa37-97b2-af24-3fa7249f02a4` and `a2a87b62-4dbb-9346-8b33-0d657a4c97f9`. The fix itself worked: the Setapp app registered its own helper (BTM item `com.mrsane.SaneHosts-setapp.SaneHostsHelper`, waiting for approval) and left the direct helper alone. No helper call was made. We did not email Setapp.
- Afterwards the direct app's helper accepted a connection ("code signing requirement enforced"). `/etc/hosts` is byte-identical to the backup (sha256 `9774de77…72c5`). Proof: `setapp-first-version/handshake-proof-2/README.md`.
- Unlock prompt screenshot: `handshake-proof-2/08-unlock-prompt-1440x900.png`. The Mini has no Touch ID, so macOS shows the password version: "SaneHosts is trying to turn off protection." The text is correct. The bad sentence in `marketing/appstore-images/03-touchid-unlock.png` comes from 1.1.3 and is no longer in the code. That image should be retaken before marketing uses it again.
- Left on the Mini: a stale Background Items record for the trashed Setapp copy (no launchd job), an unanswered "can run in the background" notification, and Setapp desktop installed and signed in.
- Note: a Debug build of the Setapp target ships the Setapp launchd plist with a helper signed under the direct identity, so its helper would not match (the copy phase prints a warning). Only `Release-Setapp` builds a matching pair. Setapp 5.6.0 quits ad-hoc Debug builds anyway.

## 2026-12-16 9:15 PM ET (claude, Mini): Setapp 1.1.29 archive built, notarized and copied to Blink. NOT uploaded, NOT submitted.

- Owner said yes today to a Setapp DRAFT of SaneHosts (not submitted). Plan: `~/SaneApps/outputs/sanehosts-icon-20261216/setapp-first-version/MINI_AGENT_PLAN.md`.
- Built as a separate app target `SaneHostsSetapp` (scheme of the same name, `Release-Setapp` config, `Config/Setapp.xcconfig`, bundle ID `com.mrsane.SaneHosts-setapp`, Setapp 5.0.1 linked, no Sparkle, no keychain access group). The direct target's resolved build settings are identical to main (`xcodebuild -showBuildSettings` diff, Release and Debug; helper target Release too). The project file change is additions only.
- `DirectDistributionSupport.swift` (GitHub Sponsors "Donate" copy) moved from the shared package into the direct app target, because the package never sees the `SETAPP` flag and Setapp's validator refused the archive with that link inside. Same code, same launch order for the direct app.
- Helper caller check now accepts `com.mrsane.SaneHosts` or `com.mrsane.SaneHosts-setapp`, same Apple anchor and team M78L6FXD48. New `HelperCallerRequirementTests` refuse unsigned, ad-hoc (both IDs), Apple and other-team code and our other apps, and accept the installed direct app. `codesign -R` with the new requirement accepts both the direct app and the Setapp build.
- `SaneMaster verify` passed 179 tests.
- Archive: `~/SaneApps/outputs/setapp_review/20261217T013624Z-sanehosts-1.1.29-setapp/SaneHosts-Setapp-1.1.29.zip`, sha256 `7b1257a67f4918153f39e3ee37612a9e0d0143793c38ba5699c3c99c44c3feee`. Notarization Accepted (`006b71fb-4b47-4f5c-b6f7-0fd21153c2dd`), stapled, `spctl` "Notarized Developer ID". Embedded helper: Developer ID, hardened runtime, timestamp, universal. Root `SaneHosts.png` = `Setapp/sanehosts-setapp-icon-1024.png` (sha256 `34933c0d…ad6e`), `setapp_icon_tool validate` ok. `setapp_upload.rb --validate-only` passed.
- Copied to Blink: `~/SaneApps/outputs/sanehosts-icon-20261216/setapp-first-version/archive-1.1.29/` (hashes match). The upload needs the portal page ("Add first version"): the scripted lane needs `.saneprocess` `setapp.enabled: true`, which needs a portal version id and 16:10 listing screenshots that do not exist yet. Never press Submit.
- Launch on the Mini (proof: `~/SaneApps/outputs/sanehosts-icon-20261216/setapp-first-version/launch-proof/`): the Setapp build starts and the Setapp framework finds its public key, then holds the main thread during launch and retries the Setapp agent every 20 s, because the Setapp desktop app is not installed on the Mini. No window appears and the app never reaches the helper call, so the live helper handshake is NOT proven. The Mini's installed helper is the direct 1.1.29 one and still belongs to the direct app; `/etc/hosts` was not touched.
- Known gap: both builds register the same daemon label. A Mac with both the direct and Setapp copies would share one helper; the new requirement accepts either app.
- SaneProcess `a78ac090`: `setapp_package.rb` signs and checks embedded helper tools and finds `<App>/Assets.xcassets`; SaneHosts is listed in `setapp_config.rb` (disabled).

## 2026-12-16 4:35 PM ET (claude, Mini): Setapp icon NOT uploaded. The portal has no icon-only field for SaneHosts.

- Seen in Mini Brave at developer.setapp.com/applications: SaneHosts has no version yet. Its only actions are "Add first version" and "Manage policies", and the name and icon are not links. The old pixelated square is still shown. Proof: `~/SaneApps/outputs/sanehosts-icon-20261216/setapp-upload/` (`BEFORE-sanehosts-pixelated-square.png`, `06-click-name.png`).
- Setapp takes the listing icon from the version archive: a 1024 PNG named `SaneHosts.png` next to `SaneHosts.app` (SaneProcess `setapp_upload.rb` checks for it). So the new icon reaches Setapp only with a first Setapp version of SaneHosts. That version needs a Setapp build, an archive and a Privacy Policy; the portal also warns that SaneHosts has no app policies. SaneHosts is not in SaneProcess `setapp_config.rb` yet.
- `Setapp/sanehosts-setapp-icon-1024.png` (commit 0cac449, sha256 34933c0d…ad6e) passes `setapp_icon_tool.swift validate`: `ok visible_pixels=x=100...923,y=100...923 corner_curve=radius:185`. Use it as the archive's sibling `SaneHosts.png`.

## 2026-12-16 5:00 PM ET (claude, Air): owner picked icon B (cyan). Merged to main by fast-forward (0cac449). Branch A is not used.

- Next: upload `Setapp/sanehosts-setapp-icon-1024.png` to the Setapp portal, and ship the new app icon in the next SaneHosts release (1.1.30 or later). Do not use branch `sanehosts-squircle-icon-20261216` (A).

## 2026-12-16 3:30 PM ET (claude, Mini): icon variant B on branch `sanehosts-squircle-icon-20261216-b` (from A, pushed, NOT merged). Nothing uploaded to Setapp.

- What: same symbol and navy background as A, recoloured to SaneClip's bright cyan (#4DE6FF) with a SaneClip-style glow. At 16 to 64 px the globe layer uses SaneClip's mid cyan (#33B3D9) so the grid recedes and the bright shield reads; heavier weights were tested and made a spotted disc.
- Setapp icon regenerated from B with SaneProcess `setapp_icon_tool.swift`; validate: `ok visible_pixels=x=100...923,y=100...923 corner_curve=radius:185`.
- Comparison sheet: `~/SaneApps/outputs/sanehosts-icon-20261216/sanehosts-icon-A-vs-B.png`. Owner picks A or B; merge only the chosen branch.

## 2026-12-16 2:30 PM ET (claude, Mini): new app icon and Setapp icon on branch `sanehosts-squircle-icon-20261216` (84a2ded, pushed, NOT merged). Nothing uploaded to Setapp.

- Why: the owner said the Setapp portal showed SaneHosts as a pixelated square next to SaneBar and SaneClip. The portal held a small full-bleed square that Setapp had enlarged. On the Mac the app was already masked to a squircle.
- Change: `scripts/generate_icon.swift` now draws the same SF Symbol as vectors at each size (bolder at 16-64 px, artwork centered at 62% of the canvas), the AppIcon set is regenerated, and `Setapp/sanehosts-setapp-icon-1024.png` comes from SaneProcess `setapp_icon_tool.swift` (its validate check passes).
- Proof: Debug build succeeded under the heavy lock; pre-push verify passed 162 tests. Comparison sheet and Finder screenshot: `~/SaneApps/outputs/sanehosts-icon-20261216/`.
- Next: the owner looks at the comparison. If approved, merge the branch and upload the Setapp icon. Until then, do not upload SaneHosts to Setapp.

## 2026-12-15 9:15 AM ET (claude, sane-local): #2258 fix `9444c38` PUSHED to origin/main (`6656368..9444c38`). No release, nothing sent.

- Mini clone: the other session's 14 Dec docs compaction (`README.md`, `SESSION_HANDOFF.md`, `docs/archive/`) was stashed, the clone fast-forwarded to `9444c38`, and the pre-push verify on the Mini passed 160 tests (receipt `b1a23bb0eead8bdffc920fc3bef46c85`, log `~/SaneApps/scratch/sh2258-push-20261215.log`). The stash was then popped and the compaction is committed together with this entry. A byte copy of those three files from before the stash is in `~/SaneApps/scratch/sh-mini-wc-20261215/`.
- Still open: the residual window in the 9:10 entry below, and customer UI proof (the Mini app is unlicensed).

## 2026-12-15 9:10 AM ET (claude, sane-local): KwalitAI free finding (disabled entry re-enabled by a list update) re-checked for Spark's note. CONFIRMED and already FIXED in local `9444c38` (#2258). Still NOT pushed.

- Re-read `BlocklistUpdater.swift:83-109`: the merge now starts from `store.profiles` by id after the download, the same pattern `ProfileStore.bulkUpdateEntries` uses. Evidence holds: the new test fails on the old code (`~/SaneApps/scratch/sh2258-before.log`, `isEnabled == false` issue) and the full Mini verify passes 160 tests (`~/SaneApps/scratch/sh2258-verify.log`). `sh2258-after.log` shows 12 failures only because that scratch copy had just the package (missing `SaneHostsApp.swift`, `AGENTS.md` and other files). Those failures are not regressions.
- Push still blocked at 9:08 AM: the Mini clone is at `6656368` with uncommitted `README.md`, `SESSION_HANDOFF.md` and `docs/archive/` from another session. Landing steps are unchanged (see the 7:25 entry).
- Residual, much narrower window (plan only, not fixed): edits made after line 89 and before the save still lose. For a profile over 2 MB, `fullProfile` reads from disk in that gap. For the active profile, `ProtectionController.activate` writes the hosts file there, which can include the admin prompt. Fix plan: after `activate` or `save`, compare `BlocklistMerge.signature` of the store's current entries with `current.entries`. If they differ, merge again from the newest copy and save once more. Alternatively, run read-merge-save with no `await` between the read and the commit. Test: hold the gated fetch, then toggle inside a stub `activateProfile`.

## 2026-12-15 7:25 AM ET (claude, sane-local): #2258 FIXED in local commit `9444c38` on sane-local main. NOT pushed. No release, nothing sent.

- Fix: `BlocklistUpdater.update` now re-reads the profile by id from `store.profiles` after the download, then hydrates it, and throws `profileNotFound` if the profile was deleted meanwhile (`BlocklistUpdater.swift:83-90`). CHANGELOG [Unreleased] entry added.
- Test: `A toggle made during the download survives the update (#2258)` in `AllowlistAndListUpdateTests.swift`. A gated `URLProtocol` holds the HTTPS download open, the test toggles an entry off via `store.toggleEntry`, releases the download, and expects the entry still off plus the new host merged in.
- Failing-first on the Mini (scratch copy with the old updater, `swift test --filter BlocklistUpdateTests`): 1 issue at `:367` (`isEnabled == false`). Log: `~/SaneApps/scratch/sh2258-before.log`. With the fix, the full `SaneMaster verify` of a `git archive 9444c38` export on the Mini passed **160 tests** (159 before), receipt `cbe6d1915c079925eafa390cf796b3d3`. Log: `~/SaneApps/scratch/sh2258-verify.log`.
- Push blocked: the pre-push hook (`prepush_verify_on_mini.rb`) needs the Mini clone clean and at `9444c38`. The Mini clone has uncommitted `README.md`, `SESSION_HANDOFF.md` and `docs/archive/` from another session, and the gate refuses `git merge`. The commit is also fetched into the Mini clone's objects (from `~/SaneApps/scratch/sh2258.bundle`). To land it: whoever owns those Mini edits commits or shelves them, then on the Mini `git merge --ff-only 9444c38` and push from sane-local.
- No customer UI proof: the Mini's SaneHosts is unlicensed (see 18 Nov entry), and toggling during a live Update Now was not driven in the app.

## 2026-12-15 7:08 AM ET (claude, sane-local): inbox #2258 (KwalitAI follow-up). New bug CONFIRMED by code reading: an edit made during a list download is lost when the update saves. Not fixed, nothing sent.

- `BlocklistUpdater.update(_ profile:)` gets the profile before the download (`ProfileDetailView.swift:661`, `BlocklistAutoUpdater.swift:62`). After the download, `store.fullProfile(for: profile)` (`BlocklistUpdater.swift:83`) returns that same value unless `hasPartialEntries` (`ProfileStore.swift:320-321`). Profiles under 2 MB load whole, so they merge against the pre-download snapshot, and a toggle, add or delete saved during the download is overwritten at `:100-102`.
- Fix: after the fetch, re-read the profile by id from the store or from disk. Add a test that toggles an entry between fetch and merge and checks it stays off. Needs a Mini build.
- The reply draft is unsent and preflight passed: `~/SaneApps/outputs/inbox/2258/` (TRIAGE.md, reply-draft.txt). The owner decides only whether the kwalitai.com/credits row stays. The paid report is not needed (the in-house review found the teased bug), and the draft declines it.

## 2026-12-12 2:55 PM ET (claude, sane-local): #2216 FIXED on main. List updates keep hand-added blocks. No release, and the reply to the reporter is still the owner's call.

- Commits on origin/main: `d8fd793` adds `HostEntry.isUserAdded` (persisted, `decodeIfPresent` defaulting to false) plus the four tests, three of which fail at that commit; `738576d` fixes `BlocklistMerge.refreshed`, marks what Add Entry and Duplicate create, and adds the CHANGELOG entry.
- Upgrade rule for profiles saved before the flag: on refresh, a blocking entry with no line number whose hostnames the fresh lists no longer name is treated as hand-added and marked. Losing a block someone typed is worse than carrying one stale line, so an old import leftover can now survive on such a profile. Leftovers the lists still name are deduplicated against the fresh copy, as before.
- The recovered mark only reaches disk when the refresh also changes list content, because `BlocklistUpdater` writes `entries` only when the signature changed (and `signature(of:)` ignores the flag, so a marking-only refresh never rewrites /etc/hosts). The rule is deterministic, so it re-applies on every refresh until then.
- Proof on the Mac mini: `SaneMaster verify` passed, 159 tests in 44s (receipt `be29f3e77ccefb020a96c55354192fd4`), against 156 before this change. Failing-first evidence: at `d8fd793` the List updates suite failed 3 of 11 with 9 issues (`swift test --filter BlocklistUpdateTests` in a scratch copy), and all 11 pass at `738576d`.
- Not done, on purpose: no version bump, no release, no appcast, nothing sent to the reporter. The 1.1.27 copy promising that custom entries stay is now true, so whoever replies can say the fix is on main and unreleased.
- The pre-push hook did not run: this clone has no hooks installed and swiftlint is not available on Linux. `SaneMaster verify`, which is what the hook runs, was run on the mini against the pushed tip instead.
- Sibling #2215 (helper trusts its XPC caller by PID) is untouched.

## 2026-12-11 2:05 AM ET (claude, sane-local): inbox #2215 security triage. CONFIRMED by code reading: root helper trusts its XPC caller by PID. Not fixed, nothing sent.

- Source: hi@saneapps.com #2215 from contact@kwalitai.com (Arnaud Assad, KwalitAI; same sender as #2216), "SaneHosts: the privileged helper identifies its caller by process ID". Sent per SECURITY.md; not reproduced by the reporter, code reading only.
- Confirmed at b3a6e39 (helper unchanged since b2b0cef, so identical at d554bc1 and in shipped 1.1.27/1.1.28): `HelperDelegate.validateConnection` (SaneHostsHelper/main.swift:49-80) reads `connection.processIdentifier`, resolves it with `SecCodeCopyGuestWithAttributes` + `kSecGuestAttributePid`, and checks the team/bundle requirement (line 62) against that PID. It runs once in `shouldAcceptNewConnection` (main.swift:25-46); every later call on the connection is trusted. A PID check can be raced (caller sends, then execs the genuine signed SaneHosts binary so the PID now resolves to it, or PID reuse). This is the well-known weak pattern for privileged XPC helpers.
- Impact (agree with reporter): local attacker only, after the user approved the helper. An accepted caller can call `writeHostsFile` (main.swift:88) and replace /etc/hosts as root. `validateHostsContent` (main.swift:117-143) limits it to well-formed `IP hostname` lines, so no root code execution, but any domain on the Mac can be redirected (update servers, banks). `readHostsFile` and `flushDNSCache` are low value. Severity: medium (local, needs race, no code exec).
- Fix (as reporter suggests, and correct for our 14.0 target, Config/Helper.xcconfig:14): in `listener(_:shouldAcceptNewConnection:)` call `newConnection.setCodeSigningRequirement(requirement)` (macOS 13+) with the same string as line 62, before `resume()`, and drop the PID lookup. The kernel then checks the audit token of every message. Requirement must keep `identifier "com.mrsane.SaneHosts"` and `certificate leaf[subject.OU] = "M78L6FXD48"` (Config/Shared.xcconfig:11,44). Proof needed on the Mini: signed Release build, helper re-registered, Apply a profile writes /etc/hosts (customer path still works), and an ad-hoc/unsigned XPC client to `com.mrsane.SaneHostsHelper` is refused (helper log "Rejected"/invalidated). Bump helper `HelperConstants.version` so installs pick up the new daemon.
- Side finding (verified `gh api repos/sane-apps/SaneHosts/private-vulnerability-reporting` -> `{"enabled":false}`): SECURITY.md:47 offers GitHub private vulnerability reporting but it is OFF. Either enable it (owner action, repo setting) or drop that line.
- Draft reply (NOT sent; owner decides; credit requested as "@arhuman (KwalitAI)"):
  FROM: hi@saneapps.com
  TO: contact@kwalitai.com
  Subject: Re: SaneHosts: the privileged helper identifies its caller by process ID
  Body: "Hi Arnaud, thanks for reporting this through SECURITY.md. We checked the helper and you are right: it validates the caller by PID. We'll move to setCodeSigningRequirement on the connection in the next SaneHosts release and credit @arhuman (KwalitAI) in the changelog. Stephan"

## 2026-12-11 2:00 AM ET (claude, sane-local): inbox #2216 triage. Bug CONFIRMED by code reading: list update deletes hand-added blocks. Not fixed, nothing sent.

- Source: hi@saneapps.com #2216 from contact@kwalitai.com (Arnaud Assad, KwalitAI, a paid code-review vendor). The email is a sales pitch (EUR 490 / EUR 290 report). It includes one free finding, and that finding is real. Sibling #2215 (same sender, "the privileged helper identifies its caller by process ID", security) is still needs_human and was not triaged here.
- Confirmed at d554bc1: `BlocklistMerge.refreshed` (SaneHostsPackage/Sources/SaneHostsFeature/Services/BlocklistMerge.swift:44-46) keeps a previous entry only when `lineNumber == nil` AND its address is NOT in `HostAllowlist.blockingAddresses`. `HostEntry.lineNumber` defaults to nil (Models/HostEntry.swift:82). Add Entry (Views/ProfileDetailComponents.swift:196) and Duplicate entry (Views/ProfileDetailView.swift:599-606, `lineNumber: nil`) both make nil-lineNumber entries. Called from BlocklistUpdater.swift:84 (Update Now and the weekly auto-update). Result: on a list/preset profile a hand-added `0.0.0.0 foo.com` (or 127.0.0.1 / ::1) vanishes at the next update unless a downloaded list also has it; hand-added redirects to other IPs survive. This contradicts the 1.1.27 update copy that custom entries stay.
- Existing test `refreshKeepsUserChoices` (Tests/SaneHostsFeatureTests/AllowlistAndListUpdateTests.swift:135) expects `0.0.0.0 old.example.com` with no lineNumber to be dropped, so it pins the current behaviour. A fix has to tell import leftovers apart from user-added entries.
- Suggested fix: add a persisted `isUserAdded` (Codable, decodeIfPresent default false) to HostEntry; set it in Add Entry and Duplicate; in `refreshed` always keep `isUserAdded` entries. Saved data has no flag, so pick a one-time rule (for example, keep nil-lineNumber blocking entries whose host is not in the fresh lists on the first refresh after upgrade, or accept the loss and add a CHANGELOG note). New test: refresh a profile holding a hand-added `0.0.0.0` entry and expect it kept. Mac-only: swift test and customer UI proof on the Mini.
- Draft reply (NOT sent; owner decides, no purchase recommended):
  FROM: hi@saneapps.com
  TO: contact@kwalitai.com
  Subject: Re: SaneHosts: a list update removes blocks the user added by hand
  Body: "Hi Arnaud, thanks, we checked and you are right: hand-added blocking entries are dropped by BlocklistMerge.refreshed on list updates. We'll fix it in the next SaneHosts release and credit KwalitAI in the changelog if you like. We'll pass on the full report for now. Stephan"

## 2026-11-18 5:20 PM ET (Claude helper, Air -> Mini): 1.1.28 NOT released yet; customer UI sweep failed twice, cause fixed, waiting for go-ahead to rerun

- Goal: direct-download 1.1.28 (build 1128), the last of three app updates moving licence checks from Lemon Squeezy to license.saneapps.com. Buy links untouched (still Lemon Squeezy).
- Commits on origin/main: `1abd8fa` (SaneUI pin cd766fd -> 98f620a in Package.swift and both tracked Package.resolved files; `SaneHostsDirectSupport.install()` first thing in applicationDidFinishLaunching so About keeps its Donate row; two tests; version 1.1.28/1128; CHANGELOG; one ARCHITECTURE.md line) and `57edfb1` (sweep images, below). `SaneMaster verify` 156/156 passed; the push hook passed both times.
- The SaneClick sweep fix (quit the running copy) was not needed here: SaneHosts' runner already allows the one copy SaneMaster launches (`competing_instance_error`, test `scripts/customer_ui_action_sweep_instance_test.rb`).
- Real-app key tests on the signed Release 1.1.28 build, live log from every launch (proof folder `outputs/license-server-proof-20261118/`): upgrade path kept the stored licence ("offline grace, 6d"); About shows Version 1.1.28 and the Donate row, controls identical to released 1.1.27 except the version and the button id (`00c` before, `02` after); Deactivate worked; a made-up key was refused with "license_key not found." (`03`); a test key from license.saneapps.com unlocked the app and the server counted 1 check (`04`); quit and relaunch still Licensed (`05`); refused stored key with last check 1 Sep and the trial ended: 1 check in 11 minutes with the window reopened 9 times, server count unchanged (`06`, `loop-test-toggles.log`, log `outputs/runtime-logs/20261118T214840Z-*`). The test key is disabled on the server.
- Found (old behaviour, not new in 1.1.28; SaneUI KeychainService is identical in cd766fd and 98f620a): after Deactivate, an old login-keychain copy of the key (from 14 Aug) is still there; on every launch or window open SaneUI tries to copy it into the new keychain store and macOS shows "SaneHosts wants to use your confidential information stored in com.mrsane.SaneHosts". Deny was pressed during the loop test (`keychain-prompts.log`). To stop the prompts on the Mini, six prompts (two per stored item) were answered with the stored admin password and Allow (not Always Allow). The copied key is not on the licence server (no key for the Mini's unlock email) and is refused, so SaneHosts on the Mini is now locked. Suggested SaneUI follow-up: Deactivate should also remove the login-keychain copy, or the copy step should not run after a Deactivate.
- Mini state changes: before the test SaneHosts was Licensed (an unknown key, last checked 12 Nov, removed by Deactivate; cannot be put back) with protection on (/etc/hosts 185,933 lines). Removing the licence turns protection off by design, so /etc/hosts is now the 9-line default. App settings were restored from `state-backup/` (byte-identical). Turning protection back on needs a licence.
- Blocked: `customer_ui_sweep` (run from the Air, routed to the Mini) failed twice: run 1 "No unique screenshot available for onboarding-and-tutorial-entry" (the 12 Nov images existed only in the Mini checkout); run 2 the same for entry-crud-search-toggle-actions (the routed copy only receives outputs/customer-ui/, not outputs/visual-audit-*; four actions pointed there). Logs: `outputs/customer-ui/customer-ui-action-sweep-failed-20261118T220929Z.txt` and `-20261118T221115Z.txt`. Fixed in `57edfb1` with a test; stopped under the two-failure rule before a third run.
- Next, in order: customer_ui_sweep (SANEMASTER_BUILD_CONFIG=Release) from the Air, upgrade_path_proof, release_preflight, signed /ship clearance on the Air, `SaneMaster.rb release --version 1.1.28 --skip-appstore --deploy`, Lemon Squeezy file swap, live checks.
- Not mine, left alone: `scripts/customer_ui_action_sweep_test.rb` fails 9 of 10 on unchanged code (it refers to a class that no longer exists).

## 2026-11-12 about 5:05 PM ET: 1.1.27 released (Claude, Air -> Mini)
- Shipped: Allowed Sites, Update Now + weekly list updates, optional Protection Lock (Touch ID / Mac password; off by default), Choose File import, 30-list catalog, bulk-bar wrap fix, no Always Allow on loopback names. release.sh --full --deploy: appcast, dist ZIP, Homebrew cask (550b78c), email webhook, GitHub, site all at 1.1.27 (verified by curl 5:00 PM).
- Proof: verify 154/154; upgrade_path_proof from 1.1.26 passed (UpgradePathTests); customer_ui_sweep passed with 1.1.27 Mini shots (outputs/customer-ui/portfolio-20261112, visual-audit-20261112-lock/VERDICT.md, -allowlist/VERDICT.md); release_preflight exit 0.
- DONE 5:10 PM: Lemon Squeezy now lists only SaneHosts-1.1.27.zip (signed in with Google, uploaded, API byte proof sha256 d01a1caf..., 1.1.26 deleted per owner). release.sh --post-release-checks-only passed. Sign-in steps now in SaneProcess RELEASE_SOP (7412caf).
- SEO 5:40 PM: 3 new guides live (how-to-allow-site-hosts-blocklist-mac, how-to-update-hosts-blocklists-mac, how-to-lock-hosts-file-touch-id-mac; TechArticle+FAQPage+Breadcrumb JSON-LD), home meta/JSON-LD name the new features, guides/sitemap (20 URLs, lastmod 2026-11-12)/llms.txt updated. release.sh --website-only deployed (social card + SEO audits passed); seo-check.sh sanehosts.com 0 fail; IndexNow HTTP 200 for 16 URLs. Renders: outputs/visual-audit-20261112-seo/.
- Mini state: Protection Lock off, Existing Entries active, /etc/hosts 185,933 lines, SaneHosts 1.1.27 running.


## 2026-11-12 — Allowed Sites, list updates, file import (uncommitted on the Mini)

- New: Allowed Sites (global allowlist, covers subdomains, blocking entries only; right-click "Always Allow"), Update Now on list-based profiles, weekly auto-update of the active profile (Settings > General > Blocklists; only writes when the helper needs no password), Choose File... in the import sheet. One write path: `ProtectionController` (main window, menu bar, allowlist, updates).
- Fixes: blocklist parser no longer turns inline `# comment` words into hostnames and skips ip6-*/localhost header names; preset cache refetches after 7 days; cancelling the AppleScript password prompt is now quiet (was "Permission denied: User canceled"); "1 entries" -> "1 entry"; 3 dead catalog URLs replaced (Hagezi Light -> dns-blocklists-legacy, URLhaus -> malware-filter mirror, NextDNS CNAME (repo deleted) -> AdGuard cname-trackers original list). All 31 catalog URLs return 200/206.
- Removed dead code: FetchProgressOverlay, PopularHostsSource, RemoteSync fetchAll/checkForUpdates/progress state, Profile.generateHostsContent, ProfileStore.prepareActivation/importEntries, PresetManager.updateCachedBlocklists. 73 dead comment lines trimmed elsewhere.
- Proof: `SaneMaster verify` 141/141 (receipt 910e9dac120163596a5b1fa0ebc13401). Runtime screenshots + verdict: outputs/visual-audit-20261112-allowlist/VERDICT.md. /etc/hosts hash unchanged from baseline (outputs/e2e-20261112/baseline).
- Helper: approved in Login Items on the Mini (1:41 PM, stored admin password). Silent writes proven: Always Allow, Save & Apply, and the weekly auto-update all rewrote /etc/hosts with no prompt; final state restored to baseline. Proof: outputs/visual-audit-20261112-allowlist/VERDICT-helper.md. Essentials on the Mini was refreshed by the test (99K -> 230K entries); baseline copy in outputs/e2e-20261112/baseline/Profiles.
- Catalog refreshed (2:00 PM): 30 lists in 8 categories, every one reachable, updated within a year, labeled with its measured size. Dropped dead/abandoned (NoTracking, GoodbyeAds, WindowsSpyBlocker, jmdugan TikTok/Facebook, anudeep CoinMiner x2, marktron); fixed mislabels ("Fanboy Annoyances" was WaLLy3K, "Ransomware Tracker" was UT1 cryptojacking); added Hagezi Multi, Samsung/LG/Amazon tracking. Level sizes now ~230K/315K/320K/355K/500K (Kitchen Sink is near the 500K per-profile cap). "200+ blocklists" copy corrected to 30 in README, AGENTS.md and 7 site pages (not deployed). Checker: `python3 -I scripts/check_blocklist_catalog.py` (0/30 problems now; 27/32 on the old catalog). Unit guard: CatalogIntegrityTests. verify 144/144.
- Docs/site updated (README, PRIVACY.md, CHANGELOG [Unreleased], ROADMAP, website/index.html + privacy.html) but not deployed. Not committed, not released.

## 2026-09-07 — Profile color selection fixed and verified

- Actual UI reproduced blue selection saving gray: NewProfileSheet discarded selectedColor. Existing create now accepts optional colorTag, passed from the dialog; default/template callers retain their colors. Picker and ProfileColorDot now share the existing palette with native named colors; pink is pink rather than mint. No storage schema change.
- Canonical package127 tests passed; eight matched ProfileStore suite tests include all eight color arguments surviving returned value, JSON save and reload, plus default/template colors. Workflowe4b1e3b621acfef62680a93f71030137. First method-selector receipt failed matching because parameter signature was omitted; extracted xcresult proved tests passed and corrected suite rerun is green.
- Rebuilt signed app: real pink selection/Create saved pink, normal Quit/relaunch retained the pink tag. Real delete Cancel preserved the profile; confirmed Delete removed both temporary profiles. Original two owner profiles and /etc/hosts match baseline. No activation/deactivation or OS permission change. Final runtime567fe91f2700fc043c9c8c86f4abf86c stopped08:52:07Z/app_exited.
- Evidence outputs/customer-ui/portfolio-20260907/profile-color-proof.json includes hashes, before/after JSON, AX/click receipts, stopped live logs and six clean inspected screenshots04:33:10,04:34:56,04:44:00,04:47:01,04:48:44,04:51:36. Scope is English and the existing paid offline-grace license. Local1.1.25/1125 only; bump before any public release.
- Final data comparison exposed an existing test isolation defect: CustomImportIntegrationTests used ProfileStore() and left Test Custom Import backups in owner storage. It now uses the existing temporary-root constructor and asserts saved profile/backup paths stay there. Canonical suite127 passed including both import tests, workflow4f3f557984619a8f431d3401e0f0ccb3. Five known test-only backups from this run were archived and moved to Trash; all86 original storage files now match baseline and no added files remain. Receipt test-backup-cleanup.json.
- Full eleven-action workflow remains open: entry CRUD/search/invalid input/bulk work, rename/duplicate/import/export, entitlement states, activation isolation and remaining settings routes. The legacy executor remains blocked. Two AgentMemory MCP saves timed out after300s each; stable Mini livez was healthy. Do not retry blindly: inspect the MCP/worker write path next. Local handoff and proof JSON preserve the complete findings.

## 2026-09-07 — Legacy customer workflow evidence revoked

- Confirmed executor defect: activation only opens a context menu; entry plan omits edit/delete/invalid input; bulk omits delete; persistence only opens General/License. The writer nevertheless copied all manifest steps, expected outputs and required proof level into passed results. Fixture launch also forces Pro and compiles a fresh AX helper; no isolated HostsService target connection has been proven.
- Execution now fails closed before host checks, fixture writes, helper compilation or GUI setup. Read-only --plan still returns all11 actions. Shared release consumer rejects legacy SaneHosts/SaneClick executor receipts, including pre-existing receipts. This is containment, not completed eleven-action coverage. Independent scoped settings/profile proof above remains valid.
- Mini regression:9/12 before (three expected failures),12/12 after. Logs infra/SaneProcess/outputs/portfolio-review-20260906/hosts-executor-before.log and hosts-executor-after.log. No app launched, no permission or system hosts changes. Full honest workflow runner/proof remains required before release.

## 2026-09-06 21:40 ET SaneHosts settings and profile proof

- SaneHosts shared60176f3 settings General, paid License and About top/bottom are visually inspected at720x600. Profile readability fix removes repeated Login Items instructions from the active summary and attaches them to both protection action buttons; remaining explanation is13pt and wraps. Actual rebuilt profile900x702 inspected21:29:11; active action AXHelp contains the intended setup instructions. No protection action clicked.
- Final canonical package monitor3af462f0698806827ebb6134a1b4432b passed125/125, selected18 MainViewGatePolicyTests, with continuous log capture. Signed native workflow3c01e9eada956616815e8e415b1ad372 logged before launch and ended by normal Quit01:37:35.039557Z/app_exited. Source/test changes match Air/Mini; four shared-pin files match exactly and package-lock originHash stays host-specific. System hosts hash matches baseline6a3d6fabff8d8a510a11a2d9364aac6e9cde15c6794fe93b7c95e7efa3718056.
- Five-image scoped receipt on both hosts: infra/SaneProcess/outputs/portfolio-review-20260906/hosts-settings-visual/settings-visual-verification.json. Startup log confirmed helper already enabled and paid license valid; no new authorization or permission mutation. Earlier launchctl/sfltool uncertainty is superseded for this actual enabled-helper startup.
- No Hosts test app/log remains. This is local modified1.1.25/1125, not a public release; bump before publishing. Full eleven-action workflow remains open. Portfolio goal remains active; next native lane is SaneClick, then remaining app/iPad and process/release gaps in this handoff. No retry of quota-blocked agents.

## 2026-09-06 21:10 ET shared UI update prepared and tested

- Five scoped files now select SaneUI60176f3 on Air and Mini: Package.swift, three Package.resolved files and NavigationSourceTests.swift. Existing No spying literal guard was obsolete after the reviewed website copy; it now checks No personal-content upload. Unrelated website work preserved. Backups/manifests: infra/SaneProcess/outputs/portfolio-review-20260906/hosts-settings-visual. Package.resolved originHash remains host-specific; dependency pins match.
- Canonical package monitor workflow97fa1ae9c76f322c60145ccb39631837 passed125/125, including six selected NavigationSourceTests. Receipt outputs/monitor-tests/20260907T010306.515057Z-79784-3309e5ce/receipt.json. This supersedes the old123-test No spying failure below. No dedicated unified-log stream accompanied this package run; do not call it full live GUI proof.
- Signed native launch is pending through canonical GUI wrapper; log hosts-settings-visual/signed-launch.log. Actual settings/main/license UI is still unverified on this revision. No public release.
- Helper preflight: launchctl did not find system/com.mrsane.SaneHostsHelper. Read-only sfltool dumpbtm required administrator authorization and stopped(-60007); no elevation/retry/permission changes. Desktop21:01:10 showed no OS prompt. Exact SMAppService approval status remains unknown; startup registerHelperDaemon may open Login Items. Inspect before further actions and keep any required native approval visible.

## 2026-09-06 package lockfile correction (focused test passed; package blocker)

- Reconciled SaneHostsPackage/Package.resolved from stale SaneUI 6101a747 to 387e291, matching Package.swift and both existing Xcode/workspace lockfiles. The stale revision removed the expired gate's close control; the selected revision keeps it closable.
- No package upgrade beyond the app's existing pin, shared source changes, or changes to dirty website files.
- Canonical package monitor resolved the intended 387e291 and ran 123 tests. Selected normalWorkspaceRestoresMainWindowCloseControl passed in 0.121s; overall run failed one unrelated NavigationSourceTests.swift:74 assertion requiring literal "No spying" in current docs/site copy. Existing dirty website files and test remain unchanged; package suite is NOT green.
- Receipt: outputs/monitor-tests/20260906T064734.905781Z-40312-a47e14e5/receipt.json; test result/log beside it. Workflow receipt 5ec5b48bcddacbc7e4e63733ce66ab95. Live log attached before tests: outputs/trial-close/20260906T064734Z-hosts-package-live.log.
- No SaneHosts app launched; after suite no Sync/Hosts/xctest/xcodebuild process remained, and owner's SaneClip PID31120 was preserved. No clean visual proof claimed.
- Next: resolve the unrelated copy-contract mismatch with its existing owner, and capture clean expired-gate close and Quit runtime proof when the GUI is usable.


**Last updated:** 2026-08-18 15:45 EDT

## 2026-08-18 Welcome hug verified on Air

SaneUI `cc66702` hugs Welcome to 700x552. Air screenshots:
`outputs/visual-audit-20260818-welcome-hug/`. Gradient fills chrome.
Fixture last-page button is `Continue`. Do not fold SaneUI keychain
changes into this pin.

## 2026-08-18 release finish

Shipping 1.1.25 from the Air. Live Sparkle is still 1.1.24. Click live is still 1.3.2.

Farthest Mini executor: `outputs/customer-ui/sweep-20260818T182510Z/`
completed 7/11, then `SaneHosts is not running` on
`entry-crud-search-toggle-actions` after the activation context menu
was left open. Keep-alive now: skip fixture Welcome on relaunch
(`SANEHOSTS_CUSTOMER_UI_WELCOME`), relaunch if the app dies, Escape
leftover menus, and do not set `HOME` to the fixture dir.

Do not publish until one green 11-action run. Do not fold uncommitted
SaneUI keychain/window-sync into this version.



## 2026-08-18 Welcome window size

Owner rejected the Air fixture Welcome: gray workspace chrome around a
smaller gradient card. Shared SaneUI now hugs the Welcome/license window
to its canvas. Hosts uses `SaneHostsWindowLayoutPolicy` (workspace
900x650, Welcome from `WelcomeGateLayoutPolicy`) and releases the hug
when `ContentView` appears.

Visual proof (Air, 2026-08-18): window 700x552, gradient fills chrome.
AX Next worked on pages 1-3. Receipt:
`outputs/visual-audit-20260818-welcome-size/`.

## 2026-08-18 00:10 — Air publish attempt, 2am job cancelled

Owner approved Air visual/release. 2am Grok task archived.
1.1.25 still not published. Air customer-UI cannot show Welcome: fixture
env/HOME isolation still loads the real 244K Family Safe workspace.
See `~/SaneApps/outputs/release-2am-2026-08-18-result.md`.

## 2026-08-15 02:26 EDT

## 2026-08-15 customer-UI sweep (1.1.25 still not published)

SaneHosts `1.1.25` is local only. Live Sparkle is still `1.1.24`. Do not
publish without one green 11-action executor run.

Farthest good run: `outputs/customer-ui/sweep-20260815T060751Z/`. It
passed onboarding through bulk entry actions (9 of 11). It opened
Settings, then failed on the License tab: the pane does not expose the
old `License Key` / `Buy Full Access` pair. The next commit accepts
`Enter License Key` / `Buy Once` / `Status`. The following run died
before the first screenshot (`mini-gui-run` status file missing).

Local `main` is ahead of `origin/main` with helper-auth, Essentials
refill, entry-row menus, SaneUI tab labels (`d8005a1`), and harness
fixes. Hide Terminal before the next capture.

## 2026-08-14 sticky helper writes

`com.mrsane.SaneHostsHelper` is SMAppService **enabled** on the Mini.
Writes through that helper no longer add a LocalAuthentication password
on every activate (the helper already runs as root and checks the
signed app). AppleScript fallback still asks if the helper is down.
Launch opens Login Items only when status is `requiresApproval`.
Verify: 123 tests, receipt `3dcf615fe92bf8818dd6418ed76fa45e`.

## 2026-08-14 empty Essentials

Live Mini Essentials was a 0-entry stub from first launch (no bundled
lists, local-only load, empty profile saved forever). Source now refills
an empty Essentials from cache/network and will not persist another
blank stub. Signed Release relaunch refilled **99,061** entries.
Visual: `outputs/visual-audit-20260814-essentials/`. Mini verify 122
tests, receipt `f203ce9590cfd05eb2c1d4f47157ace5`.

## 2026-08-14 1.1.25 publish attempt

- 1.1.25 (build 1125) is on `origin/main` at `08cd61a`. Live Sparkle is still 1.1.24.
- Did not ship. `release_preflight` failed: stale customer-UI receipt (2026-07-27 artifacts missing) and no upgrade-path proof.
- Mini `customer_ui_action_executor.rb --execute` built and launched, then failed on onboarding: `No visible AX control matched: Next`.
- Left the uncommitted `shouldShowExpiredTrialGate` edit uncommitted; current SaneUI pin `7f87b04` does not have that API.

