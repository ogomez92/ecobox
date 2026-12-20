/**
 * ReLoq C settings: defaults, normalization and the mapping onto `reloq_synth`
 * flags. Pure (no server imports), so the Settings page, the reader and the
 * server adapter all agree, and it is unit-tested without the engine.
 */
import type { ReloqDictionaries, ReloqEqFilter, ReloqSettings } from '$lib/types';

export const RELOQ_SAMPLE_RATES = [8000, 11025, 16000, 22050, 32000, 44100, 48000] as const;
export const RELOQ_DICTIONARY_CHOICES: ReloqDictionaries[] = ['both', 'community', 'custom', 'off'];
export const RELOQ_EQ_FILTER_COUNT = 5;
const DEFAULT_FILTER_FREQUENCIES = [100, 500, 1000, 3000, 8000];

/** Voice presets, mirroring the engine's table (reloq/src/reloq_synth.c). */
export const RELOQ_PRESETS: Record<
	string,
	{ gender: number; headSize: number; pitch: number; inflection: number; roughness: number; breathiness: number }
> = {
	Reed: { gender: 0, headSize: 50, pitch: 65, inflection: 30, roughness: 0, breathiness: 0 },
	Shelly: { gender: 1, headSize: 50, pitch: 81, inflection: 30, roughness: 0, breathiness: 50 },
	Bobby: { gender: 1, headSize: 22, pitch: 93, inflection: 35, roughness: 0, breathiness: 0 },
	Rocko: { gender: 0, headSize: 86, pitch: 56, inflection: 47, roughness: 0, breathiness: 0 },
	Glen: { gender: 0, headSize: 50, pitch: 69, inflection: 34, roughness: 0, breathiness: 0 },
	Sandy: { gender: 1, headSize: 56, pitch: 89, inflection: 35, roughness: 0, breathiness: 40 },
	Grandma: { gender: 1, headSize: 45, pitch: 68, inflection: 30, roughness: 3, breathiness: 40 },
	Grandpa: { gender: 0, headSize: 30, pitch: 61, inflection: 44, roughness: 18, breathiness: 20 }
};

/**
 * Defaults. Engine defaults throughout, except two ecobox has always chosen for
 * reading books: abbreviation expansion and phrase prediction are off, so text is
 * read as written. Sample rate stays at the classic 11025 Hz.
 */
export const DEFAULT_RELOQ_SETTINGS: ReloqSettings = {
	customizeVoice: false,
	...RELOQ_PRESETS.Reed,
	volume: 100,
	pitchHz: 0,
	wpm: 0,
	sampleRate: 11025,
	mellow: false,
	pauseMode: 0,
	acousticClock: 2,
	abbreviations: false,
	phrasePrediction: false,
	wordSegmentation: false,
	camelCase: false,
	camelIgnoreDictionary: false,
	processTags: false,
	originalQuestions: false,
	pitchDeclination: 100,
	pitchSmoothing: false,
	pitchGlideMs: 0,
	eqLow: 0,
	eqMid: 0,
	eqHigh: 0,
	eqFilters: DEFAULT_FILTER_FREQUENCIES.map((frequency) => ({ enabled: false, frequency, gain: 0, width: 100 })),
	germanGlideOpening: 85,
	germanGlideBackness: 45,
	germanGlideSoftness: 45,
	dictionaries: 'both'
};

function int(v: unknown, lo: number, hi: number, fallback: number): number {
	const n = typeof v === 'string' && v.trim() !== '' ? Number(v) : v;
	if (typeof n !== 'number' || !Number.isFinite(n)) return fallback;
	return Math.max(lo, Math.min(hi, Math.round(n)));
}
function bool(v: unknown, fallback: boolean): boolean {
	return typeof v === 'boolean' ? v : fallback;
}

/**
 * Merge `input` (any shape — stored JSON, a PUT body, a client request) over
 * `base`, clamping every value to its legal range. Unknown keys are dropped.
 */
