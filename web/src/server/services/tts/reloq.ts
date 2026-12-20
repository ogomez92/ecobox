/**
 * ReLoq C TTS adapter — a fully local, server-side engine. No API key, no network.
 *
 * ReLoq C (https://github.com/hozosch/Reloq-C) is a C reimplementation of the
 * classic Eloquence voice. ecobox ships it as ONE statically linked executable,
 * `<RELOQ_DIR>/bin/reloq_synth` (the engine plus a small CLI, source in
 * `reloq/src/`), so there are no shared libraries, language modules or INI files to
 * find at run time. One process per synthesis unit: text on stdin → 16-bit mono
 * WAV on stdout in ~40 ms, then ffmpeg → MP3 for the audio/mpeg pipeline + cache.
 *
 * Every engine setting (`ReloqSettings`) maps to a CLI flag — see
 * `$lib/utils/reloqSettings.ts`. Pronunciation dictionaries are loaded natively by
 * the engine from a directory (`--dictionary-dir`); see `dictionaryDir()`.
 */
import path from 'path';
import fs from 'fs/promises';
import { spawn } from 'child_process';
import type { TtsVoice, ReloqSettings } from '$lib/types';
import { DEFAULT_RELOQ_SETTINGS, hasSpeakableText, reloqArgs } from '$lib/utils/reloqSettings';
import { env } from '$env/dynamic/private';
import { TtsError } from './errors';
import { assertExecutable, assertFfmpeg, wavSampleBytes } from './localEngine';
import { silentMp3 } from './silence';

const TIMEOUT_MS = 60000;
const IS_WINDOWS = process.platform === 'win32';

/** Root of the shipped bundle (bin/ + dictionaries/). */
export function reloqDir(): string {
	return env.RELOQ_DIR?.trim() || path.join(process.cwd(), 'reloq');
}
function binPath(): string {
	return path.join(reloqDir(), 'bin', IS_WINDOWS ? 'reloq_synth.exe' : 'reloq_synth');
}
/** The ReLoq community dictionaries (English + German), shipped with the bundle. */
export function communityDictionaryDir(): string {
	return path.join(reloqDir(), 'dictionaries', 'community');
}
/** ecobox's own dictionaries (carried over from the old ELF engine); editable. */
export function customDictionaryDir(): string {
	return env.RELOQ_CUSTOM_DICTIONARY_DIR?.trim() || path.join(reloqDir(), 'dictionaries', 'custom');
}
function mergedDictionaryDir(): string {
	const dbPath = env.DATABASE_URL?.replace('file:', '') || './data/ecobox.db';
	return path.join(path.dirname(dbPath), 'reloq-dictionaries');
}

/** Run a command, optionally feeding stdin, and collect stdout. */
function run(
	cmd: string,
	args: string[],
	stdin: Buffer | null
): Promise<{ code: number | null; stdout: Buffer; stderr: string }> {
	return new Promise((resolve, reject) => {
		const child = spawn(cmd, args, { stdio: ['pipe', 'pipe', 'pipe'] });
		const out: Buffer[] = [];
		let errText = '';
		const timer = setTimeout(() => {
			child.kill('SIGKILL');
			reject(new TtsError(504, 'ReLoq C synthesis timed out'));
		}, TIMEOUT_MS);
		child.stdout.on('data', (c: Buffer) => out.push(c));
		child.stderr.on('data', (c: Buffer) => (errText += c.toString()));
		child.on('error', (e) => {
			clearTimeout(timer);
			const hint = (e as NodeJS.ErrnoException).code === 'ENOENT' ? 'not found — is it installed?' : e.message;
			reject(new TtsError(500, `ReLoq C: cannot run ${path.basename(cmd)} (${hint})`));
		});
		child.on('close', (code) => {
			clearTimeout(timer);
			resolve({ code, stdout: Buffer.concat(out), stderr: errText.trim() });
		});
		child.stdin.on('error', () => {}); // a child that exits early must not crash us
		if (stdin) child.stdin.end(stdin);
		else child.stdin.end();
	});
}

