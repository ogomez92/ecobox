# Bundled ReLoq C TTS engine

ecobox's keyless, fully local classic voice is [ReLoq C](https://github.com/hozosch/Reloq-C)
(GPL-3.0-or-later): a C reimplementation of Eloquence with 15 language variants
(en-US, en-GB, es-ES, es-MX, fr-FR, fr-CA, de-DE, it-IT, zh-CN, pt-BR, ja-JP, fi-FI,
ko-KR, el-GR, an-ES) × 8 voice presets. It replaced the old ELF engine (converted
ECI dylibs) on 2026-12-09. The service id is `reloq`
(`src/server/services/tts/reloq.ts`).

## Layout

```
reloq/
├── bin/reloq_synth          the engine + CLI, ONE statically linked file (x86-64 Linux)
├── src/reloq_synth.c        the CLI (ecobox's own code)
├── dictionaries/community/  ReLoq community dictionaries (ENU*, DEU*), from upstream data/community
├── dictionaries/custom/     ecobox's own dictionaries (migrated from ELF) — edit freely
├── build.sh                 build bin/reloq_synth from a pinned upstream commit
└── update.sh                upgrade to a newer upstream ReLoq C (build + test + re-pin)
```

**Portable:** the binary is fully static (no libc++, no shared engine library, no
language modules, no INI, no data files at run time), so it runs on any x86-64 Linux.
The adapter finds the bundle at `RELOQ_DIR` (default `<cwd>/reloq`); nothing about
the install path is baked in. On another CPU architecture, or on Windows (MSYS2
MinGW64 shell → `reloq_synth.exe`), run `reloq/build.sh`.

## The CLI

```
reloq_synth --list                         # JSON voice catalogue (120 voices)
echo "text" | reloq_synth [flags] > out.wav
```

Text is UTF-8 on stdin; a 16-bit mono WAV comes out on stdout (an empty-but-valid WAV
when there's nothing to pronounce). Exit 2 = bad flag, 1 = engine failure. ~40 ms per
sentence, so the adapter spawns one process per unit and pipes the WAV through
ffmpeg to MP3.

| flag | engine parameter | range |
|---|---|---|
| `--voice-id Reed-en-US` | preset + language | `<Preset>-<locale>` |
| `--gender --head-size --pitch --inflection --roughness --breathiness --volume` | voice, applied over the preset | 0/1, 0..100 |
| `--pitch-hz N` | exact base pitch (real-world units) | 0..24000 |
| `--speed N` / `--wpm N` | native speed (50 = normal) / words per minute | 0..250 / 0..6000 |
| `--sample-rate HZ` | output rate | 8000 11025 16000 22050 32000 44100 48000 |
| `--pause-mode` | shorten pauses: never / utterance end / always | 0..2 |
| `--acoustic-clock` | 1 ms / original 5 ms / auto | 0..2 |
| `--abbreviations --phrase-prediction --word-segmentation --camel-case --camel-ignore-dictionary --process-tags` | text analysis | 0/1 |
| `--original-questions --pitch-smoothing` / `--pitch-declination` / `--pitch-glide-ms` | intonation | 0/1 / 0..100 / 0..500 |
| `--mellow` | mellow mode (≥16 kHz) | 0/1 |
| `--eq-low --eq-mid --eq-high` | 3-band EQ, 12 = flat | 0..24 |
| `--eq-filter N,ON,FREQ,GAIN,WIDTH` | peaking filter N (0..4) | gain 0..24, width 10..400 |
| `--german-glide-opening/-backness/-softness` | German "ei" colour | 0..100 |
| `--dictionary-dir DIR` | native pronunciation dictionaries | |

ecobox maps its `ReloqSettings` (Settings → Book reading → ReLoq C) onto these in
`src/lib/utils/reloqSettings.ts` (`reloqArgs`). Reading speed is baked into
synthesis: `speed = 50 + ln(rate)/0.0197` (measured: duration falls ×0.61 per 25
units), or `wpm × rate` when a WPM is set.

## Dictionaries

The engine loads `<PREFIX>main.dic`, `<PREFIX>Root.dic`, `<PREFIX>abbr.dic` from one
directory (`ENU`, `ENG`, `ESP`, `ESM`, `DEU`, …; Windows-1252, `key<TAB>value`,
values may carry `` `[phonemes] `` / `` `1 `` stress). Settings choice:

- **both** (default): a merged copy in `<dataDir>/reloq-dictionaries/`, custom entries
  first, community entries for keys custom doesn't define. Rebuilt when any source
  file changes.
- **community**, **custom**, **off**.

The dictionaries' newest mtime is part of the audio-cache key, so editing a `.dic`
re-synthesizes. Unlike ELF, the native loader works — no text substitution.

## Upgrading ReLoq C

```sh
reloq/update.sh --check     # what changed upstream since the pinned commit
reloq/update.sh             # upgrade to upstream main (or: reloq/update.sh <tag|commit>)
chown -R ecobox:ecobox reloq
git add reloq && git commit -m "Update ReLoq C to <version>"
```

It rebuilds, smoke-tests every language and every flag ecobox uses, refreshes the
community dictionaries and re-pins `build.sh`; on any failure it restores the previous
binary. No app rebuild/restart is needed — the binary's mtime is in the audio-cache
key, so audio from the old engine is re-made on demand.

### New settings

`update.sh` ends by listing `RELOQ_ECI_*` changes in upstream `include/reloq_eci.h`.
To expose a new one: add a row to `paramFlags[]` in `src/reloq_synth.c`, a field to
`ReloqSettings` (`src/lib/types/index.ts`) + `DEFAULT_RELOQ_SETTINGS` /
`normalizeReloqSettings` / `reloqArgs` (`src/lib/utils/reloqSettings.ts`), a control in
`src/lib/components/ReloqSettingsPanel.svelte`, and its strings in all seven locales.
Then `reloq/build.sh` and deploy.

## Licensing

ReLoq C is GPL-3.0-or-later; `bin/reloq_synth` links it statically, so the binary is
GPL-3.0-or-later too, and `src/reloq_synth.c` is offered under the same terms. Its
source is the pinned upstream commit in `build.sh`. The community dictionaries keep
their own license (`dictionaries/community/LICENSE.md`).
