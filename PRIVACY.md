# Privacy Policy

> [README](README.md) · [ARCHITECTURE](ARCHITECTURE.md) · [DEVELOPMENT](DEVELOPMENT.md) · [PRIVACY](PRIVACY.md) · [SECURITY](SECURITY.md)

**Last updated: July 27, 2026**

SaneHosts is built to keep your hosts data on your Mac. Here is the plain-English version: your profiles and hosts entries stay local, and the app only talks to the network in a few specific cases.

## Summary

**Your hosts entries and profiles stay on your Mac.** SaneHosts does not upload that data to SaneApps servers.

The app may send a few simple anonymous product events, such as app launches, onboarding progress, checkout/license events, trial or paid-access status, app version, build, OS version, platform, and distribution channel. Those events do not include your hosts entries, profile contents, personal files, device identifiers, or account identifiers.

## What We Do Not Collect

SaneHosts does not collect:

- Your hosts entries or profile contents on SaneApps servers
- Personal files from your Mac
- Crash reports
- Your administrator password

## What Stays On Your Mac

SaneHosts stores the following locally on your Mac:

- **Profiles** in `~/Library/Application Support/SaneHosts/Profiles/`
- **Backups** in `~/Library/Application Support/SaneHosts/Backups/`
- **Blocklist cache** in `~/Library/Application Support/SaneHosts/BlocklistCache/`
- **Allowed sites** in `~/Library/Application Support/SaneHosts/Allowlist.json`
- **Preferences** in standard macOS defaults
- **Hosts changes** written directly to `/etc/hosts`

In normal use, this stays on your Mac unless you choose a feature that fetches something from the internet, like importing a remote blocklist.

## When SaneHosts Uses The Network

SaneHosts uses the network only when:

- You choose to import a blocklist from a URL
- You choose a protection level or blocklist that has not already been cached or bundled locally
- You click **Update Now** on a profile, or the weekly list update runs for your active profile (you can turn this off in Settings > General > Blocklists). It downloads the same blocklist URLs the profile was built from.
- It checks for app updates, if update checks are enabled
- It sends a few simple anonymous product events, such as trial launches and license activation

Your hosts entries and profile contents are not sent to SaneApps.

## Third-Party Services

SaneHosts uses a small number of outside services:

- **Sparkle** to check for app updates
- **SaneApps distribution service** to receive simple anonymous product events
- **Stripe (Stripe Managed Payments)** as Merchant of Record to process purchases and tax
- **SaneApps license server (`license.saneapps.com`)** to issue and validate license keys
- **Cloudflare Web Analytics** on public website pages for privacy-preserving aggregate traffic counts
- **Google Fonts** on some public website pages

Checkout and website services apply to purchases or `sanehosts.com` pages, not to your hosts entries or profile contents inside the app. Cloudflare Web Analytics is used as a privacy-first website analytics tool; it does not use cookies or browser fingerprinting for analytics.

## Remote Imports

If you import a hosts file from a URL:

- SaneHosts fetches the URL you chose
- The content is processed on your Mac
- Oversized imports are rejected before parsing
- The resulting entries stay local unless you export or share them yourself

## Your Control

You can:

- View your local SaneHosts data in Application Support
- Delete profiles and backups
- Turn off update checks
- Turn off weekly blocklist updates
- Uninstall the app and remove its local data

## Contact

Questions about privacy? Email `hi@saneapps.com` for private questions, or open an issue on [GitHub](https://github.com/sane-apps/SaneHosts/issues) for public docs or code discussion.
