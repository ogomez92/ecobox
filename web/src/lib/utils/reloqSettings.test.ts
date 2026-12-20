import { describe, it, expect } from 'vitest';
import {
	DEFAULT_RELOQ_SETTINGS,
	hasSpeakableText,
	normalizeReloqSettings,
	rateToNativeSpeed,
	reloqArgs,
	reloqCacheKey
} from './reloqSettings';

describe('normalizeReloqSettings', () => {
	it('fills defaults from nothing', () => {
		expect(normalizeReloqSettings(undefined)).toEqual(DEFAULT_RELOQ_SETTINGS);
		expect(normalizeReloqSettings('junk')).toEqual(DEFAULT_RELOQ_SETTINGS);
	});

	it('clamps ranges and rejects illegal choices', () => {
		const s = normalizeReloqSettings({
			pitch: 400,
			eqLow: -99,
			pauseMode: 7,
			sampleRate: 12345,
			dictionaries: 'nope',
			pitchHz: 5,
			eqFilters: [{ enabled: true, frequency: 0, gain: 30, width: 1000 }]
		});
		expect(s.pitch).toBe(100);
		expect(s.eqLow).toBe(-12);
		expect(s.pauseMode).toBe(2);
		expect(s.sampleRate).toBe(11025);
		expect(s.dictionaries).toBe('both');
		expect(s.pitchHz).toBe(40);
		expect(s.eqFilters[0]).toEqual({ enabled: true, frequency: 1, gain: 12, width: 400 });
		expect(s.eqFilters).toHaveLength(5);
	});

	it('merges a partial patch over a base', () => {
		const base = normalizeReloqSettings({ mellow: true, sampleRate: 22050 });
		const s = normalizeReloqSettings({ pauseMode: 1 }, base);
		expect(s).toMatchObject({ mellow: true, sampleRate: 22050, pauseMode: 1 });
	});
});

describe('rateToNativeSpeed', () => {
	it('maps 1× to the engine normal and is monotonic', () => {
		expect(rateToNativeSpeed(1)).toBe(50);
		expect(rateToNativeSpeed(undefined)).toBe(50);
		expect(rateToNativeSpeed(2)).toBeGreaterThan(80);
		expect(rateToNativeSpeed(0.5)).toBeLessThan(20);
		expect(rateToNativeSpeed(100)).toBe(250);
	});
});

describe('reloqArgs', () => {
	it('omits voice knobs unless customized, but always sends volume', () => {
		const a = reloqArgs(DEFAULT_RELOQ_SETTINGS);
		expect(a).not.toContain('--head-size');
		expect(a).toEqual(expect.arrayContaining(['--volume', '100', '--speed', '50', '--abbreviations', '0']));
	});

	it('sends voice knobs, Hz pitch, WPM scaled by rate, and enabled filters', () => {
		const s = normalizeReloqSettings({
			customizeVoice: true,
			pitchHz: 120,
			wpm: 200,
			eqMid: 3,
			eqFilters: [{ enabled: true, frequency: 3000, gain: -6, width: 50 }]
		});
		const a = reloqArgs(s, 1.5);
		expect(a).toEqual(expect.arrayContaining(['--head-size', '50', '--pitch-hz', '120', '--wpm', '300']));
		expect(a).not.toContain('--speed');
		expect(a).toEqual(expect.arrayContaining(['--eq-mid', '15', '--eq-filter', '0,1,3000,6,50']));
	});

	it('cache key changes with any audible setting', () => {
		const k = reloqCacheKey(DEFAULT_RELOQ_SETTINGS);
		expect(reloqCacheKey(normalizeReloqSettings({ mellow: true }))).not.toBe(k);
		expect(reloqCacheKey(normalizeReloqSettings({ dictionaries: 'off' }))).not.toBe(k);
		// Knobs are not sent while customization is off, so they don't split the cache.
		expect(reloqCacheKey(normalizeReloqSettings({ pitch: 10 }))).toBe(k);
	});
});

describe('hasSpeakableText', () => {
	it('is false for scene breaks and invisible characters', () => {
		for (const t of ['—', '…', '* * *', '\u200b', '', ' \n ']) expect(hasSpeakableText(t)).toBe(false);
	});
	it('is true for words and numbers in any script', () => {
		for (const t of ['I.', '42', 'こんにちは', 'Γεια', '— Yes —']) expect(hasSpeakableText(t)).toBe(true);
	});
});
