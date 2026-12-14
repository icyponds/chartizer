# Roadmap

## Bundle identifier

The iOS app's bundle id is still `io.github.icypools.chartizer` (apps/apple/ios/project.yml), from the GitHub account's old
name; the account is now `icypools`. It is a candidate for renaming, but a new id makes iOS treat the app as a
different one, so its on-device settings and watchlists would not carry over unless they are synced or exported
first (Settings → Sync via iCloud Drive, or Export settings).

## Sync

Settings sync through iCloud Drive as plain files (CloudSync.swift), which works with a free Apple ID. With a paid
Apple Developer account it could move to CloudKit: automatic, no folder to pick on iPhone, and push updates instead
of polling every few seconds. A separate hosted store (Supabase or self-hosted) is probably unnecessary now.
