# SaneHosts

> Modern hosts file manager for macOS

[![GitHub stars](https://img.shields.io/github/stars/sane-apps/SaneHosts?style=flat-square)](https://github.com/sane-apps/SaneHosts/stargazers)
[![License: PolyForm Shield](https://img.shields.io/badge/License-PolyForm%20Shield-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-brightgreen)](https://www.apple.com/macos)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-orange.svg)](https://swift.org)
[![Listed on macOS apps list](https://img.shields.io/badge/Listed%20on-macOS--apps--list%20(40k%E2%98%85)-black)](https://github.com/serhii-londar/open-source-mac-os-apps)

> **⭐ Star this repo if it's useful!** · **[Start a free 14-day trial](https://sanehosts.com)** · **[Buy SaneHosts once](https://sanehosts.com)** · Keeps development alive

SaneHosts is a native macOS app that makes managing your `/etc/hosts` file simple and intuitive. Choose a protection level, activate it, done. No Terminal. No commands. If something breaks, turn off protection.

**Current direct release: 1.1.31.** The Mac app starts with a free 14-day trial. Buy SaneHosts once to keep using all features after the trial.

## Features

### Protection Levels
Choose from 5 curated protection levels - each bundles the right blocklists for your needs:

| Level | What It Blocks |
|-------|---------------|
| **Essentials** | Ads, trackers, and malware. Safe for everyone. |
| **Family Safe** | Essentials + adult content and gambling sites |
| **Focus Mode** | Family Safe + social media distractions |
| **Privacy Shield** | Focus Mode + telemetry and advanced trackers |
| **Kitchen Sink** | Maximum protection. Blocks everything we can. |

### Core Features
- **Profile Management** - Create and manage multiple hosts configurations with color tagging
- **30 Curated Blocklists** - Import from Steven Black, Hagezi, AdGuard, EasyList, Phishing Army and more, in 8 categories. SaneHosts is an **officially listed tool** in the upstream StevenBlack/hosts repository.
- **Guided Setup** - Coach mark tutorial walks you through activation on first launch
- **Remote Import** - Import curated sources, custom HTTPS blocklist URLs, or a hosts file from your Mac
- **Allowed Sites** - Unblock a site a list breaks, in one place, on every profile (covers subdomains too)
- **Protection Lock** - Optional: turning protection off, switching profiles, editing the active profile and changing Allowed Sites ask for Touch ID or your Mac password
- **List Updates** - Update a profile's blocklists with one click, or let SaneHosts keep the active profile current every week
- **Merge Profiles** - Combine multiple profiles with automatic deduplication
- **Automatic DNS Flush** - DNS cache cleared when activating profiles
- **Menu Bar Access** - Quick profile switching from the menu bar
- **Your Own Lines Stay** - SaneHosts changes only its own section of the hosts file. Lines you or other programs added stay as they are
- **macOS Authentication** - You approve the SaneHosts helper once in System Settings; until then macOS asks for your password
- **Profile Copies** - Keeps up to 3 copies of a profile from before you deleted it, deleted several entries or updated its lists
- **Native macOS** - Built with SwiftUI, follows system conventions
- **Privacy-First** - Your hosts data stays on your Mac. The direct download sends no usage counts or analytics; network features are optional
- **Export Profiles** - Save profiles as standard `.hosts` format files
- **Drag to Reorder** - Organize profiles by dragging in the sidebar
- **Search & Filter** - Find entries across large profiles (handles 100K+ entries)
- **URL Health Checks** - Visual indicators show blocklist source availability

## Installation

**[Download from sanehosts.com](https://sanehosts.com)** — signed, notarized, and ready to use.

**Start with a free 14-day trial, then buy SaneHosts once.** No subscription.

**Building from source?** The app resolves `SaneUI` automatically from GitHub outside the monorepo. Consider [buying the app](https://sanehosts.com) to support continued development.

## Requirements

- macOS 14.0 (Sonoma) or later
- Administrator password (for hosts file modifications)

## How It Works

1. **Choose a Protection Level** - Pick from Essentials to Kitchen Sink, or create a custom profile
2. **Import Blocklists** - Use curated presets or import from 30 curated sources
3. **Activate** - Apply the profile to your `/etc/hosts` file (password required once)
4. **Switch** - Change profiles as needed, DNS cache is flushed automatically

## Screenshots

See [sanehosts.com](https://sanehosts.com) for screenshots and demo.

## Keyboard Shortcuts

| Shortcut | Action |
|----------|--------|
| `⌘N` | New Profile |
| `⌘I` | Import Blocklist |
| `⌘A` | Select All Profiles |
| `⌘D` | Duplicate Profile |
| `⌘M` | Merge Selected Profiles |
| `⌘E` | Export Profile |
| `⌘⇧A` | Activate Profile |
| `⌘⇧D` | Turn Off Protection… |
| `⌘⌫` | Delete Profile |
| `Delete` | Delete Selected (in list) |

## Privacy

SaneHosts is designed with privacy in mind:
- All data stored locally in `~/Library/Application Support/SaneHosts/`
- No personal content uploaded to SaneApps servers
- The direct download sends no usage counts or analytics
- Network access is limited to remote imports or protection levels you choose, blocklist updates (weekly for the active profile, can be turned off), update checks, license checks, checkout/license delivery when you choose to buy, and privacy-first aggregate website analytics on public pages

See [PRIVACY.md](PRIVACY.md) for details.

## Missing Hosts Lines

Versions up to 1.1.30 rewrote the whole hosts file, so lines you or other programs had added could be removed. From 1.1.31, SaneHosts changes only its own section. If you are missing lines, look first in the "Existing Entries" profile: the first time you opened SaneHosts, it saved your own lines there. The file `/etc/hosts.sanehosts.backup` may also hold them. Newer dated copies are in `~/Library/Application Support/SaneHosts/Hosts File Copies`.

## Security

- Hosts file changes need a helper you approve once, or your admin password
- Code signed and notarized by Apple
- Hardened runtime enabled

See [SECURITY.md](SECURITY.md) for details.

## Documentation

| Document | Purpose |
|----------|---------|
| [README.md](README.md) | Product overview and doc map |
| [ARCHITECTURE.md](ARCHITECTURE.md) | App structure and state flow |
| [DEVELOPMENT.md](DEVELOPMENT.md) | Build, test, and workflow SOP |
| [PRIVACY.md](PRIVACY.md) | Privacy practices and limited network behavior |
| [SECURITY.md](SECURITY.md) | Security policy and reporting |
| [`website/`](website/) | Public website and guide pages |
| [`docs/`](docs/) | Internal product and release reference docs |

## Contributing

Before opening a PR:
1. Read [CONTRIBUTING.md](CONTRIBUTING.md)
2. Open an issue first to discuss major changes
3. Keep privacy, local-first behavior, and hosts-file safety intact

## Support

**[⭐ Star the repo](https://github.com/sane-apps/SaneHosts)** if SaneHosts helps you. Stars help others discover quality software.

- 🐛 [Report a Bug](https://github.com/sane-apps/SaneHosts/issues/new?template=bug_report.md)
- 💡 [Request a Feature](https://github.com/sane-apps/SaneHosts/issues/new?template=feature_request.md)

## License

[PolyForm Shield 1.0.0](https://polyformproject.org/licenses/shield/1.0.0) — free for personal use and experimentation. See [LICENSE](LICENSE) for details.

---

Made with care by [Mr. Sane](https://github.com/sane-apps)

## Third-Party Notices

Third-party open-source attributions are documented in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

<!-- SANEAPPS_AI_CONTRIB_START -->
### Become a Contributor (Even if You Don't Code)

Are you tired of waiting on the dev to get around to fixing your problem?  
Do you have a great idea that could help everyone in the community, but think you can't do anything about it because you're not a coder?

Good news: you actually can.

Copy and paste this into Claude or Codex, then describe your bug or idea:

```text
I want to contribute to this repo, but I'm not a coder.

Repository:
https://github.com/sane-apps/SaneHosts

Bug or idea:
[Describe your bug or idea here in plain English]

Please do this for me:
1) Understand and reproduce the issue (or understand the feature request).
2) Make the smallest safe fix.
3) Open a pull request to https://github.com/sane-apps/SaneHosts
4) Give me the pull request link.
5) Open a GitHub issue in https://github.com/sane-apps/SaneHosts/issues that includes:
   - the pull request link
   - a short summary of what changed and why
6) Also give me the exact issue link.

Important:
- Keep it focused on this one issue/idea.
- Do not make unrelated changes.
```

If needed, you can also just email the pull request link to hi@saneapps.com.

I review and test every pull request before merge.

If your PR is merged, I will publicly give you credit, and you'll have the satisfaction of knowing you helped ship a fix for everyone.
<!-- SANEAPPS_AI_CONTRIB_END -->
