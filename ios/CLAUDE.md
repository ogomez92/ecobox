# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

iOS 18+ audiobook / audio file player. Three targets in `ecobox.xcodeproj`:

- **ecobox** — the main app (`ecobox/` folder). Entry point: `ecobox/ecoboxApp.swift`.
- **ShareExtension** — companion share-sheet extension (`ShareExtension/` folder) that hands incoming files off to the main app via the App Group inbox.
- **EcoboxWatch** — watchOS 11+ companion app (`EcoboxWatch/` folder), embedded in the iPhone app. See "Apple Watch" below.

Swift 6.2+, SwiftUI, Swift Concurrency, MVVM with `@Observable`. Spanish is the base/source language; the localization key IS the Spanish string.

`AGENTS.md` is the long-form architecture doc. **Read it** for deep dives on chapters, transcriptions, the effects engine, DAISY audiobooks, internet radio, and debug mode — those subsystems have nuance not repeated here.

## Build & test

Prefer the real device — the simulator can't exercise audio session interruptions, CarPlay/lock-screen Now Playing, AirPods routing, or background audio realistically. The user's iPhone shows up under `xcrun devicectl list devices` as `iPhone de oriol gomez Sentis` and accepts `platform=iOS,name=iPhone de oriol gomez Sentis` for xcodebuild (or use `id=00008150-000C449E0A40401C`, which is name-agnostic). Bundle id is `com.oriolgomez.ecobox`.

```sh
# Build for the connected device
xcodebuild -project ecobox.xcodeproj -scheme ecobox \
  -destination 'platform=iOS,name=iPhone de oriol gomez Sentis' build

# Resolve the devicectl identifier (it's not the same format as the xcodebuild ECID).
# Don't awk by column — the device name has spaces — and don't match /available/ alone,
# which also hits "unavailable" rows.
DEV=$(xcrun devicectl list devices | grep 'available (paired)' | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' | head -1)
APP=$(ls -td ~/Library/Developer/Xcode/DerivedData/ecobox-*/Build/Products/Debug-iphoneos/ecobox.app | head -1)

xcrun devicectl device install app --device "$DEV" "$APP"
xcrun devicectl device process launch --device "$DEV" com.oriolgomez.ecobox
```

If the device isn't reachable, fall back to whatever simulator `xcrun simctl list devices available` reports (the bundled `iPhone 15` no longer exists on newer Xcodes — current default is `iPhone 16 Pro`):

```sh
xcodebuild -project ecobox.xcodeproj -scheme ecobox \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' test
```

The pbxproj uses `PBXFileSystemSynchronizedBuildFileExceptionSet` — files dropped into `ecobox/<folder>/` on disk are auto-included in the build. **Don't manually edit `project.pbxproj`** to add new Swift files.

## Source layout

- `ecobox/views/` — SwiftUI screens.
- `ecobox/models/` — `@Observable` view models and value types (`MediaItem`, `MediaMetadata`, `FileSystemEntry`).
- `ecobox/services/` — protocol definitions and HTTP/system service implementations.
- `ecobox/classes/` — concrete media-player implementations and SwiftData entities (legacy folder name, not literal class types).
- `ecobox/helpers/` — small utilities (`Keychain`, `Haptics`, `TimeFormat`, `Notifications`, `ChapteredFolder` for DAISY).
- `ecobox/{en,es,fr,pl,el}.lproj/Localizable.strings` — Spanish keys → translated values. Add new keys to **all five** files.

## Architecture: protocol seams

Two protocol boundaries shape almost every feature decision:

### `MetadataServiceProvider` (`services/MetadataServiceProvider.swift`)

`FilePlaybackView` reads/writes resume position, duration, favorites, bookmarks, chaptered-folder state, and chaptered bookmarks through this protocol. Two implementations:

- `SwiftDataMetadataService` (`classes/`) — actor over a `ModelContainer` keyed by canonicalized file path. Used for local files.
- `RemoteMetadataService` (`services/`) — actor that translates an AVPlayer asset URL (`https://[user:pass@]host/api/media/<rel>`) back to a server path and hits the remote REST API. Bookmark/chaptered methods throw `RemoteAPIError.unsupported` because v1 hides those affordances when remote.