// ---------------------------------------------------------------------------
// Dictionaries

/** Newest mtime among the .dic files of `dir` (0 when the dir is missing). */
async function newestDic(dir: string): Promise<number> {
	try {
		const names = (await fs.readdir(dir)).filter((n) => n.toLowerCase().endsWith('.dic'));
		const stats = await Promise.all(names.map((n) => fs.stat(path.join(dir, n))));
		return Math.max(0, ...stats.map((s) => s.mtimeMs));
	} catch {
		return 0;
	}
}

async function readDic(dir: string, name: string): Promise<string[]> {
	try {
		// Dictionaries are Windows-1252; latin1 round-trips every byte unchanged.
		return (await fs.readFile(path.join(dir, name), 'latin1')).split(/\r?\n/).filter((l) => l.trim());
	} catch {
		return [];
	}
}

/**
 * Build the "both" dictionary set: for every volume (e.g. `ENUmain.dic`), the
 * custom entries first, then the community entries whose key the custom file does
 * not define — so ecobox's own pronunciations win. The engine reads one directory,
 * hence the merged copy (in the data dir, outside the bundle). Rebuilt whenever a
 * source file is newer than the last build.
 */
export function mergeDictionaries(custom: string[], community: string[]): string[] {
	const keys = new Set(custom.map((l) => l.split('\t')[0]));
	return [...custom, ...community.filter((l) => !keys.has(l.split('\t')[0]))];
}

let merging: Promise<string> | null = null;
let mergedAt = 0;

async function mergedDir(): Promise<string> {
	const newest = Math.max(await newestDic(customDictionaryDir()), await newestDic(communityDictionaryDir()));
	const out = mergedDictionaryDir();
	if (mergedAt >= newest && mergedAt > 0) return out;
	if (merging) return merging;
	merging = (async () => {
		const names = new Map<string, string>(); // lower-case → canonical name
		for (const dir of [communityDictionaryDir(), customDictionaryDir()]) {
			for (const n of await fs.readdir(dir).catch(() => [] as string[]))
				if (n.toLowerCase().endsWith('.dic')) names.set(n.toLowerCase(), n);
		}
		const tmp = `${out}.tmp-${process.pid}`;
		await fs.rm(tmp, { recursive: true, force: true });
		await fs.mkdir(tmp, { recursive: true });
		for (const name of names.values()) {
			const lines = mergeDictionaries(
				await readDic(customDictionaryDir(), name),
				await readDic(communityDictionaryDir(), name)
			);
			await fs.writeFile(path.join(tmp, name), lines.join('\r\n') + '\r\n', 'latin1');
		}
		await fs.rm(out, { recursive: true, force: true });
		await fs.rename(tmp, out);
		mergedAt = Date.now();
		return out;
	})().finally(() => (merging = null));
	return merging;
}

/** The directory to pass as `--dictionary-dir`, or null for none. */
async function dictionaryDir(choice: ReloqSettings['dictionaries']): Promise<string | null> {
	switch (choice) {
		case 'community':
			return communityDictionaryDir();
		case 'custom':
			return customDictionaryDir();
		case 'both':
			return mergedDir();
		default:
			return null;
	}
}

// ---------------------------------------------------------------------------
// Voices, health, synthesis

/** 8 presets × 15 languages, straight from the engine's tables. */
export async function reloqVoices(): Promise<TtsVoice[]> {
	const res = await run(binPath(), ['--list'], null);
	if (res.code !== 0) throw new TtsError(500, res.stderr || 'ReLoq C voice list failed');
	try {
		return (JSON.parse(res.stdout.toString('utf8')) as TtsVoice[]).map(({ id, name, lang }) => ({ id, name, lang }));
	} catch {
		throw new TtsError(500, 'ReLoq C returned an unparseable voice list');
	}
}

