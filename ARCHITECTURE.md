# SaneHosts Architecture

> [README](README.md) · [ARCHITECTURE](ARCHITECTURE.md) · [DEVELOPMENT](DEVELOPMENT.md) · [PRIVACY](PRIVACY.md) · [SECURITY](SECURITY.md)

Last updated: 2026-05-05

## Purpose

SaneHosts is a native macOS app for managing `/etc/hosts` through curated profiles and blocklists. It turns protection on and off, keeps every hosts line it did not write, keeps dated copies of the file, and flushes the DNS cache without requiring Terminal usage.

## Non-goals

- Weekly list updates run for the active profile unless turned off.
- No cloud accounts, no hosts/profile sync, and no upload of hosts entries or profile content.
- The direct download sends no usage counts. The Setapp edition tells Setapp that the app is being used, never hosts entries. The website uses aggregate analytics only.
- No direct editing of `/etc/hosts` without explicit user action.

## System Context

- **Host app**: SwiftUI UI + shared logic in `SaneHostsPackage`.
- **Privileged helper**: XPC LaunchDaemon for root writes to `/etc/hosts`. Each build has its own: the direct app registers `com.mrsane.SaneHostsHelper`, the Setapp app registers `com.mrsane.SaneHosts-setapp.SaneHostsHelper` (`HostsHelperIdentity`), and each helper accepts only its own app's signature.
- **Fallback path**: AppleScript with admin password if helper is unavailable.
- **Sparkle**: Update checks via appcast.
- **Downloads**: the app ships as a ZIP hosted on Cloudflare R2, not in GitHub.

## Architecture Principles

- Prefer safe operations: every write starts from the live file and changes only SaneHosts' own section (`HostsFileText`). A dated copy is kept first (`HostsFileCopies`).
- Write access is explicit and authenticated.
- Separate system entries from user-managed entries.
- Favor deterministic parsing and merging of hosts data.

## Core Components

| Component | Responsibility | Key Files |
|---|---|---|
| ProfileStore | Loads/saves profiles, backups, system entries | `SaneHostsPackage/.../ProfileStore.swift` |
| HostsService | Read/write `/etc/hosts` with helper + fallback | `SaneHostsPackage/.../HostsService.swift` |
| HostsParser | Parse/merge hosts content | `SaneHostsPackage/.../HostsParser.swift` |
| RemoteSyncService | Fetch remote blocklists | `SaneHostsPackage/.../RemoteSyncService.swift` |
| DNSService | Flush DNS cache | `SaneHostsPackage/.../DNSService.swift` |
| AuthenticationService | Touch ID or password for the optional Protection Lock | `SaneHostsPackage/.../AuthenticationService.swift` |
| Helper (XPC) | Root write/flush/read operations | `SaneHostsHelper/*` |

## Data and Persistence

- **Profiles**: `~/Library/Application Support/SaneHosts/Profiles/`
- **Backups**: `~/Library/Application Support/SaneHosts/Backups/` (max 3 per profile)
- **Blocklist cache**: `~/Library/Application Support/SaneHosts/BlocklistCache/`
- **System hosts**: `/etc/hosts` (read and written via helper or AppleScript)

## Key Flows

### Profile Activation
1. ProfileStore loads system entries + selected profile.
2. HostsParser merges system entries + profile entries.
3. HostsService writes `/etc/hosts` (helper first, AppleScript fallback).
4. DNSService flushes cache; warning returned if flush fails.

### Profile Deactivation
1. ProfileStore keeps only system entries.
2. HostsService writes system-only content to `/etc/hosts`.
3. DNS cache is flushed.

### Remote Blocklist Import
1. RemoteSyncService fetches URLs.
2. Parser normalizes and deduplicates entries.
3. ProfileStore updates the profile and persists it.

## State Machines

### Profile Activation (Write Strategy)

```mermaid
stateDiagram-v2
  [*] --> Preparing
  Preparing --> HelperCheck
  HelperCheck --> HelperAuth: helper available
  HelperCheck --> AppleScript: helper unavailable
  HelperAuth --> HelperWrite: auth success
  HelperAuth --> Failed: auth cancelled/failed
  HelperWrite --> FlushDNS: write success
  AppleScript --> FlushDNS: write success
  AppleScript --> Failed: write failed
  FlushDNS --> Completed
  FlushDNS --> CompletedWithWarning: flush failed
```

| State | Meaning | Entry | Exit |
|---|---|---|---|
| Preparing | Build merged hosts content | activateProfile() | helper check |
| HelperCheck | Detect helper availability | HostsService | helper write / AppleScript |
| HelperWrite | XPC helper writes file | HostsHelperConnection | flush DNS |
| AppleScript | Admin password write | HostsService | flush DNS / fail |
| FlushDNS | Attempt DNS flush | DNSService | completed |
| Completed | Hosts updated successfully | flush ok | idle |
| CompletedWithWarning | Hosts updated, flush failed | flush error | idle |
| Failed | Write failure or auth cancelled | error | idle |

### Profile Load

```mermaid
stateDiagram-v2
  [*] --> Loading
  Loading --> SystemLoaded: read /etc/hosts
  SystemLoaded --> ProfilesLoaded: read profiles
  ProfilesLoaded --> Ready
  Loading --> Failed
```

| State | Meaning | Entry | Exit |
|---|---|---|---|
| Loading | Start load | ProfileStore.load() | system load |
| SystemLoaded | System entries parsed | parseSystemHosts() | profiles load |
| ProfilesLoaded | Profiles read from disk | loadProfiles() | ready |
| Ready | UI can render | load() complete | idle |
| Failed | Load error recorded | error | idle |

## Permissions and Privacy

- Helper path uses privileged XPC (LaunchDaemon), approved once in System Settings. Touch ID is asked only when Protection Lock is on.
- AppleScript fallback prompts for admin password.
- Network access only for update checks, license checks, checkout/license delivery, the Setapp edition's use reports to Setapp, website analytics, and user-chosen blocklist/protection-level fetches.

## Build and Release Truth

- **Single source of truth**: `.saneprocess` in the project root.
- **Build/test**: `./scripts/SaneMaster.rb verify` (no raw xcodebuild).
- **Release**: `./scripts/SaneMaster.rb release` (delegates to SaneProcess `release.sh`).
- **Downloads**: uploaded to Cloudflare R2 (not committed to GitHub).
- **Appcast**: Sparkle reads `SUFeedURL` from `SaneHosts/Info.plist` (sanehosts.com).
- **Direct license keys**: checked by the SaneApps license server (`license.saneapps.com`, from 1.1.28) through shared SaneUI `LicenseService`. A server problem (no answer, an error page, a 5xx reply) keeps a paid copy unlocked. The direct build installs its own Donate copy at launch (`SaneHostsDirectSupport`).

## Testing Strategy

- Unit tests in `SaneHostsPackage/Tests/`.
- Use `./scripts/SaneMaster.rb verify` (workspace-aware).

## Risks and Tradeoffs

- Hosts file writes are sensitive; failures must be surfaced clearly.
- Helper availability or auth failures can block activation.
- Large blocklists can impact load/merge time; caching is required.
