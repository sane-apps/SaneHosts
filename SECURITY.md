# Security Policy

> [README](README.md) · [ARCHITECTURE](ARCHITECTURE.md) · [DEVELOPMENT](DEVELOPMENT.md) · [PRIVACY](PRIVACY.md) · [SECURITY](SECURITY.md)

## Supported Versions

| Version | Supported          |
| ------- | ------------------ |
| 1.x.x   | :white_check_mark: |

## Security Model

### App Sandbox
SaneHosts runs **without** App Sandbox because it manages `/etc/hosts`, a system file outside any app sandbox container. Writes are routed through a signed privileged helper when available. To compensate:
- Hardened runtime is enabled
- Code is signed with Developer ID and notarized by Apple
- Library validation remains enabled
- No unnecessary entitlements beyond what is required for hosts-file administration

### Privileged Operations
Modifying `/etc/hosts` requires elevated privileges:
- You approve the helper once in System Settings. After that, changes need no password unless Protection Lock is on.
- Until the helper is approved, macOS asks for your admin password for each change
- The privileged helper only accepts XPC connections from the signed SaneHosts app
- The helper validates hosts-file content before writing it to `/etc/hosts`
- Password is never stored or logged
- SaneHosts changes only its own section of `/etc/hosts`. It reads the file again before each write and keeps every other line word for word

### Code Signing
- Signed with Developer ID: Mr. Sane (M78L6FXD48)
- Notarized by Apple
- Hardened runtime enabled

### Data Security
- No sensitive data stored
- Profiles contain hosts mappings and optional user-entered comments
- Profile names and comments are sanitized before generated hosts-file output is written
- Remote blocklist imports are size-limited and parsed locally
- Cached blocklists are stored in a private app-support directory with private file permissions
- No credentials, tokens, or personal data

## Reporting a Vulnerability

If you discover a security vulnerability, please:

1. **DO NOT** open a public issue
2. Email security concerns to: hi@saneapps.com
3. Or use GitHub's private vulnerability reporting

### What to Include
- Description of the vulnerability
- Steps to reproduce
- Potential impact
- Suggested fix (if any)

### Response Timeline
- **Initial Response**: Within 48 hours
- **Assessment**: Within 1 week
- **Fix Timeline**: Depends on severity
  - Critical: Patch release within 48 hours
  - High: Patch release within 1 week
  - Medium: Next regular release
  - Low: Backlog for future release

### Recognition
Security researchers who report valid vulnerabilities will be:
- Credited in release notes (unless they prefer anonymity)
- Added to SECURITY.md acknowledgments

## Security Best Practices for Users

1. **Download from official sources only**
   - sanehosts.com

2. **Verify code signature**
   ```bash
   codesign -dv --verbose=4 /Applications/SaneHosts.app
   # Should show: Developer ID Application: Mr. Sane (M78L6FXD48)
   ```

3. **Keep the app updated**
   - Enable auto-update checks
   - Security fixes are prioritized

4. **Review hosts before applying**
   - Especially for remote imports
   - Malicious hosts can redirect traffic

## Known Security Considerations

### Hosts File Risks
The hosts file can redirect any domain. A malicious hosts entry could:
- Redirect banking sites to phishing pages
- Block security update servers
- Redirect any website

**Mitigations**:
- Only import hosts from trusted sources
- Review entries before activating profiles
- Use built-in templates from vetted sources

### Remote Import Risks
When importing from URLs:
- HTTPS is required for remote network imports, except localhost/loopback test URLs
- Import size is capped before parsing
- Content is parsed and invalid hosts entries are skipped, but SaneHosts cannot prove a third-party list is trustworthy

**Mitigations**:
- Only import from trusted URLs
- Review imported entries before activation
- Prefer built-in templates

## Acknowledgments

Thanks to the following for responsible disclosure:
- (No reports yet)
