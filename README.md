# Aras IPTV

A fast, Arabic-first IPTV player for Android and Android TV, built with Flutter.
It connects to Xtream Codes panels (and M3U playlists), syncs the whole catalog
into a local SQLite database, and presents live TV, movies and series in a
dark, Netflix-style interface with full RTL support.

**Current version:** 3.1.13 (build 35) · ~25,500 lines of Dart · 29 test files

## Features

- **Xtream Codes + M3U** — log in with your panel credentials or an M3U
  playlist; credentials are stored only in the device secure storage
  (`flutter_secure_storage`), never in code.
- **Offline-first catalog** — one parallel sync burst (categories + full
  lists) into SQLite; the UI reads only from disk, so browsing and search
  stay instant even on slow panels.
- **EPG** — XMLTV guide parsing with now/next info in the channel panel
  and player.
- **Netflix-style home** — curated rails (trending, top rated, newest,
  per-genre), hero banner, lazy disk-cached posters, IMDb rating badges
  from the panel API (no invented numbers: missing ratings show nothing).
- **Player (media_kit / libmpv)** — playback speed 0.5×–2×, aspect-ratio
  modes, ±10s seek, audio/subtitle track selection when the stream
  provides them, resume-where-you-left-off, and graceful handling of
  "another user is watching on this account" slot limits.
- **Downloads** — offline downloads with a foreground-service notification
  and battery-optimization guidance so background downloads survive.
- **Favorites, continue watching, global search** across live/movies/series.
- **Android TV** — dedicated TV layout with D-pad navigation and QR-code
  pairing login: scan with your phone instead of typing credentials with
  a remote (AES-encrypted pairing payload).
- **Optional OMDb enrichment** — bring your own OMDb API key in Settings
  (or inject it at build time via `--dart-define=OMDB_API_KEY=...`).

## Tech stack

| Area | Choice |
|---|---|
| Framework | Flutter (Dart SDK ^3.13.7), Android arm64/arm32 |
| Local DB | SQLite (`sqflite`), single source of truth |
| Playback | `media_kit` (libmpv) |
| Images | `cached_network_image` (disk-cached, lazy) |
| Secure storage | `flutter_secure_storage` |
| QR pairing | `qr_flutter`, `flutter_zxing`, `encrypt` (AES) |
| CI | GitHub Actions APK build (`.github/workflows/build-apk.yml`) |

## Build & run

```bash
flutter pub get
flutter run                      # debug on a connected device
flutter build apk --release --target-platform android-arm64
```

Optional OMDb key at build time:

```bash
flutter build apk --release --dart-define=OMDB_API_KEY=YOUR_KEY
```

Release signing in CI uses GitHub Actions secrets
(`KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`);
no signing material is stored in this repository.

## Tests

```bash
flutter test
```

29 test files (~11,400 lines) cover Xtream JSON parsing, M3U/EPG parsing,
search, downloads, TV pairing, data-layer behavior and UI regressions
accumulated over the 1.x → 3.1.x release history.

## Project history

The full Arabic development log (every version from v1.0 to v3.1.13,
including design decisions and lessons learned) is preserved in
[`docs/CHANGELOG-AR.md`](docs/CHANGELOG-AR.md), and the architecture
notes in [`PROJECT.md`](PROJECT.md).

## Disclaimer

Aras IPTV is a player only. It does not provide, host, or bundle any
channels, playlists, or subscriptions. You need your own IPTV service
credentials to use it.
