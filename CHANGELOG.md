# Changelog

## Unreleased

- Fixed "Get licence for free apps": Apple refuses to show the version list of a free app the Apple ID has never downloaded, so the toggle's licence step never ran and the error told you to turn it on while it was already on. PancakeRestore now gets the licence (free apps only) when loading versions too, and then the download starts normally.
- Paid apps are still never bought: if a paid app has no licence, you get the ordinary message suggesting to get it once from the App Store.

## 0.2

- Search for apps by name, or paste an App Store link, app ID or bundle ID.
- Choose the store region to search in.
- Favourites and recently opened apps on the Downgrade screen.
- Choose how to load versions each time: the version server (fast), Apple, or enter a version ID manually.
- Get licence for free apps is now on the Downgrade screen.
- Downloads show the app name, version and build, and can all be deleted at once.
- Remember password option: turn it off and your password is never stored.
- Clearer messages for a wrong 2FA code, a wrong password, an ended session and Apple's HTTP 503.
- Reminder to turn off automatic App Updates after installing.
- iPad layout fix.
- iOS 16.4 support.
- Updated to the latest ipatool: faster sign-in, faster version lists and more reliable downloads of Apple's components.

## 0.1

- First release: sign in, list versions, download and install older App Store versions on iOS 17 and later, with no jailbreak or JIT.
