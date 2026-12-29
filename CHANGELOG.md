# Changelog

All notable changes to SaneHosts will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.32] - 2026-12-29

SaneHosts 1.1.32 uses much less memory with large blocklists.

- SaneHosts now reads a large profile in full only while you search or select in it. On our test Mac with a large profile, memory use fell from 261 MB to 95 MB.
- The anudeepND Ads list has not been updated for a year, so the catalog now offers Hagezi Pop-Up Ads instead. Profiles you already made keep their entries.

## [1.1.31] - 2026-12-26

SaneHosts 1.1.31 marks its rules in the hosts file. Switching profiles or turning protection off now updates that section to preserve entries added by you, Docker or a VPN.

- Turn Off Protection does nothing when nothing is on.
- A hosts file that can't be read is never written over, and your profiles still show.
- A full disk or a power cut while the password prompt is used can no longer leave half a hosts file.
- The built-in blocklists can only block. If your own list starts sending sites to another address, SaneHosts asks first. The weekly update leaves such lines out.
- Edits to the active profile apply right away, and SaneHosts tells you if they could not be applied.
- List updates keep the lines you edited, and keep IPv4 and IPv6 lines for the same site.
- Search covers every entry of a large profile.
- A protection level is no longer made with lists missing. SaneHosts names the list that did not download.
- Deleting several entries asks first. A copy of the profile is kept before that and before each list update.
- Exporting several profiles no longer replaces files with the same name.
- When something can't be saved, the window stays open and says why.
- When you open the main window after the trial ends, SaneHosts tries to turn off this account’s protection. If the change fails, you can retry.
- The welcome guide no longer closes by itself on first launch when SaneHosts is already unlocked.
- Quit works while SaneHosts is asking you to confirm something.

## [1.1.30] - 2026-12-17

This update no longer sends anonymous usage counts. The welcome screen's privacy page now says so. SaneHosts also has a new, sharper app icon.

- Setapp build only: it now installs its own helper
  (`com.mrsane.SaneHosts-setapp.SaneHostsHelper`) that accepts only the Setapp
  app. Before, it shared the direct download's helper label, so on a Mac that
  already had the direct app it skipped installing its own helper and the
  direct helper refused it. The direct download's helper, its label and its
  caller check are unchanged from 1.1.29. Setapp framework 5.6.0.

## [1.1.29] - 2026-12-15

- Security: the helper that writes `/etc/hosts` now has macOS check the
  SaneHosts signature on the connection itself, for every request, instead of
  looking the caller up by process ID. Helper version 1.0.1. Thanks to
  @arhuman (KwalitAI) for the private report.
- Fixes a list update deleting blocks you added by hand. **Update Now** and the
  weekly update keep every entry you typed or duplicated, `0.0.0.0`,
  `127.0.0.1` and `::1` blocks included. Entries saved before this release
  carry no mark, so a blocking entry with no line number that none of your
  lists name any more is kept as yours. Thanks to KwalitAI for the report.
- Fixes a list update undoing changes you made while it downloaded. An entry
  you turned off, added or deleted during **Update Now** or the weekly update
  now stays that way once the update saves.

## [1.1.28] - 2026-11-18

License checks are more reliable. A problem on the license server can no
longer lock an app you paid for.

## [1.1.27] - 2026-11-12

- Adds **Allowed Sites**: list sites that should never be blocked, even when a
  blocklist includes them. Each site covers its subdomains, and the list applies
  to every profile. Right-click any entry and choose **Always Allow** to add it.
- Adds **Update Now** on list-based profiles, plus a weekly update for the
  active profile (Settings > General > Blocklists). Updates keep entries you
  turned off, keep your custom redirects, and change nothing if a list fails to
  download. The weekly update only writes when it needs no password prompt.
- Adds an optional **Protection Lock** (Settings > General): when on, turning
  protection off, switching profiles, editing the active profile and changing
  Allowed Sites ask for Touch ID or your Mac password. Turning the lock off asks
  too. Turning protection on never asks.
- Adds **Choose File…** to the import sheet for hosts files and one-domain-per-line lists.
- Protection levels now download a fresh copy of a list once the saved copy is
  a week old, instead of reusing the first download forever.
- Refreshes the blocklist catalog: every list is now reachable, updated within the
  last year and labeled with its real size. Replaces dead or abandoned lists
  (NoTracking, GoodbyeAds, WindowsSpyBlocker, jmdugan TikTok/Facebook, CoinMiner,
  marktron) with maintained ones, fixes mislabeled entries, and adds Hagezi Multi
  plus Samsung, LG webOS and Amazon device tracking lists. 30 lists in 8 categories.
- Fixes list imports turning words from inline `# comments` into blocked
  hostnames, and skips machine names like `ip6-localhost` found in list headers.
- The import sheet footer now says what will actually be imported when a custom
  URL or file is set.
