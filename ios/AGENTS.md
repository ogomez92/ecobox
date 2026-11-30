# Repository Guidelines

This guide helps you build, test, and contribute to ecobox (iOS 18+). Keep changes focused, readable, and accessible.

## Project Structure & Module Organization
- `ecobox/`: App source
  - `views/` (SwiftUI screens), `models/`, `services/` (protocols), `classes/` (implementations), `Assets.xcassets/`
  - Entry point: `ecobox/ecoboxApp.swift`
- `ecobox.xcodeproj/`: Xcode project and schemes
- `filetree/`: Sample local media for development
- Tests: `ecoboxTests/`, `ecoboxUITests/` (mirror source paths)

## Build, Test, and Development Commands
```sh
xcodebuild -project ecobox.xcodeproj -scheme ecobox \
  -destination 'platform=iOS Simulator,name=iPhone 15' build

xcodebuild -project ecobox.xcodeproj -scheme ecobox \
  -destination 'platform=iOS Simulator,name=iPhone 15' test
```
- Build: compiles the app for the iOS Simulator.
- Test: runs XCTest suites (unit/UI if present).
- Run (Xcode): open `ecobox.xcodeproj`, select the `ecobox` scheme, choose an iOS 18 simulator, Run.

## Coding Style & Naming Conventions
- Swift 6.2+, SwiftUI, Swift Concurrency, MVVM with `@Observable`.
- Prefer `struct` for value types; mark reference types `final`.
- Indentation: 4 spaces; ~120‑char line length; avoid force unwraps.
- Naming: PascalCase types (`MediaItem`), lowerCamelCase vars/funcs; suffix view models with `ViewModel`.
- APIs: use `URL` for paths, `Float` for volume/speed, `TimeInterval` for positions.
- Organize imports; remove unused code. Ensure accessible labels and rotor actions.

## Testing Guidelines
- Framework: XCTest. Target core paths (playback, file handling, view models). Aim ≥80% on core modules when feasible.
- Names: `ThingTests` with methods like `test_whenCondition_expectOutcome`.
- Run: use the `xcodebuild ... test` command above or Xcode’s Test navigator.

## Commit & Pull Request Guidelines
- Commits: short imperative subject (≤60 chars), optional body; reference issues (e.g., `#123`).
- PRs: describe what/why/how, link issues, include screenshots for UI changes, and test notes. Keep scope tight; request early review for larger work.

## Architecture & Services
- Storage: SwiftData (no UserDefaults/sidecars). See `classes/SwiftDataMetadataService.swift` with `@Model MetadataEntity` keyed by canonicalized file path.
- Protocols: `services/MetadataService.swift` and `services/AudioService.swift`.
- Implementations: `SwiftDataMetadataService` (actor; owns `ModelContainer/ModelContext`, enforces path uniqueness). `AVAudioService` uses `AVURLAsset` async duration loading.
- Import: `services/FileImportService.swift` (async). For each copied audio (`mp3`, `m4a`, `wav`, `aac`, `flac`, `aiff`, `caf`, `alac`), compute duration and upsert metadata.
- Playback & Metadata: `FilePlaybackView` shows `mm:ss / mm:ss` via `helpers/TimeFormat.swift`; play/pause upserts position/duration. `MediaExplorer` rows display time info and accessible labels.

## Chapters (Audiobooks & MP3)

This app surfaces chapter navigation for supported audio regardless of file extension. The Chapters button appears when chapters are detected for the current file.

- Detection pipeline (in `views/FilePlaybackView.swift`):
  - Primary (MP4 containers like `.m4a`, `.m4b`): uses `AVURLAsset.loadChapterMetadataGroups(bestMatchingPreferredLanguages:)` and falls back to `["und"]` and then `[]` if needed.
  - Legacy fallback: `await asset.loadChapterMetadataGroups(withTitleLocale:containingItemsWithCommonKeys:)` to catch older/locale-tagged chapter metadata.
  - Diagnostics: when no chapters are found, logs available metadata formats and values to aid format-specific parsing.
  - MP3 (ID3v2.4 CHAP): if no chapters from the asset and extension is `.mp3`, parses ID3 CHAP frames via `classes/ID3Chapters.swift`, extracting chapter start times and optional titles (TIT2 subframe).
  - Sorting: chapters are sorted by start time; empty titles fall back to a localized generic label.

- UI/UX:
  - Chapters button: displayed to the left of the time label only when `chapters.isEmpty == false`.
  - Full-screen list: shows “Title  Time” with the time right-aligned; VoiceOver label reads “<Title> <mm:ss>”. Selecting a row seeks to that chapter and dismisses the sheet.
  - Persistence: selecting a chapter triggers the same seek/persist hooks already used by playback; no special chapter metadata is stored.

