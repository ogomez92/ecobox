# Ecobox — Android

Android port of the iOS Ecobox audiobook / audio player, built with Kotlin + Jetpack Compose.
Replicates every feature of the iOS app.

## Build

Open the `android/` folder in Android Studio (Giraffe+) and run, or from the CLI:

```sh
gradle :app:assembleDebug
```

Requires JDK 17, Android SDK with platform 36 and build-tools 36.1.0.

## Stack

- **UI**: Jetpack Compose + Material 3, Navigation Compose
- **Playback**: Media3 / ExoPlayer + a `MediaSessionService` for background audio,
  lock-screen and headphone controls
- **Effects**: `Equalizer`, `PresetReverb`, `DynamicsProcessing` (compressor) bound to the
  ExoPlayer audio session
- **Storage**: Room (`metadata`, `chaptered_metadata`, `book_metadata` — schema v2 with an
  explicit 1→2 migration), `SharedPreferences` for settings, `EncryptedSharedPreferences` for
  remote-server passwords
- **Books (TTS)**: Android `TextToSpeech`; on-device conversion of EPUB / DOCX / TXT / PDF
  (PDFBox text layer, ML Kit OCR via Google Play services for scanned pages)
- **Web server**: NanoHTTPD embedded server
- **Remote library**: OkHttp client with an isolated, in-memory cookie jar (one shared client
  per signed-in session); request shapes pinned by `app/src/test/.../RemoteApiClientTest.kt`

## Source layout (`app/src/main/java/com/oriolgomez/ecobox/`)

| Package | Contents |
|---|---|
| `model` | `MediaMetadata`, `FileSystemEntry` (+ `EntryKind`, classified at list time), `Chapter`, `MediaKind` |
| `books` | `BookChunker` (port of `bookChunks.ts`), `BookImportService` (EPUB/DOCX/TXT/PDF → `.BOOK` folder), `BookFolder`, `BookConversionCoordinator`, `BookReaderController` (TTS), local/remote `BookReadingProvider` |
| `data` | Room entities/DAO/DB, `LocalMetadataRepository`, `MetadataProvider` |
| `prefs` | `AppPrefs` — persisted settings (keys mirror the iOS `@AppStorage` keys) |
| `effects` | `EffectsSettings`, presets, JSON store |
| `playback` | `PlaybackEngine` (ExoPlayer), `PlaybackController`, `PlaybackService`, `MediaSessionHub` + `AudioSessionPlayer` / `TtsBookPlayer` (what the media session exposes), `EffectsController`, `SleepTimer`, `Id3Chapters` |
| `chaptered` | `ChapteredFolder` — DAISY 2.02 / 3 / multi-volume parsing |
| `fs` | `FileSystemService`, `FolderPlaybackQueue`, `FileImportService`, `ImportCenter` (share / open-in imports) |
| `remote` | `RemoteApiClient`, `RemoteServerStore`, `RemoteMetadataService`, DTOs |
| `webserver` | `WebServer` (NanoHTTPD) + `WebServerManager`; the browser page is `assets/web/index.html` (port of the iOS page, localized to the app language) |
| `transcription` | `TranscriptionService` — speech-to-text scaffold |
| `backup` | `BackupService` — local backup to the shared Backup folder |
| `recorder` | `AudioRecorder` |
| `ui` | `AppNav`, `TutorialTip` (one-time tips, same `tutorial.seen.*` keys as iOS), `AppLifecycleEffect` |
| `ui/screens` | Explorer, Playback, BookReader (+ find, bookmarks, voice selection, language picker), Effects, Settings, WebServer, Backup, Recording, RemoteLogin/Library, dialogs |
| `util` | `Announcer` (TalkBack announcements), `Haptics`, time formatting |

## Feature parity notes

- **Books**: reading and conversion are available from the start (on iOS they are still behind
  debug mode). Raw EPUB / DOCX / TXT files auto-convert when they appear; PDFs wait for a
  language pick. Books round-trip with the server's `book.chunks.json`. Reading continues in the
  background and is controlled from the media notification / lock screen / headset
  (next/previous = chapter, fast-forward/rewind = sentence), like iOS Now Playing.
  OCR differs from iOS Vision: Latin-script languages only, and the model comes from Play
  services. Encrypted PDFs can't be converted (BouncyCastle is excluded to keep the APK small).
- **Remote library**: same endpoints and request shapes as iOS, plus remote DAISY / `.CHAPTERED`
  books (`/api/chaptered/*`), remote books (`/api/books/*`) and server-side conversion. Unlike
  iOS, the `unlocked` cookie is also sent on media streams, so protected files stream.
  Sign-out keeps the password; saved servers reconnect with one tap.
- **Lock screen / headset**: skip and next/previous honor the "remote button seek" setting
  (−1 = file / chapter), and play/pause go through the same path as the on-screen button.
- **Now Playing**: handled by Android's `MediaSession` notification (replaces iOS `NowPlayingManager`).
- **Backup**: on-device shared `Backup/` folder instead of iCloud Drive — copyable off-device.
- **Transcription**: full UI flow is present; Android has no built-in offline file-ASR engine,
  so `TranscriptionService` is a scaffold — drop in Vosk/Whisper to make it functional.
- **Library root**: `getExternalFilesDir(null)/Library` — browsable over USB.
- **Web server**: binds port 8080 (Android cannot bind 80 without root).
- **Localization**: English (default), Spanish, French, Polish, Greek. A number of older fr/pl/el
  strings are still English; the served web-server page is English only.
