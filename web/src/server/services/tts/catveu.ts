/**
 * CatVeu adapter — a local Catalan neural TTS (Matxa-TTS v2 + WaveNeXt, ONNX) that
 * runs as its own long-lived HTTP service (`catveu.service`, see CLAUDE.md), not as
 * a per-unit spawn like ReLoq C/Piper. Loading the 270 MB model takes ~2.5–3 s, which is
 * longer than synthesizing a typical sentence, so a resident server is the only way
 * to keep book reading responsive.
 *
 * The server listens on loopback only (127.0.0.1:5500 by default) and requires a
 * bearer token (CATVEU_TOKEN, shared via the env). API:
 *   POST /speak?spk=0-46&speed=1.0&format=wav   body: text/plain UTF-8 → audio/wav
 *   GET  /health                                 → "ok"
 * Output is 16-bit mono 22.05 kHz WAV, which we transcode to MP3 to fit the
 * audio/mpeg pipeline + on-disk cache the other server-synthesized services share.
 *
 * Rate is baked into synthesis through the server's native `speed` (>1 = faster),
 * like ReLoq C and Piper, so it's in TTS_BAKED_RATE_SERVICES and part of the cache key.
 * The model is multispeaker (47 speakers); each speaker is a selectable voice.
 */
import { spawn } from 'child_process';
import type { TtsVoice } from '$lib/types';
import { env } from '$env/dynamic/private';
import { TtsError } from './errors';
import { assertFfmpeg, wavSampleBytes } from './localEngine';
import { silentMp3 } from './silence';

/** Speakers the bundled model exposes (the server reports `spk must be 0-46`). */
const SPEAKER_COUNT = 47;
const DEFAULT_SPEAKER = 0;
const TIMEOUT_MS = 120000;

/**
 * Post-processing applied while transcoding. The raw model output is quiet and its
 * loudness varies wildly per speaker (measured −20 to −32 LUFS, peaks −3 to −13 dBFS),
 * so a fixed gain can't work: each unit is loudness-normalized to −16 LUFS / −1.5 dBTP
 * (spoken-word target), after a light speech EQ — rumble cut, a little less 250 Hz mud,
 * presence at ~3.2 kHz and some air, which the 22 kHz vocoder output lacks.
 * Result: −16…−19 LUFS across speakers. ~0.5 s of ffmpeg per sentence.
 */
const AUDIO_FILTER =
	'highpass=f=70,equalizer=f=250:t=q:w=1:g=-2,equalizer=f=3200:t=q:w=1.2:g=3,' +
	'highshelf=f=7500:g=2,loudnorm=I=-16:TP=-1.5:LRA=11';
/**
 * Folded into the audio-cache key (as `model`, see synthesizeCached.ts) — bump it
 * whenever AUDIO_FILTER changes so already-cached units are re-synthesized.
 */
export const CATVEU_AUDIO_VERSION = 'post-v1';

function baseUrl(): string {
	return (env.CATVEU_URL?.trim() || 'http://127.0.0.1:5500').replace(/\/+$/, '');
}

function authHeaders(): Record<string, string> {
	const token = env.CATVEU_TOKEN?.trim();
	return token ? { Authorization: `Bearer ${token}` } : {};
}

export function catveuVoices(): TtsVoice[] {
	return Array.from({ length: SPEAKER_COUNT }, (_, i) => ({
		id: String(i),
		name: `Veu ${i + 1}`,
		lang: 'ca-ES'
	}));
}

function speakerOf(voiceId: string): number {
	if (!voiceId) return DEFAULT_SPEAKER;
	const n = Number(voiceId);
	if (!Number.isInteger(n) || n < 0 || n >= SPEAKER_COUNT) throw new TtsError(400, 'Invalid CatVeu voice id');
	return n;
}