export function normalizeReloqSettings(input: unknown, base: ReloqSettings = DEFAULT_RELOQ_SETTINGS): ReloqSettings {
	const o = (input && typeof input === 'object' ? input : {}) as Record<string, unknown>;
	const rawFilters = Array.isArray(o.eqFilters) ? o.eqFilters : [];
	const eqFilters: ReloqEqFilter[] = base.eqFilters.map((b, i) => {
		const f = (rawFilters[i] && typeof rawFilters[i] === 'object' ? rawFilters[i] : {}) as Record<string, unknown>;
		return {
			enabled: bool(f.enabled, b.enabled),
			frequency: int(f.frequency, 1, 24000, b.frequency),
			gain: int(f.gain, -12, 12, b.gain),
			width: int(f.width, 10, 400, b.width)
		};
	});
	const sampleRate = int(o.sampleRate, 8000, 48000, base.sampleRate);
	const pitchHz = int(o.pitchHz, 0, 24000, base.pitchHz);
	return {
		customizeVoice: bool(o.customizeVoice, base.customizeVoice),
		gender: int(o.gender, 0, 1, base.gender),
		headSize: int(o.headSize, 0, 100, base.headSize),
		pitch: int(o.pitch, 0, 100, base.pitch),
		inflection: int(o.inflection, 0, 100, base.inflection),
		roughness: int(o.roughness, 0, 100, base.roughness),
		breathiness: int(o.breathiness, 0, 100, base.breathiness),
		volume: int(o.volume, 0, 100, base.volume),
		// Below ~40 Hz is not a voice; 0 means "off".
		pitchHz: pitchHz > 0 && pitchHz < 40 ? 40 : Math.min(pitchHz, 1000),
		wpm: int(o.wpm, 0, 1000, base.wpm),
		sampleRate: (RELOQ_SAMPLE_RATES as readonly number[]).includes(sampleRate) ? sampleRate : base.sampleRate,
		mellow: bool(o.mellow, base.mellow),
		pauseMode: int(o.pauseMode, 0, 2, base.pauseMode),
		acousticClock: int(o.acousticClock, 0, 2, base.acousticClock),
		abbreviations: bool(o.abbreviations, base.abbreviations),
		phrasePrediction: bool(o.phrasePrediction, base.phrasePrediction),
		wordSegmentation: bool(o.wordSegmentation, base.wordSegmentation),
		camelCase: bool(o.camelCase, base.camelCase),
		camelIgnoreDictionary: bool(o.camelIgnoreDictionary, base.camelIgnoreDictionary),
		processTags: bool(o.processTags, base.processTags),
		originalQuestions: bool(o.originalQuestions, base.originalQuestions),
		pitchDeclination: int(o.pitchDeclination, 0, 100, base.pitchDeclination),
		pitchSmoothing: bool(o.pitchSmoothing, base.pitchSmoothing),
		pitchGlideMs: int(o.pitchGlideMs, 0, 500, base.pitchGlideMs),
		eqLow: int(o.eqLow, -12, 12, base.eqLow),
		eqMid: int(o.eqMid, -12, 12, base.eqMid),
		eqHigh: int(o.eqHigh, -12, 12, base.eqHigh),
		eqFilters,
		germanGlideOpening: int(o.germanGlideOpening, 0, 100, base.germanGlideOpening),
		germanGlideBackness: int(o.germanGlideBackness, 0, 100, base.germanGlideBackness),
		germanGlideSoftness: int(o.germanGlideSoftness, 0, 100, base.germanGlideSoftness),
		dictionaries: RELOQ_DICTIONARY_CHOICES.includes(o.dictionaries as ReloqDictionaries)
			? (o.dictionaries as ReloqDictionaries)
			: base.dictionaries
	};
}