/** Settings "Test": binary present + runnable, ffmpeg present, and a real synthesis works. */
export async function reloqHealthCheck(): Promise<{ ok: boolean; message: string; voiceCount?: number }> {
	try {
		await assertExecutable(binPath(), 'ReLoq C');
		await assertFfmpeg('ReLoq C');
		const voices = await reloqVoices();
		if (voices.length === 0) return { ok: false, message: 'ReLoq C loaded but offers no voices.' };
		const probe = await run(binPath(), [], Buffer.from('Test.'));
		if (probe.code !== 0 || wavSampleBytes(probe.stdout) === 0)
			return { ok: false, message: probe.stderr || 'ReLoq C could not synthesize a test sentence.' };
		return { ok: true, message: 'ok', voiceCount: voices.length };
	} catch (e) {
		return { ok: false, message: e instanceof Error ? e.message : 'ReLoq C check failed.' };
	}
}

/**
 * Synthesize `text` → MP3. `voiceId` is "<Preset>-<lang>-<REGION>" (e.g.
 * "Reed-en-US"; default Reed American English). `rate` is the reading-speed
 * multiplier, baked into synthesis (native speed, or WPM × rate when WPM is set),
 * so the caller folds it into the cache key.
 */
export async function reloqSynthesize(opts: {
	voiceId: string;
	text: string;
	settings?: ReloqSettings;
	rate?: number;
}): Promise<Buffer> {
	// Nothing pronounceable (a scene-break em-dash, "* * *", a stray zero-width
	// space): silence. ReLoq would otherwise NAME the symbol — its UTF-8 input
	// treats a lone character as a spelling request — mid-book.
	if (!hasSpeakableText(opts.text)) return silentMp3();
	const settings = opts.settings ?? DEFAULT_RELOQ_SETTINGS;
	const args = reloqArgs(settings, opts.rate);
	if (opts.voiceId) args.push('--voice-id', opts.voiceId);
	const dict = await dictionaryDir(settings.dictionaries).catch(() => null);
	if (dict) args.push('--dictionary-dir', dict);

	const synth = await run(binPath(), args, Buffer.from(opts.text, 'utf8'));
	if (synth.code !== 0) throw new TtsError(502, synth.stderr || 'ReLoq C produced no audio');
	// Exit 0 with no samples = nothing to pronounce (a lone em-dash): real silence,
	// never a frameless MP3 the browser can't decode. See silentMp3().
	if (wavSampleBytes(synth.stdout) === 0) return silentMp3();

	const mp3 = await run(
		'ffmpeg',
		['-hide_banner', '-loglevel', 'error', '-f', 'wav', '-i', 'pipe:0', '-f', 'mp3', '-b:a', '64k', 'pipe:1'],
		synth.stdout
	);
	if (mp3.code !== 0 || mp3.stdout.length === 0) throw new TtsError(502, mp3.stderr || 'ReLoq C MP3 transcode failed');
	return mp3.stdout;
}

/**
 * A value that changes whenever the chosen dictionaries change on disk — folded
 * into the audio-cache key so an edited .dic re-synthesizes.
 */
export async function reloqDictionaryStamp(choice: ReloqSettings['dictionaries']): Promise<number> {
	if (choice === 'off') return 0;
	const dirs =
		choice === 'community'
			? [communityDictionaryDir()]
			: choice === 'custom'
				? [customDictionaryDir()]
				: [communityDictionaryDir(), customDictionaryDir()];
	return Math.round(Math.max(0, ...(await Promise.all(dirs.map(newestDic)))));
}

/**
 * Identifies the engine build (the binary's mtime), folded into the audio-cache
 * key so audio made by an older ReLoq C is re-synthesized after `reloq/update.sh`.
 */
export async function reloqEngineStamp(): Promise<number> {
	try {
		return Math.round((await fs.stat(binPath())).mtimeMs);
	} catch {
		return 0;
	}
}