/** fetch() against the CatVeu service, turning connection failures into a clear 503. */
async function call(pathAndQuery: string, init: RequestInit = {}): Promise<Response> {
	try {
		return await fetch(`${baseUrl()}${pathAndQuery}`, {
			...init,
			headers: { ...authHeaders(), ...(init.headers as Record<string, string>) },
			signal: AbortSignal.timeout(TIMEOUT_MS)
		});
	} catch (e) {
		if ((e as Error)?.name === 'TimeoutError') throw new TtsError(504, 'CatVeu synthesis timed out');
		throw new TtsError(503, 'CatVeu service is not running (systemctl status catveu).');
	}
}

/** WAV buffer → MP3 via ffmpeg. */
function toMp3(wav: Buffer): Promise<Buffer> {
	return new Promise((resolve, reject) => {
		const child = spawn(
			'ffmpeg',
			[
				'-hide_banner', '-loglevel', 'error', '-f', 'wav', '-i', 'pipe:0',
				'-af', AUDIO_FILTER, '-ar', '22050',
				'-f', 'mp3', '-b:a', '64k', 'pipe:1'
			],
			{ stdio: ['pipe', 'pipe', 'pipe'] }
		);
		const out: Buffer[] = [];
		let errText = '';
		child.stdout.on('data', (c: Buffer) => out.push(c));
		child.stderr.on('data', (c: Buffer) => (errText += c.toString()));
		child.on('error', (e) => reject(new TtsError(500, `CatVeu: cannot run ffmpeg (${e.message})`)));
		child.on('close', (code) => {
			const mp3 = Buffer.concat(out);
			if (code !== 0 || mp3.length === 0) reject(new TtsError(502, errText.trim() || 'CatVeu MP3 transcode failed'));
			else resolve(mp3);
		});
		child.stdin.end(wav);
	});
}

export async function catveuSynthesize(opts: { voiceId: string; text: string; rate?: number }): Promise<Buffer> {
	const text = (opts.text || '').replace(/\s+/g, ' ').trim();
	if (!text) return silentMp3();
	const spk = speakerOf(opts.voiceId);
	const rate = opts.rate != null && Number.isFinite(opts.rate) && opts.rate > 0 ? opts.rate : 1;
	const qs = new URLSearchParams({ spk: String(spk), speed: rate.toFixed(3), format: 'wav' });

	const res = await call(`/speak?${qs}`, {
		method: 'POST',
		headers: { 'Content-Type': 'text/plain; charset=utf-8' },
		body: text
	});
	if (!res.ok) {
		const msg = (await res.text().catch(() => '')).trim();
		if (res.status === 401) throw new TtsError(500, 'CatVeu rejected the token (check CATVEU_TOKEN).');
		throw new TtsError(502, `CatVeu: ${msg || `HTTP ${res.status}`}`);
	}
	const wav = Buffer.from(await res.arrayBuffer());
	// Ran fine but nothing to pronounce (e.g. a lone em-dash) — see localEngine.ts.
	if (wavSampleBytes(wav) === 0) return silentMp3();
	return toMp3(wav);
}

/** Settings "Test" preflight: service reachable, token accepted, ffmpeg present. Never throws. */
export async function catveuHealthCheck(): Promise<{ ok: boolean; message: string; voiceCount?: number }> {
	try {
		const health = await call('/health');
		if (!health.ok) return { ok: false, message: `CatVeu service answered HTTP ${health.status}.` };
		// /health is unauthenticated; a tiny synthesis proves the token too.
		const probe = await call('/speak?text=a&spk=0', { method: 'GET' });
		if (probe.status === 401) return { ok: false, message: 'CatVeu rejected the token (check CATVEU_TOKEN).' };
		if (!probe.ok) return { ok: false, message: `CatVeu synthesis failed (HTTP ${probe.status}).` };
		await probe.arrayBuffer();
		await assertFfmpeg('CatVeu');
		return { ok: true, message: 'ok', voiceCount: SPEAKER_COUNT };
	} catch (e) {
		if (e instanceof TtsError) return { ok: false, message: e.message };
		return { ok: false, message: e instanceof Error ? e.message : 'CatVeu check failed.' };
	}
}