Anything in the playback view that needs metadata calls the protocol — never the concrete type.

### `MediaPlayerProtocol` + `MediaKind` (`services/MediaProtocols.swift`)

`MediaKind` is `.audiobookLocal | .audiobookRemote | .radio`. `MediaPlayerFactory` picks the implementation:

- **AVAudioPlayer-based** `MediaPlayer` (`classes/`) — default for local audio.
- **AVAudioEngine-based** `EngineMediaPlayer` — used when any effect is enabled. See AGENTS.md "Effects" section for engine graph rules; **never disconnect nodes mid-playback**.
- **`AVPlayerMediaPlayer`** — used for `.m4b` (which fails ExtAudioFile), `.radio` live streams, and `.audiobookRemote` HTTP streaming. `prepareAssetURLAndOptions` strips `user:pass@` userinfo from the URL and emits a `Basic` Authorization header on the asset request.

The `init(media:)` requirement on `MediaPlayerProtocol` infers `MediaKind` from the URL scheme as a back-compat shim. Prefer the explicit `init(media:kind:)` and `MediaPlayerFactory.makeRemote(...)` for new code.

### Interruptions & route changes (`helpers/AudioSessionObserver.swift`)

Every backend (`MediaPlayer`, `AVPlayerMediaPlayer`, `EngineMediaPlayer`, `BookReaderViewModel`) owns an `AudioSessionObserver` and must **report every system-initiated pause/resume through `onPlay`/`onPause`** — `FilePlaybackView.isPlaying` is driven only by those callbacks, so a silent pause leaves the button stale (the old "tap pause, then play" bug).

- Interruption began → pause + remember `resumeAfterInterruption`; ended → resume only if it was playing *and* the system passed `.shouldResume`. Output device lost (`.oldDeviceUnavailable`) → pause, never resume.
- Each backend tracks its own `wantsPlayback` intent; the underlying `isPlaying` is already false by the time the notification arrives.
- AVPlayer pauses/resumes by itself, so that backend syncs via KVO on `timeControlStatus`. Don't fire `onPause` at end-of-item — it would re-save the end position over `onFinished`'s reset to 0.
- The engine is stopped by the system on interruptions and on `AVAudioEngineConfigurationChange`; `parkAfterEngineStop()` drops the node queue and the next `play()` reschedules from `lastKnownSeconds` (the node clock is unreadable once stopped). The config-change resume is delayed 400 ms so a headphone-unplug pause wins the race.
- Don't bring back the deprecated `audioPlayerBeginInterruption`/`EndInterruption` delegate methods — they'd double-handle.

## Remote Library (Phase 1–3, in progress)

Connects to a SvelteKit server at `/home/ecobox` (deployed e.g. `ecobox.gomsen.com`, basic-auth at the reverse proxy + a global "unlock" cookie for protected paths). Browse server media, stream with HTTP Range, two-way sync of last-played position. **No server changes** for browsing/playback; the `POST/DELETE /api/unlock` endpoint was added for the iOS unlock flow.

Files: `services/RemoteServerConfig.swift` (`RemoteServerStore` singleton, `@Observable @MainActor`), `services/RemoteAPIClient.swift` (per-session actor with private `HTTPCookieStorage`), `services/RemoteMetadataService.swift`, `models/RemoteLibraryViewModel.swift`, and `views/Remote{Login,Library,Unlock}View.swift`.

Key behaviors:

- **Auth & sign-out**: URL+username live in `@AppStorage`; password in Keychain (`com.ecobox.remote`, account = base URL). `clear()` only flips the `isActive` flag — the password stays in the Keychain and the server stays in `savedSessions` (JSON in `@AppStorage`, upserted on every `save()`), so the login view lists previous servers for one-tap reconnect. `forget(_:)` is what actually drops a session's credentials (swipe-to-delete in `RemoteLoginView`).
- **Unlock for protected content**: a single global keyword (`PROTECT_KEYWORD`) on the server. On iOS, `RemoteAPIClient` owns a private `HTTPCookieStorage` so the `unlocked` session cookie is isolated from `HTTPCookieStorage.shared` and dies with the app process — **deliberately not persisted across launches**.
- **Storage footer cache**: `RemoteServerStore.storage` is fetched once on first library entry, refreshed on app foreground and pull-to-refresh — **not** on every sub-folder navigation. Cleared on sign-out.
- **Recursive search**: typing in the remote search field filters the current listing by name at once *and* (debounced 350 ms) asks `GET /api/search?path=&q=` for everything below the folder; results replace the local filter and rows show the sub-folder they were found in. **New folder** (`POST /api/files {path,name}`, 409 = exists / 400 = bad name) is in the ⋯ menu; **Protect/Unprotect** (`POST /api/protect`, needs the unlock cookie) is in a row's context menu when unlocked.