- Playback compatibility:
  - Standard playback defaults to `AVAudioPlayer` (see Effects section for engine usage). Some `.m4b` assets fail ExtAudioFile; for those we route to an `AVPlayer`-backed player to ensure reliable playback without effects.
  - Effects mode continues to use the engine path; for `.m4b` that fail via `AVAudioFile`, the standard path is preferred.

## Speech Recognition & Transcriptions

Speech-to-text is provided by `services/Recognitionservice.swift` using Apple’s Speech framework.

- Service API (`TextTranscriptionService`):
  - Init: `init(languageCode:onDeviceOnly:)` requests authorization and prepares an `SFSpeechRecognizer` for the given BCP‑47 code (e.g., `en-US`, `es-ES`).
  - One-shot: `transcribe(fileAt:) -> [TranscriptSegment]` runs a non-streaming recognition task and returns timestamped segments.
  - Streaming: `transcribeStreaming(fileAt:onUpdate:)` produces partial text and progress until final result.
  - Controller: `startStreaming(fileAt:onUpdate:) -> TranscriptionController` returns a cancellable with a `finished` Task resolving to `[TranscriptSegment]`.
  - Languages: `onDeviceLanguageInfos()` returns on-device recognizers; `languageInfosWithFallback()` lists all supported locales with a flag indicating on-device capability; `loadLanguageInfos()` gently requests permission and loads on-device locales (falling back when empty).

- UI Integration (`views/MediaExplorer.swift`):
  - Begin: “Transcribe” entry point checks if a `*.transcript` sidecar exists and prompts to overwrite.
  - Language picker: loads available languages (prefers on-device) via `TextTranscriptionService.loadLanguageInfos()`.
  - Streaming flow: starts `startStreaming` with an update closure. A small actor (`TranscriptionThrottle`) coalesces frequent partial results for smoother UI updates.
  - Progress UI: shows incremental text and percent complete (computed from the last segment timestamp over asset duration).
  - Completion: concatenates final segments to a single string and writes a `*.transcript` sidecar next to the audio file (UTF‑8). The file list hides these sidecars.
  - Cancellation: cancels the underlying speech task, clears UI state, and deletes any partial sidecar defensively.

- Permissions & errors:
  - Requires `NSSpeechRecognitionUsageDescription` (present in Info.plist).
  - The service throws `TranscriptionError` with user‑friendly messages for authorization, locale support, availability, or empty results.

## Effects (AVAudioEngine) – Architecture & Notes

This section documents the current effects groundwork, how the AVAudioEngine player is wired, persistence, and the constraints/next steps so we can continue iterating safely.

- Selection logic: The standard AVAudioPlayer-based `MediaPlayer` remains the default for playback and speed. The AVAudioEngine-backed `EngineMediaPlayer` is only used when at least one effect is enabled (EQ/Low‑cut/Reverb/Compressor). This avoids destabilizing the happy path and lets us ship effects incrementally.

- Engine graph (current): Minimal, stable path: `playerNode -> mainMixer`. We attach `AVAudioUnitTimePitch` for future speed support but do not insert it yet. Effects units are not in the signal path until we validate streaming stability; we will add Reverb, then EQ, then Compressor.

- Streaming playback: We do not use `scheduleFile`/`scheduleSegment` for compressed sources (e.g., MP3). Instead we:
  - Decode PCM via `AVAudioFile.read(into:frameCount:)` on a dedicated `streamQueue` (never on the audio thread).
  - Use larger buffers (e.g., 32768 frames) and keep multiple buffers scheduled ahead (e.g., 8) to avoid underruns on device storage.
  - `scheduleBuffer` completion dispatches onto `streamQueue` to schedule the next buffer(s) (no I/O on realtime thread).
  - We do not schedule an empty, 0‑frame buffer at EOF. Instead we flag EOF and finish only when all scheduled buffers drain. This prevents “early finish” glitches.
  - Format: We connect `playerNode -> mainMixer` with the file’s processing format so the scheduled buffer format matches the node’s output (fixes mono/stereo mismatch crashes).

- Position and persistence:
  - `EngineMediaPlayer` maintains `seekBaseSeconds` and starts streaming from that frame. On Play, it attempts a short (best‑effort) synchronous preload of SwiftData metadata to honor a saved resume position before prebuffering.
  - After each buffer completes (off the realtime thread), the engine emits `onSeek(currentTime)` so the UI persists progress during playback (same persistence hooks as AVAudioPlayer path).
  - NOTE/TODO: Start‑position may still default to 0 if metadata load is slower than the short preload timeout. Recommended fix: plumb an initial start position from `FilePlaybackView` (once known) into the player init, or fetch metadata earlier in the view and pass it down.