/**
 * Reading-speed multiplier → the engine's native speed (0..250, 50 = normal).
 * Perceived speed is exponential in the native value: measured 2026-12-09 on
 * ReLoq C 2.4.1, a fixed English sentence's duration falls by ×0.61 every 25
 * units (7.33 s at 50, 4.53 s at 75, 2.72 s at 100), i.e. `ln(d) ≈ -0.0197·s`.
 */
export function rateToNativeSpeed(rate: number | undefined): number {
	const m = rate != null && Number.isFinite(rate) && rate > 0 ? rate : 1;
	return Math.max(0, Math.min(250, Math.round(50 + Math.log(m) / 0.0197)));
}

/** EQ dB (-12..12) → the engine's 0..24 scale (12 = flat). */
const eq = (db: number) => String(db + 12);

/**
 * `reloq_synth` flags for these settings at reading-speed `rate`, excluding the
 * voice id and the dictionary directory (the adapter adds those).
 */
export function reloqArgs(s: ReloqSettings, rate?: number): string[] {
	const a: string[] = [];
	const flag = (name: string, v: number | boolean) => a.push(`--${name}`, String(typeof v === 'boolean' ? +v : v));
	if (s.customizeVoice) {
		flag('gender', s.gender);
		flag('head-size', s.headSize);
		flag('pitch', s.pitch);
		flag('inflection', s.inflection);
		flag('roughness', s.roughness);
		flag('breathiness', s.breathiness);
		if (s.pitchHz > 0) flag('pitch-hz', s.pitchHz);
	}
	flag('volume', s.volume);
	if (s.wpm > 0) {
		const m = rate != null && Number.isFinite(rate) && rate > 0 ? rate : 1;
		flag('wpm', Math.max(1, Math.min(6000, Math.round(s.wpm * m))));
	} else {
		flag('speed', rateToNativeSpeed(rate));
	}
	flag('sample-rate', s.sampleRate);
	flag('mellow', s.mellow);
	flag('pause-mode', s.pauseMode);
	flag('acoustic-clock', s.acousticClock);
	flag('abbreviations', s.abbreviations);
	flag('phrase-prediction', s.phrasePrediction);
	flag('word-segmentation', s.wordSegmentation);
	flag('camel-case', s.camelCase);
	flag('camel-ignore-dictionary', s.camelIgnoreDictionary);
	flag('process-tags', s.processTags);
	flag('original-questions', s.originalQuestions);
	flag('pitch-declination', s.pitchDeclination);
	flag('pitch-smoothing', s.pitchSmoothing);
	flag('pitch-glide-ms', s.pitchGlideMs);
	a.push('--eq-low', eq(s.eqLow), '--eq-mid', eq(s.eqMid), '--eq-high', eq(s.eqHigh));
	s.eqFilters.forEach((f, i) => {
		if (f.enabled) a.push('--eq-filter', `${i},1,${f.frequency},${f.gain + 12},${f.width}`);
	});
	flag('german-glide-opening', s.germanGlideOpening);
	flag('german-glide-backness', s.germanGlideBackness);
	flag('german-glide-softness', s.germanGlideSoftness);
	return a;
}

/**
 * Stable string of everything that changes the audio, for the audio-cache keys.
 * Voice knobs only count when customization is on (otherwise they aren't sent).
 */
export function reloqCacheKey(s: ReloqSettings): string {
	return reloqArgs(s).join(' ') + ` dict=${s.dictionaries}`;
}

/** Parse the stored `reloq_settings` JSON column (null/garbage → {}). */
export function parseReloqJson(text: string | null | undefined): unknown {
	if (!text) return {};
	try {
		return JSON.parse(text);
	} catch {
		return {};
	}
}

/**
 * True when `text` has a letter or digit to pronounce. ReLoq NAMES a lone symbol
 * (its UTF-8 input treats one character as a spelling request), so units that are
 * only punctuation or invisible characters must become silence, not "em dash".
 */
export function hasSpeakableText(text: string): boolean {
	return /[\p{L}\p{N}]/u.test(text);
}
