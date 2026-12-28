# Changelog

Notable changes by date. Add an entry under the date when you make a notable change.

## 2026-12-28

- Added a setup check that finds more than one GnuPG (GPG Suite and Homebrew, say), says which one the app and pass each use and whether they share a gpg-agent, and shows the command to restart the agent
- Changed the menu bar panel and Quick Access so a click on a row copies the password and closes the panel, like ↩; holding ⌥, ⌃, ⇧ or ⌘ copies the username or code, Auto-Types, or opens the entry
- Added a Setup Assistant that opens when gpg, a secret key or the store is missing: it installs Homebrew in Terminal, runs brew install for gnupg, pass and pinentry-mac, shows the passphrase prompt command to copy, then picks or creates a key and creates or clones the store
- Released version 0.7.0

## 2026-12-26

- Refreshed the README and AGENTS.md: documented key import, key replacement and key expiry warnings, fixed the Settings path for the store list, and added how to verify a change
- Replaced the per-version changelog with this date-based one
- Updated the CI and release workflows to actions/checkout v7 and added Dependabot updates for GitHub Actions

## 2026-12-15

- Added creating or cloning a password store from the app, including creating a GnuPG key during setup
- Added several stores: switch between them, each with its own favorites
- Added Who Can Read for a folder: change its keys and re-encrypt with `pass init -p`
- Added key management: import public keys, find entries encrypted for other keys, and replace a key across the store
- Added warnings before a key the store encrypts for expires
- Split Settings into six short tabs, and released versions 0.5.0 and 0.6.0

## 2026-12-14

- Added following store renames and changes, a Refresh command, and organizing the store with git sync
- Added unlock with Touch ID, adding and editing entries, and a password and passphrase generator using the EFF Large Wordlist
- Added a health report, an opt-in breach check, opt-in site icons and screen capture protection
- Added duplicating entries, Replace Password, entry templates, Recently Deleted, Delete Permanently and an app icon
- Added sync at launch and push after each change (both opt-in), incoming and outgoing changes, restoring an earlier version, and field types for email, phone, address, card numbers and dates
- Fixed eight problems in Delete Permanently and ten more from a review of the whole codebase

## 2026-12-13

- Started the project as a read-only pass browser with a setup check, store tree, and entry and raw views
- Added a secure clipboard, shortcuts, locking, fuzzy search, opt-in content search, store watching, a menu bar panel and a Quick Access hotkey
- Added one-time codes, Large Type and QR code, favorites, git details and a release pipeline
- Added tags and expiry dates, field search syntax, entry history from git, binary entry previews, optional Touch ID before showing secrets, and Auto-Type
- Renamed the app to Pass for macOS (pass-macos), added the GPL-3.0 license, and published docs, screenshots and a GitHub Pages site
- Added unsigned releases through the personal Homebrew tap