- Effects UI and persistence:
  - Toggle (global): in `MediaExplorer` leading toolbar menu via `@AppStorage("effectsEnabled")`.
  - Settings view (`EffectsSettingsView`): EQ with presets (Flat/Dialogs/Bass/Treble), Low‑Cut, Compressor (availability-checked), Reverb, with accessible info buttons; strings localized via `NSLocalizedString` (Spanish default).
  - Settings persistence in `EffectsSettingsStore` (UserDefaults JSON). `EngineMediaPlayer` listens for changes via `NotificationCenter` and applies parameters live; compressor is instantiated lazily and only if enabled.

- Compressor (capability): We avoid directly referencing `AVAudioUnitDynamicsProcessor` to sidestep SDK symbol availability. Instead we look up Apple’s Dynamics Processor by `AudioComponentDescription` and, if present, attach it. When unavailable, we post an accessible notice; UI disables its controls.

- Debugging:
  - `[EngineLog]`: One‑shot, context‑tagged logs from `EngineMediaPlayer` (loadFile/scheduled_stream/play). Includes: engine running, nodePlaying, scheduled flag, current/duration, file/mixer SR+CH. Use these to diagnose device issues without spamming logs.
  - Common issues and fixes:
    - Crackle/stops: ensure all file reads and scheduling happen on `streamQueue`; increase buffer size and prebuffer depth.
    - Crash on channel mismatch: ensure `playerNode` output format equals buffer format (connect `playerNode -> mainMixer` with file’s processing format).
    - -10868 engine init: avoid mid‑flight disconnects; configure the graph once, then start.

- Known limitations / TODOs:
  - Resume position with engine: sometimes starts at 0 if metadata isn’t available immediately. Suggested fix: surface initial resume position from `FilePlaybackView` to `EngineMediaPlayer` constructor, or await metadata in the view before constructing the player.
  - Effects chain insertion: reintroduce units incrementally and only when stopped, or rebuild the engine instance for effect chain changes (avoid disconnects during playback). Order: `player -> timePitch (speed) -> eq -> reverb -> mixer`. Add compressor last.
  - Periodic autosave for engine: optionally persist every N seconds (e.g., 15s) to reduce reliance on pause/seek/focus changes.
  - Route overrides: optionally use `overrideOutputAudioPort(.speaker)` when needed.

## How to Iterate on Effects Safely

- Keep the standard player as the default path. Switch to engine only when user enables an effect.
- Never disconnect nodes mid‑playback. If you must change the chain, stop, rewire, prebuffer, then play.
- Do not perform file I/O on audio callbacks. Use a dedicated queue and schedule ahead.
- Ensure `playerNode` output format matches the buffers you schedule. Let the mixer adapt to hardware.
- Start engine before calling `playerNode.play()`. Prebuffer before play to avoid initial underruns.

## Internet Radio (.radio)

- Creation: from the MediaExplorer toolbar menu, choose "Añadir Contenido" → "Añadir radio a esta carpeta". The sheet (RadioCreationView) asks for the stream URL and a file name. The file name is sanitized and saved as `<name>.radio` containing the URL text. The URL field shows a placeholder `https://radio.gomsen.com/stream.mp3`.
- Listing: MediaExplorer recognizes `.radio` files. Rows show a 📻 icon and the secondary label "Radio por Internet" (English: "Internet Stream"). No duration or transcription actions are shown.
- Playback: opening a `.radio` file loads the contained URL and plays via `AVPlayerMediaPlayer` regardless of effects settings. Seek, go‑to‑time, bookmarks, chapters, and effects configuration are disabled for streams. Volume remains adjustable; speed is fixed at 1.0.
- Now Playing / Remote: `NowPlayingManager.configureLiveStream` marks streams as live, disables seek/skip/change-position remote commands, and keeps play/pause enabled. Switching to a non‑radio file restores normal controls and behaviors.

## DAISY Audiobooks (Chaptered Folders)

DAISY (Digital Accessible Information System) is an international standard for digital audiobooks, widely used for accessible publishing. This app supports DAISY 2.02, DAISY 3, and multi-volume DAISY books as chaptered folders.

### Detection & Format Support

- Recognition: DAISY books are detected via navigation files: `ncc.html` (DAISY 2.02 HTML), `ncc.xml` or `Navigation.xml` (DAISY 3). The detection scans both the folder itself and volume subdirectories (e.g., "1 of 2", "2 of 2").
- Formats:
  - **DAISY 2.02**: Uses HTML (`ncc.html`) or XML navigation with `<h1>...<h6>` heading elements containing links to SMIL files or audio files. Pattern: `<h1><a href="file.smil">Chapter Title</a></h1>` (with optional whitespace).
  - **DAISY 3**: Uses XML navigation (`Navigation.xml`) with `<navPoint>` elements containing `<navLabel><text>Chapter Title</text></navLabel>` and `<content src="file.mp3"/>`.
  - **Multi-volume**: Folders with subdirectories matching the pattern "X of Y" (e.g., "1 of 2", "2 of 2"). Each volume is scanned for DAISY markers and processed in numerical order.