- Fixes the bulk selection bar wrapping its count onto three lines.
- Always Allow is no longer offered for loopback names such as ip6-localhost,
  which would have removed a standard line from the hosts file.

## [1.1.26] - 2026-09-08

- Keeps a paid unlock in place after an update, so you do not have to enter your license key again.

## [1.1.25] - 2026-08-15

- Fits the first-run Welcome window to its canvas so the card is not
  sitting inside leftover workspace chrome.
- Keeps every feature available for 14 days, then turns protection off
  and asks to buy once. There is no free forever mode.
- Refills an empty first-run Essentials profile instead of saving a blank stub.
- After you allow SaneHosts in Login Items once, switching profiles does not
  ask for your password each time.
- Fixes DNS refresh after an administrator-authorized fallback hosts write by
  keeping the cache commands inside the same privileged operation.
- Restores the main window close control when cached license state replaces the
  expired-trial gate with the normal workspace.
- Records a DNS refresh only after both cache commands complete successfully.
- Prevents concurrent first-run loading from creating duplicate Essentials and
  Existing Entries profiles.
- Makes protection-level rows, sidebar profiles, and host entries work with
  VoiceOver and other macOS Accessibility controls.

## [1.1.24] - 2026-07-27

Improved trial-ending guidance.

## [1.1.23] - 2026-07-18

Fixed: SaneApps Everything Bundle licenses now unlock Pro correctly in SaneHosts.

---

## [1.1.22] - 2026-07-15

Fixed: very large blocklists like Kitchen Sink and Steven Black Unified now activate reliably. The active-profile card explains that protection stays on when the app quits, the action is now Turn Off Protection, and deleting a profile asks first. Thanks again to a sharp-eyed customer.

---

## [1.1.21] - 2026-07-14

Fixed: the Pro Features padlock in the sidebar now opens once Pro is active. Thanks to a sharp-eyed customer report.

---

## [1.1.20] - 2026-07-04

Important update to onboarding, licensing, and reliability. Recommended for all users.

---

## [1.1.19] - 2026-06-22

Pro is now free to try for 14 days. Basic remains included after the trial.

---

## [1.1.18] - 2026-06-22

Pro is now free to try for 14 days. Basic remains included after the trial.

---

## [1.1.17] - 2026-06-21

Adds a clear 30-day Pro trial countdown and upgrade path after the trial ends. Keeps paid Pro users unaffected and preserves Basic/Pro routing during the trial. Removes retired distribution cruft and keeps the release surface leaner.

---

## [1.1.16] - 2026-06-03

Improves profile management reliability and keeps Basic/Pro gates, remote import, merge, activation, and deactivation surfaces consistent after the main window UI cleanup.

---

## [1.1.16] - 2026-06-04

Improves profile management reliability and keeps Basic/Pro gates, remote import, merge, activation, and deactivation surfaces consistent after the main window UI cleanup.

---

## [1.1.15] - 2026-06-01

Enables the 30-day Pro trial for direct-download users so first-run onboarding and Basic/Pro gating match the shared SaneUI license model.

---

## [1.1.14] - 2026-05-25

Fixes the first-run tutorial overlay and Tahoe dark-mode readability, reduces launch memory for very large saved profiles, and hardens remote import, activation, deactivation, export, duplicate, merge, and DNS-refresh paths so profile state stays consistent under heavier use.

---

## [1.1.13] - 2026-05-25

Improves Tahoe readability, keeps the included Basic profile available, and prevents long IP addresses from wrapping in the Entries table.

---

## [1.1.12] - 2026-05-19

Fixes license-key paste reliability in activation and settings.

---

## [1.1.11] - 2026-05-09

Improves first-launch and settings navigation reliability, keeps direct-download install handling consistent, and verifies release signing before launch.

---

## [1.1.10] - 2026-05-09

Adds the macOS utility app category to release metadata so system and distribution checks classify SaneHosts correctly.

---

## [1.1.9] - 2026-05-05

Hardens remote blocklist imports, hosts file validation, local profile storage permissions, and helper fallback paths. Clarifies privacy disclosures while keeping hosts data local, and refreshes Basic/Pro UI copy so release surfaces stay readable, privacy-first, and consistent.

---

## [1.1.8] - 2026-04-15

Updates Pro pricing screens so onboarding and upgrade prompts consistently show the current $14.99 one-time unlock, and refreshes release metadata for the direct-download channel.

---

## [1.1.7] - 2026-04-09

Fixes Settings routing from the menu bar and Dock so the settings window reopens reliably.

---

## [1.1.5] - 2026-03-14

Shared settings layout now matches the rest of the app.
Added in-app diagnostics-backed bug reporting.
Improved direct license activation reliability and messaging.
Fixed the release build failure caused by duplicate app icon resources.

---

## [1.1.6] - 2026-03-28

Fixed menu bar and Dock navigation so SaneHosts opens reliably from a cold start.
Standardized Settings, About, and License screens for a cleaner and more readable layout.
Improved bug reporting, update controls, and overall polish across the app.

