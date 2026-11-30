import { env as baseEnv } from '$env/dynamic/private';
import { AsyncLocalStorage } from 'node:async_hooks';
import fs from 'node:fs';
import path from 'node:path';

/**
 * Accounts — several passwords, each opening its own library.
 *
 * The `.env` `APP_PASSWORD` is the **default** account: it keeps the `.env`
 * MEDIA_ROOT, DATABASE_URL and keys exactly as before. Extra accounts live in a
 * TOML file (`ACCOUNTS_FILE`, default `<cwd>/accounts.toml`, gitignored):
 *
 *     [accounts.anna]
 *     password = "…"
 *     MEDIA_ROOT = "/mnt/storagebox/anna"     # required
 *     ANTHROPIC_API_KEY = "sk-ant-…"          # optional, any env key
 *
 * Nothing on the wire changes: the browser cookie is still a hash of whichever
 * password was typed, and the iOS app still sends its password via Basic auth.
 * The server just maps that password to an account and runs the request inside
 * it (AsyncLocalStorage), so `accountEnv` and `db` resolve to that account.
 *
 * Isolation: the keys in `ACCOUNT_KEYS` are never inherited from `.env` by an
 * extra account — its media, database (and with it the TTS cache, saved TTS
 * keys/settings and the audiobook work dir, derived from the DB's folder),
 * protect keyword and API keys are its own, or absent. Everything else (engine
 * paths, model names, PORT…) falls through to `.env`; imported Piper and Phonon
 * voices are shared by all accounts. The DB defaults to
 * `data/accounts/<id>/ecobox.db`.
 *
 * The file is re-read when its mtime changes (checked at most every 2 s), so
 * adding an account needs no restart.
 */

export interface Account {
	id: string;
	password: string;
	/** Env overrides; empty for the default account. */
	env: Record<string, string>;
}

export const DEFAULT_ACCOUNT_ID = 'default';

/** Env keys an extra account never inherits from `.env`. */
export const ACCOUNT_KEYS = new Set([
	'MEDIA_ROOT',
	'DATABASE_URL',
	'TTS_CACHE_DIR',
	'AUDIOBOOK_WORK_DIR',
	'PROTECT_KEYWORD',
	'ANTHROPIC_API_KEY',
	'ANTHROPIC_AUTH_TOKEN',
	'GEMINI_API_KEY',
	'ELEVENLABS_API_KEY',
	'AZURE_SPEECH_KEY',
	'AZURE_SPEECH_REGION',
	'GOOGLE_TTS_API_KEY'
]);

// ---------------------------------------------------------------------------
// Minimal TOML reader: `[table.sub]` headers, `key = "string" | 'literal' |
// number | bool`, `#` comments. That is all an accounts file needs, and it
// keeps this free of a dependency.
// ---------------------------------------------------------------------------

export function parseAccountsToml(text: string): Record<string, Record<string, string>> {
	const out: Record<string, Record<string, string>> = {};
	let current: Record<string, string> | null = null;
	const lines = text.split(/\r?\n/);
	for (let n = 0; n < lines.length; n++) {
		const line = stripComment(lines[n]).trim();
		if (!line) continue;
		const header = /^\[\s*([^\]]+?)\s*\]$/.exec(line);
		if (header) {
			const parts = header[1].split('.').map((p) => unquote(p.trim()));
			if (parts.length !== 2 || parts[0] !== 'accounts' || !parts[1]) {
				throw new Error(`accounts file line ${n + 1}: expected [accounts.<name>]`);
			}
			current = out[parts[1]] = out[parts[1]] ?? {};
			continue;
		}
		const kv = /^([A-Za-z0-9_\-]+|"[^"]*")\s*=\s*(.+)$/.exec(line);
		if (!kv) throw new Error(`accounts file line ${n + 1}: cannot parse`);
		if (!current) throw new Error(`accounts file line ${n + 1}: key outside [accounts.<name>]`);
		current[unquote(kv[1])] = parseValue(kv[2].trim(), n + 1);
	}
	return out;
}

function stripComment(line: string): string {
	let quote: string | null = null;
	for (let i = 0; i < line.length; i++) {
		const c = line[i];
		if (quote) {
			if (c === '\\' && quote === '"') i++;
			else if (c === quote) quote = null;
		} else if (c === '"' || c === "'") quote = c;
		else if (c === '#') return line.slice(0, i);
	}
	return line;
}

function unquote(s: string): string {
	return s.length >= 2 && s[0] === '"' && s.endsWith('"') ? s.slice(1, -1) : s;
}

