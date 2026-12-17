This folder is for the SaneHosts Setapp lane (Setapp app 2200).

SaneHosts ships two ways: the direct download (Lemon Squeezy license,
Sparkle updates, bundle ID `com.mrsane.SaneHosts`) and Setapp. The Setapp
build is a separate app target, `SaneHostsSetapp`, with its own scheme of the
same name and the `Release-Setapp` configuration. It:

- uses bundle ID `com.mrsane.SaneHosts-setapp` (Setapp never lets it change);
- links the Setapp framework (5.6.0, Swift Package Manager,
  `https://github.com/MacPaw/Setapp-framework.git`) and never links Sparkle;
- has no trial, license key, checkout, donation or update UI (`SETAPP` flag);
- has no `keychain-access-groups` entitlement
  (`SaneHosts/SaneHostsSetapp.entitlements`), so it needs no provisioning
  profile;
- embeds its own privileged helper, `com.mrsane.SaneHosts-setapp.SaneHostsHelper`
  (bundle ID, launchd label and Mach service; Setapp's `<app ID>-setapp.<name>`
  rule). Its launchd plist is `com.mrsane.SaneHosts-setapp.SaneHostsHelper.plist`
  in this folder, and `Config/HelperSetapp.xcconfig` builds it (Release-Setapp
  only; Debug embeds the direct helper and warns). It accepts only
  `com.mrsane.SaneHosts-setapp` signed by our team (M78L6FXD48). The direct
  helper keeps `com.mrsane.SaneHostsHelper` and accepts only the direct app.
  Why separate: launchd has one job per label. With a shared label, a Mac that
  already had the direct app kept the direct helper, the Setapp app saw it as
  enabled, never installed its own, and the direct helper refused it;
- uses its own build number (`CURRENT_PROJECT_VERSION` in `Config/Setapp.xcconfig`,
  1130 now), which must rise with every Setapp upload.

The direct target links neither the Setapp framework nor this key.

Files here:

- `setappPublicKey.pem`: Setapp's public key for app 2200. The
  "Copy Setapp Public Key" build phase puts it in the app's Resources so the
  Setapp framework can check the subscription.
- `sanehosts-setapp-icon-1024.png`: the 1024 px Setapp icon (824 px squircle,
  100 px margin), rendered from the AppIcon set by SaneProcess
  `scripts/setapp_icon_tool.swift`. `setapp_package` renders the same bytes as
  the archive's `SaneHosts.png`.

Build, sign, notarize and check the archive on the Mini:

```bash
./scripts/SaneMaster.rb setapp_package --project "$(pwd)" --app-name SaneHosts --scheme SaneHostsSetapp --version 1.1.29
```

Setapp release notes are public customer copy. Keep review-team context in
the private review comments. Never submit for review or release without the
owner's say-so.