---

## [1.1.3] - 2026-03-04

Improved onboarding interaction reliability in Basic.

---

## [1.1.2] - 2026-03-04

Fix Essentials startup lockout in free mode; improve startup selection reliability; harden update/release channel integrity checks.

---

## [Unreleased]

### Added
- Product screenshots on website and README
- 14-perspective documentation audit with security fixes
- SaneProcess hooks for session management
- Centralized support email (hi@saneapps.com)

### Fixed
- Logger subsystem standardized to `com.mrsane.SaneHosts` across all services
- Force unwraps replaced with guard-let / nil coalescing (ProfileStore, ProfilePresets, MainView)
- `print()` replaced with `os_log` throughout codebase
- Website icon updated
- Tracked binary coverage file (`default.profraw`) removed from git

## [1.0.0] - 2026-01-21

### Added

#### Core
- Profile management (create, read, update, delete) with JSON file persistence
- Entry management (add, edit, delete, toggle) within profiles
- Profile activation via AppleScript with administrator privileges
- Automatic DNS cache flush after hosts file changes
- Data persistence in `~/Library/Application Support/SaneHosts/`
- Existing `/etc/hosts` entries auto-imported on first run

#### Protection Levels
- 5 curated protection tiers: Essentials, Balanced, Strict, Aggressive, Kitchen Sink
- Each tier bundles appropriate blocklists from 200+ curated sources
- Guided onboarding with coach mark tutorial for first-time users
- Welcome flow with philosophy page

#### Import & Export
- Remote URL import from 200+ curated blocklists (Steven Black, Hagezi, AdGuard, OISD, etc.)
- 10+ blocklist categories (ads, trackers, malware, social, adult, gambling, etc.)
- Custom URL import for any hosts-format blocklist
- Merge profiles with automatic hostname deduplication
- Export profiles as standard `.hosts` format files
- Smart auto-naming for combined blocklist imports
- URL health checks with visual availability indicators
- Domain-only blocklist format support

#### Bulk Operations
- Bulk enable/disable entries via selection mode
- Bulk delete selected entries
- Duplicate profiles
- Profile drag-to-reorder in sidebar

#### Menu Bar
- Menu bar icon with network status indicator
- Active profile name display
- Quick profile switcher dropdown
- One-click activate/deactivate from menu bar
- Hide Dock icon option (menu-bar-only mode)

#### UI & Polish
- Native SwiftUI design system with dark mode support
- App icon (dark blue gradient with cyan network symbol)
- Keyboard shortcuts (Cmd+N, Cmd+I, Cmd+E, Cmd+D, Cmd+M, Cmd+Shift+A, Cmd+Shift+D)
- Source freshness indicator (days since last sync)
- Entry count display on profiles in sidebar
- Search and filter across large profiles (handles 100K+ entries)
- Color-coded profile types (blue for remote, purple for merged)
- Dock menu with Settings and Open actions
- Full menu system (New Profile, Import Blocklist, Deactivate All)

#### Performance & Reliability
- Optimized for 100K+ entry profiles with single-pass counting
- 300ms search debouncing for large datasets
- Background thread DNS flush
- Crash resilience with automatic backup/recovery (3 backups per profile)
- Background thread profile loading to prevent launch hangs
- NotificationCenter sync replacing 1-second polling

#### Security
- Hosts file modifications require admin authentication
- Touch ID / LocalAuthentication support (with AppleScript fallback)
- XPC protocol scaffold for privileged helper
- Comment newline injection sanitization
- HTTPS warning for HTTP blocklist URLs
- Hardened runtime enabled
- Code signed and notarized by Apple
- DEBUG bypass for auth in debug builds

#### Distribution
- Sparkle auto-update framework integration
- Unified release command (`./scripts/SaneMaster.rb release`)
- Appcast generator (`scripts/generate_appcast.sh`)
- Landing page website
- Privacy policy page
- GitHub repository at github.com/sane-apps/SaneHosts

### Fixed
- IP filtering: `RemoteSyncService` no longer rejects valid non-loopback IPs
- Bulk operations: single disk write instead of one per entry
- Menu bar state: shared `ProfileStore` singleton replaces separate instance
- Deactivate now properly updates `ProfileStore` state
- Atomic writes for `createRemote` in `ProfileStore`
- Parser instance reuse during large imports (was creating 100K+ instances)
- App icon sizes corrected for all asset catalog slots
- 6 broken blocklist URLs replaced (OISD discontinuation, 404s, 403s)
- Settings window accessible from Dock and Menu Bar
- Launch crash with disable-library-validation entitlement

### Security
- Hosts file modifications require admin authentication
- No network access except for remote hosts import
- All data stored locally in Application Support

[Unreleased]: https://github.com/sane-apps/SaneHosts/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/sane-apps/SaneHosts/releases/tag/v1.0.0