### Chapter & Title Extraction

All DAISY extraction is handled in `helpers/ChapteredFolder.swift`:

- **Book Title** (`extractDaisyBookTitle`):
  - Tries `<title>` tag, `<docTitle><text>` (DAISY 3), and `<meta name="dc:title" content="..."/>`.
  - For multi-volume books, extracts title from the first volume's navigation file.
  - Displayed in MediaExplorer file lists and FilePlaybackView header.

- **Chapter Titles** (`extractDaisyChapterTitles`):
  - Returns a `[String: String]` mapping audio file paths to chapter titles.
  - **DAISY 3 XML**: Parses `<navPoint>` elements, extracting title from `<text>` and audio file from `src` attribute.
  - **DAISY 2**: Parses `<h1>...<h6>` heading elements with anchor tags. Regex pattern allows optional whitespace: `#/<h\d[^>]*>\s*<a\s+href="([^"]+)"[^>]*>(.*?)</a>\s*</h\d>/#`.
  - **SMIL resolution**: When a reference points to a `.smil` file, the app parses it to extract the actual audio file from `<audio src="file.mp3"/>` tags.
  - Strips anchor fragments (`#id`) from references.
  - For multi-volume books, merges chapter mappings from all volumes.

- **Audio File Order** (`getAudioFiles`):
  - Returns audio files in the order specified by DAISY navigation.
  - Falls back to alphabetical sorting if DAISY navigation is not available.
  - For multi-volume, concatenates files from all volumes in volume order.

### Whitespace Handling

DAISY files are often formatted with newlines and indentation. All regex patterns include `\s*` to allow optional whitespace between tags, ensuring compatibility across formatting styles:
- `parseDaisyXML` (ChapteredFolder.swift:531, 258)
- `parseDaisyHTML` (ChapteredFolder.swift:556, 288)

### Encoding Support

DAISY files may use different character encodings:
- **Modern DAISY 3**: Typically UTF-8
- **DAISY 2.02**: Often iso-8859-1 (Latin-1), especially for books in Spanish and other European languages

The `readDaisyFile` helper (ChapteredFolder.swift:403) tries UTF-8 first, then falls back to iso-8859-1, ensuring compatibility across all DAISY versions and languages. This encoding detection is used for all DAISY file parsing (navigation files, SMIL files, title extraction).

### UI Integration

- **MediaExplorer**: Displays DAISY book title (when available) instead of folder name. Shows total duration and current position for the entire book.
- **FilePlaybackView**: Header displays "Book Title - Chapter Name". Chapter navigation works via the standard Chapters button (left of time label), showing chapter titles and times. Selecting a chapter seeks to the corresponding audio file.
- **Playback Persistence**: Current file path and position are saved via SwiftData. Reopening a DAISY book resumes at the saved position.

### Implementation Notes

- Detection: `isDaisyBook` checks for navigation files in both the folder and volume subdirectories (ChapteredFolder.swift:13-38).
- Volume parsing: `getVolumeSubdirectories` matches directories with pattern `#/^(\d+)\s+of\s+(\d+)$/#` and sorts by index (ChapteredFolder.swift:42-73).
- File resolution: `resolveAudioFile` tries the reference as-is, then extracts from `.smil`, then tries replacing the extension with common audio formats (mp3, m4a, m4b, wav, etc.) (ChapteredFolder.swift:309-338).
- Title mapping: `addMapping` creates path-to-title mappings with `.standardizedFileURL` to ensure consistent path matching (ChapteredFolder.swift:577-608).

## Debug Mode

A hidden developer mode that enables additional features for testing purposes.

### Activation

- **Trigger**: Tap the storage footer in MediaExplorer (the "X GB usado / Y GB libre" text at the bottom of the file list).
- **Alert**: Shows "Debug Mode Enabled" confirmation.
- **Persistence**: In-memory only. Resets when the app is closed (not persisted to UserDefaults or any storage).
- **One-time**: Once enabled, tapping the footer again does nothing (already enabled).

### Features Unlocked

- **20-second sleep timer option**: The sleep timer menu normally shows options starting at 5 minutes. With debug mode enabled, a 20-second option appears for testing sleep timer functionality.

### Implementation

- `services/DebugMode.swift`: Singleton `DebugMode.shared` with `@Published isEnabled` flag and `enable()` method.
- `services/SleepTimerService.swift`: `durations` computed property filters out the 20-second option when `DebugMode.shared.isEnabled` is false.
- `views/MediaExplorer.swift`: Footer has `.onTapGesture` that calls `DebugMode.shared.enable()` and shows an alert.