function parseValue(raw: string, lineNo: number): string {
	if (raw.startsWith("'")) {
		if (!raw.endsWith("'") || raw.length < 2) throw new Error(`accounts file line ${lineNo}: unterminated string`);
		return raw.slice(1, -1);
	}
	if (raw.startsWith('"')) {
		if (!raw.endsWith('"') || raw.length < 2) throw new Error(`accounts file line ${lineNo}: unterminated string`);
		return raw
			.slice(1, -1)
			.replace(/\\(["\\nt])/g, (_, c: string) => ({ n: '\n', t: '\t', '"': '"', '\\': '\\' })[c] ?? c);
	}
	if (/^(true|false|[-+]?\d+(\.\d+)?)$/.test(raw)) return raw;
	throw new Error(`accounts file line ${lineNo}: values must be quoted strings`);
}

// ---------------------------------------------------------------------------
// Loading
// ---------------------------------------------------------------------------

function accountsFile(): string {
	return path.resolve(baseEnv.ACCOUNTS_FILE || 'accounts.toml');
}

/** Turn parsed TOML into accounts, dropping (with a log line) any that would be ambiguous. */
export function buildAccounts(
	tables: Record<string, Record<string, string>>,
	defaultPassword: string
): Account[] {
	const accounts: Account[] = [];
	const seen = new Set<string>([defaultPassword]);
	for (const [id, table] of Object.entries(tables)) {
		const { password, ...rest } = table;
		if (id === DEFAULT_ACCOUNT_ID || !/^[A-Za-z0-9_\-]+$/.test(id)) {
			console.error(`accounts: skipping "${id}" — names are letters, digits, - and _, and not "default"`);
			continue;
		}
		if (!password) {
			console.error(`accounts: skipping "${id}" — no password`);
			continue;
		}
		if (seen.has(password)) {
			console.error(`accounts: skipping "${id}" — its password is already used by another account`);
			continue;
		}
		if (!rest.MEDIA_ROOT) {
			console.error(`accounts: skipping "${id}" — MEDIA_ROOT is required`);
			continue;
		}
		seen.add(password);
		accounts.push({
			id,
			password,
			env: { DATABASE_URL: `file:./data/accounts/${id}/ecobox.db`, ...rest }
		});
	}
	return accounts;
}

let loaded: { mtimeMs: number; accounts: Account[] } = { mtimeMs: -1, accounts: [] };
let checkedAt = 0;

/** The extra accounts (not including the default one). */
export function extraAccounts(): Account[] {
	const now = Date.now();
	if (now - checkedAt < 2000) return loaded.accounts;
	checkedAt = now;
	const file = accountsFile();
	let mtimeMs: number;
	try {
		mtimeMs = fs.statSync(file).mtimeMs;
	} catch {
		loaded = { mtimeMs: -1, accounts: [] };
		return loaded.accounts;
	}
	if (mtimeMs === loaded.mtimeMs) return loaded.accounts;
	try {
		const tables = parseAccountsToml(fs.readFileSync(file, 'utf8'));
		loaded = { mtimeMs, accounts: buildAccounts(tables, baseEnv.APP_PASSWORD ?? '') };
		console.log(`accounts: loaded ${loaded.accounts.length} extra account(s) from ${file}`);
	} catch (err) {
		// Keep the previous accounts rather than locking everyone out on a typo.
		console.error(`accounts: cannot read ${file}:`, (err as Error).message);
		loaded = { ...loaded, mtimeMs };
	}
	return loaded.accounts;
}

export function defaultAccount(): Account {
	return { id: DEFAULT_ACCOUNT_ID, password: baseEnv.APP_PASSWORD ?? '', env: {} };
}

/** Every account, default first. */
export function allAccounts(): Account[] {
	return [defaultAccount(), ...extraAccounts()];
}

// ---------------------------------------------------------------------------
// Request scope
// ---------------------------------------------------------------------------

const storage = new AsyncLocalStorage<Account>();

/** Run `fn` as `account`; async work started inside inherits it. */
export function runAs<T>(account: Account, fn: () => T): T {
	return storage.run(account, fn);
}

/** The account of the request being served; the default one outside any request. */
export function currentAccount(): Account {
	return storage.getStore() ?? defaultAccount();
}

/**
 * Prefix an in-memory map key with the account, so two libraries that happen to
 * share a relative path never share a job or a cache entry. The default
 * account's keys stay as they were.
 */
export function scopedKey(key: string, account: Account = currentAccount()): string {
	return account.id === DEFAULT_ACCOUNT_ID ? key : `${account.id}\u0000${key}`;
}

/** Inverse of `scopedKey` for the current account: the bare key, or null if it is another account's. */
export function unscopedKey(key: string, account: Account = currentAccount()): string | null {
	if (account.id === DEFAULT_ACCOUNT_ID) return key.includes('\u0000') ? null : key;
	const prefix = `${account.id}\u0000`;
	return key.startsWith(prefix) ? key.slice(prefix.length) : null;
}

/**
 * Drop-in for `$env/dynamic/private`'s `env`, resolved per account. Read it at
 * call time (as every module already does), never cache a value at import.
 */
export const accountEnv: Record<string, string | undefined> = new Proxy({} as Record<string, string | undefined>, {
	get(_t, key) {
		if (typeof key !== 'string') return undefined;
		const account = currentAccount();
		if (account.id === DEFAULT_ACCOUNT_ID) return baseEnv[key];
		if (key in account.env) return account.env[key];
		if (ACCOUNT_KEYS.has(key)) return undefined;
		return baseEnv[key];
	},
	has(_t, key) {
		return typeof key === 'string' && accountEnv[key] !== undefined;
	}
});