## Apple Watch

`EcoboxWatch/` streams the remote library straight from the server and plays iPhone files copied to the watch. Bundle id `com.oriolgomez.ecobox.watchkitapp`, scheme `EcoboxWatch`.

- **Shared code**: the watch compiles a hand-picked list of files from `ecobox/`, plus the five `Localizable.strings`. That list is the `PBXFileSystemSynchronizedBuildFileExceptionSet` for the `EcoboxWatch` target, the one case where `project.pbxproj` (or Xcode's Target Membership) has to be edited. A shared file can't use UIKit or anything else watchOS lacks; split the portable part into its own file, as `RecentKind.swift` and `LibrarySortOption.swift` do.
- **Sign-in**: there is no login on the watch. `PhoneLink` asks the iPhone (`WatchBridge`) for the server and keeps the password in the watch's Keychain. `WatchLink.swift` is the protocol. The password only travels in a live reply, never in an application context or queued transfer.
- **The watch always asks**: a watch message wakes the iPhone app in the background, but not the reverse. That is why `WatchBridge` starts in `ecoboxApp.init` and not in a view.
- **Positions**: `WatchPlayer` saves on play, pause, seek, leaving the app and every 30 s, to the same endpoints as iOS. A failed save is retried. While a start position is still pending nothing is saved, so a slow load can't overwrite it with 0. For copied iPhone files the newest `updatedAt` wins.
- **Audio session**: `.playback` + `.longFormAudio`, activated with `await activate()`; the system shows its output picker when no headphones are connected.
- **Sorting** uses the same `sortOption` default as iOS, but each device keeps its own choice.
- **Seek step**: `SkipIntervalControl` in `PlayerView` (1 s to 30 min) owns the Digital Crown when the player opens; tapping the volume takes it, tapping the step takes it back. Alerts and the volume control steal the crown *without* clearing `FocusState`, so use `take()` (false, then true). It is stored as `watchSkipInterval`; headphone buttons still follow the iPhone's `remoteSeekInterval`.
- **First-use tips**: the `watch…` cases in `TutorialTips.swift`, shared with iOS. The player's tip waits until audio plays, so it never covers the system's output picker.
- **Not on the watch**: protected content, sleep timer, effects, radio, downloads of server files, and copying books from the iPhone (single audio files only).
- **Testing**: `transferFile` and `transferUserInfo` don't work between simulators, so phone copies need the real watch. The simulated watch may need the simulator pair rebooted before the two apps can talk.

## Recents (local + remote)

The web app's "Recent" tab exists on iOS as a clock toolbar button in both libraries (`views/RecentFilesView.swift`).

- **Local**: `services/RecentFilesStore.swift` — JSON log in `Library/Application Support/ecobox/recent.json` (outside Documents so it's invisible to the Files app and the web server), capped at 100, keyed by **Documents-relative** path (the sandbox container path changes between app updates). `RecentKind` raw values are the server's strings. Recorded from `FilePlaybackView.onAppear` (file / radio / chaptered / daisy) and `BookReadingProvider.recordRecentAccess()` (book). Entries are **never pruned on delete**: `resolve()` walks up to the nearest existing ancestor, mirroring the server's `resolveRecentTarget`.
- **Remote**: `GET /api/recent` / `POST /api/recent` via `RemoteAPIClient.recent()` / `recordRecent(path:kind:)`. The player posts the open **without a kind** so the server classifies the path itself; the reader posts `book`. `RemoteRecentEntry.accessedAt` is parsed by hand (ISO with milliseconds).
- **"Reproducido recientemente" sort** is one timeline for folders *and* files: a folder is as recent as the newest thing played inside it. Local: `MediaExplorerViewModel.loadLastPlayed()` merges per-file `lastPlayedDate`, chaptered/book `updatedAt` and the recents log, built lazily per `load()` only when that sort is active. Remote: the server's `lastPlayedAt` (epoch **ms**) on `/api/files` entries — don't fall back to `modifiedAt` again. Never-played entries sort last regardless of direction.

## Position resume (don't reintroduce the deadlock)

Resuming at the saved playback offset is async-only. The previous `preloadSavedPositionSync(timeout: 0.5)` helper used a `DispatchGroup.wait` on the main thread; because `Task { ... }` inherits MainActor isolation, the inner continuation could not run until the wait timed out, so the result was nearly always 0 *and* the UI was frozen for the timeout. The current pattern (in `FilePlaybackView.onAppear`):

```swift
Task { @MainActor in
    if !isRemote { self.initialResumePosition = await loadSavedPosition() }
    setupPlayer()
    playWithFallback()
    // ...
}
```

Don't add a sync wait on top of an async metadata call from the main thread.

## Accessibility conventions in this codebase

- Decorative SF Symbols use `.accessibilityHidden(true)`; their meaning goes into the parent's `.accessibilityLabel` as a word.
- A `NavigationLink`/`Button` wrapping an `HStack` is already a single focusable element — `.accessibilityElement(children: .combine)` is redundant when the explicit `.accessibilityLabel` is set on the link/button.
- Custom `accessibilityScrollAction` on `FilePlaybackView` cycles seek-interval options on up/down swipes and seeks on left/right.
- VoiceOver announcements use the SwiftUI-native API: `AccessibilityNotification.Announcement(message).post()`; for transcript "braille-only" updates, `AccessibilityNotification.LayoutChanged().post()`. (Migrated off `UIAccessibility.post(...)` — don't reintroduce the UIKit call.) Note `Announcement(_:)` takes a non-optional `String`, unlike the old `Any?` argument — unwrap optionals before posting.

## Localization

- All user-visible strings go through `NSLocalizedString`. The key is the Spanish text; English is translated.
- When adding a key, update **all five** `.lproj/Localizable.strings` files. Polish/Greek/French translations exist; if you only know English, add the en value and leave the others as the Spanish key (existing patterns in the file accept this).
- A handful of generic keys (`Cancelar`, `Eliminar`, `Hecho`, `Cargando…`, etc.) are already present — reuse rather than redefine.

## Storage layout

- **Local files**: app's Documents directory (also browsable via the Files app — declared in Info.plist). Audio extensions: mp3, m4a, m4b, wav, aac, flac, aiff, caf, alac.
- **`.radio` files**: text files containing a stream URL; rendered as 📻 rows, played via `AVPlayerMediaPlayer` with seek/bookmarks/effects all disabled (`isLiveStream` path).
- **`.transcript` sidecars**: UTF-8 text next to the audio file. Hidden from the file list. Written by `TextTranscriptionService` (Speech framework).
- **`.CHAPTERED` folders & DAISY books**: detected by `helpers/ChapteredFolder.swift`. See AGENTS.md "DAISY" section.
- **SwiftData store**: `MetadataEntity` (per-file resume/duration/favorite/bookmarks), `ChapteredMetadataEntity` (per-folder current file + position + bookmarks).
- **iCloud backup**: `services/ICloudBackupService.swift` syncs SwiftData metadata snapshots to iCloud Drive.

## Books (TTS reader)

Distinct from DAISY/chaptered *audio* books: these are **text** books read aloud by `AVSpeechSynthesizer`. A raw source file (`.epub` / `.docx` / `.txt` / `.pdf`, see `BookChunker.bookExtensions`) is converted **on-device** into a `.BOOK` folder (`book.md` + `book.chunks.json` + `.BOOK` marker) by `BookImportService` (a port of the server's `bookConvert.ts`, so chunk JSON round-trips with the SvelteKit server). `BookChunker` splits markdown → canonical sentence/heading chunks; `BookReaderViewModel` speaks one chunk per `AVSpeechUtterance`.

- **PDF**: `convertPdf` prefers PDFKit's text layer (`PDFPage.string`) and falls back to **Vision OCR** (`VNRecognizeTextRequest`, `.accurate`) **only for pages with zero extractable words** (scanned/image pages) — a digital PDF never pays the OCR cost.
- **Language**: conversion takes a `languageOverride` (2-letter code) that sets the chunk locale (segmentation + TTS voice) and, for scanned PDFs, the OCR recognition language (`visionLanguage(matching:)` maps `es`→`es-ES` against Vision's supported list, else auto-detect). The user picks it in `BookLanguageSheet` **before** converting. **PDFs deliberately do not auto-convert** (`autoConvertIfNeeded` skips `.pdf`) so the user always gets the language prompt; epub/docx/txt still auto-convert (they carry their own language). "Detect automatically" (nil) reproduces the prior behavior — PDFKit doesn't expose the `/Lang` catalog entry, so locale is detected via `NLLanguageRecognizer` and OCR via `automaticallyDetectsLanguage`.
- **Original is always deleted** once the `.BOOK` folder is written — verified or not. The verify gate (md words ≥ 90% of an independent source count) **no longer gates deletion**; it only sets the marker's `verified` confidence flag. OCR output is unverifiable (`canVerify=false`) so it's never `verified`, but it's still deleted. Only an outright extraction failure (`.failed`, no folder written) leaves the source untouched.

### Beta notice (feature is live since 4.0)

Auto-conversion of epub/docx/txt is **opt-in** (Settings → Libros → "Convertir libros automáticamente", `BookConversionCoordinator.autoConvertBooksKey`, off by default) because a successful conversion deletes the original file; with it off, raw books stay as tappable rows until the user converts them manually. Book reading and conversion/OCR are **no longer gated behind debug mode** (the gates were removed for the 4.0 App Store release). A one-time alert (`TutorialTip.bookBeta`, persisted via `TutorialCenter.consume`) tells the user the feature is in beta and to report mismatched content to the developer. It fires from the three places a conversion can start: auto-conversion in `MediaExplorer.rawBookRow` (only when `autoConvertIfNeeded` actually started one — it returns `Bool`), the manual `BookLanguageSheet` convert action (alert is deferred to the sheet's `onDismiss` so it isn't swallowed by the dismissal), and `RemoteLibraryView.convertRemoteBook`.

Book files also arrive through every import path: the share extension accepts EPUB/PDF/DOCX (plain text is deliberately excluded so the extension doesn't show up for every shared text snippet), `Info.plist` declares them as document types for "Open in Ecobox", and `FileImportService.importItem` (the inbox sweep path) accepts book and `.radio` files, not just audio.

Debug mode is unlocked at runtime by tapping the storage footer in `MediaExplorer` **4 times within 1000 ms** (in-memory, resets each launch). It now only reveals the 20-second sleep timer.

## Web server (local file sharing)

Hummingbird 2 HTTP server bound to `0.0.0.0:80` (Tailscale-friendly). Lives in `services/WebServerManager.swift` + `views/WebServerView.swift`. Temp ZIPs cleaned up on app start (`ecoboxApp.cleanupTempZips`). See `WEBSERVER_SETUP.md` for the package dependency setup if you ever need to re-add it. **Unrelated to the remote-library feature** — that's a separate SvelteKit server at `/home/ecobox`.

## Things that have bitten us before

- **Don't put the `key` query param on every remote request.** The server's `?key=` hook 302-redirects, and you'll loop. Use the dedicated `POST /api/unlock` endpoint and let URLSession's per-actor cookie storage carry the `unlocked` cookie on subsequent calls.
- **Effects engine + `.m4b`**: ExtAudioFile fails on some `.m4b` files. The factory routes `.m4b` to `AVPlayerMediaPlayer` even in the standard path. Don't "simplify" that out.
- **Player rebuilds on `effectsEnabled` change**: handled by `rebuildPlayerPreservingState()`. Seeds `initialResumePosition = currentTime` so the new instance constructs at the right offset. Don't add disconnects mid-playback to the engine path.
- **Local explorer's "no results" branch** hides the search bar entirely (so you can't clear the search you just typed). Same shape was fixed in `RemoteLibraryView` — header + footer are now always rendered when `entries` is non-empty, only the middle varies.
