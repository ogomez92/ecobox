import Database from 'better-sqlite3';
import { drizzle, type BetterSQLite3Database } from 'drizzle-orm/better-sqlite3';
import * as schema from './schema';
import { accountEnv as env, currentAccount } from '$server/accounts';
import path from 'path';
import fs from 'fs';

/**
 * One SQLite database per account (see `$server/accounts`). The default account
 * uses `.env`'s DATABASE_URL as before; others default to
 * `data/accounts/<id>/ecobox.db`. `db` is a proxy that resolves to the current
 * request's account, so every `db.select()…` call site is unchanged.
 */
type Db = BetterSQLite3Database<typeof schema>;
const opened = new Map<string, Db>();

function openDb(dbPath: string): Db {
	const dbDir = path.dirname(dbPath);
	if (!fs.existsSync(dbDir)) fs.mkdirSync(dbDir, { recursive: true });
	const sqlite = new Database(dbPath);
	sqlite.pragma('journal_mode = WAL');
	sqlite.pragma('foreign_keys = ON');
	initSchema(sqlite);
	return drizzle(sqlite, { schema });
}

function currentDb(): Db {
	const dbPath = path.resolve(env.DATABASE_URL?.replace('file:', '') || './data/ecobox.db');
	let d = opened.get(dbPath);
	if (!d) {
		d = openDb(dbPath);
		opened.set(dbPath, d);
		if (currentAccount().id !== 'default') console.log(`accounts: opened ${dbPath}`);
	}
	return d;
}

export const db: Db = new Proxy({} as Db, {
	get(_t, prop) {
		const target = currentDb();
		const value = Reflect.get(target, prop, target);
		return typeof value === 'function' ? value.bind(target) : value;
	}
});
export type Database = Db;

function initSchema(sqlite: InstanceType<typeof Database>) {
	// Initialize tables
	sqlite.exec(`
		CREATE TABLE IF NOT EXISTS media_metadata (
			path TEXT PRIMARY KEY,
			last_played_position REAL DEFAULT 0,
			duration REAL,
			is_favorite INTEGER DEFAULT 0,
			last_played_date INTEGER
		);

		CREATE TABLE IF NOT EXISTS bookmarks (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			media_path TEXT NOT NULL REFERENCES media_metadata(path) ON DELETE CASCADE,
			time REAL NOT NULL,
			label TEXT,
			created_at INTEGER NOT NULL
		);

		CREATE TABLE IF NOT EXISTS chaptered_metadata (
			folder_path TEXT PRIMARY KEY,
			current_file_path TEXT,
			current_file_position REAL DEFAULT 0,
			total_duration REAL
		);

		CREATE TABLE IF NOT EXISTS chaptered_bookmarks (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			folder_path TEXT NOT NULL REFERENCES chaptered_metadata(folder_path) ON DELETE CASCADE,
			file_path TEXT NOT NULL,
			time REAL NOT NULL,
			label TEXT,
			created_at INTEGER NOT NULL
		);

		CREATE TABLE IF NOT EXISTS protected_paths (
			path TEXT PRIMARY KEY,
			created_at INTEGER NOT NULL
		);

		CREATE TABLE IF NOT EXISTS media_durations (
			path TEXT PRIMARY KEY,
			duration REAL NOT NULL,
			size INTEGER NOT NULL,
			mtime INTEGER NOT NULL
		);

		CREATE TABLE IF NOT EXISTS settings (
			key TEXT PRIMARY KEY,
			value TEXT NOT NULL
		);

		CREATE TABLE IF NOT EXISTS book_metadata (
			book_folder_path TEXT PRIMARY KEY,
			current_chunk_index INTEGER DEFAULT 0,
			total_chunks INTEGER,
			last_read_date INTEGER,
			is_favorite INTEGER DEFAULT 0
		);

		CREATE TABLE IF NOT EXISTS book_bookmarks (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			book_folder_path TEXT NOT NULL,
			chunk_index INTEGER NOT NULL,
			label TEXT,
			created_at INTEGER NOT NULL
		);

		CREATE TABLE IF NOT EXISTS tts_credentials (
			service TEXT PRIMARY KEY,
			api_key TEXT,
			region TEXT,
			model TEXT,
			voice_id TEXT,
			enabled INTEGER DEFAULT 0,
			stability REAL,
			similarity_boost REAL,
			style REAL,
			use_speaker_boost INTEGER,
			reloq_settings TEXT
		);

		CREATE TABLE IF NOT EXISTS ai_credentials (
			provider TEXT PRIMARY KEY,
			api_key TEXT,
			updated_at INTEGER NOT NULL
		);

		CREATE TABLE IF NOT EXISTS deletion_history (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			path TEXT NOT NULL,
			name TEXT NOT NULL,
			is_directory INTEGER NOT NULL DEFAULT 0,
			source TEXT NOT NULL DEFAULT 'user',
			deleted_at INTEGER NOT NULL
		);

		CREATE TABLE IF NOT EXISTS recent_files (
			path TEXT PRIMARY KEY,
			name TEXT NOT NULL,
			kind TEXT NOT NULL,
			accessed_at INTEGER NOT NULL
		);

		CREATE TABLE IF NOT EXISTS video_descriptions (
			path TEXT PRIMARY KEY,
			language TEXT NOT NULL,
			size INTEGER NOT NULL,
			mtime INTEGER NOT NULL,
			duration REAL NOT NULL,
			chunk_seconds INTEGER NOT NULL,
			total_chunks INTEGER NOT NULL,
			done_chunks INTEGER NOT NULL DEFAULT 0,
			status TEXT NOT NULL,
			error_code TEXT,
			error_detail TEXT,
			cues TEXT NOT NULL DEFAULT '[]',
			memory TEXT,
			model TEXT,
			updated_at INTEGER NOT NULL
		);

		CREATE INDEX IF NOT EXISTS idx_recent_files_accessed ON recent_files(accessed_at DESC);
		CREATE INDEX IF NOT EXISTS idx_bookmarks_media_path ON bookmarks(media_path);
		CREATE INDEX IF NOT EXISTS idx_chaptered_bookmarks_folder ON chaptered_bookmarks(folder_path);
		CREATE INDEX IF NOT EXISTS idx_book_bookmarks_path ON book_bookmarks(book_folder_path);
	`);

	// Idempotent column additions for DBs created before a column existed.
	// (CREATE TABLE IF NOT EXISTS above won't alter a pre-existing table.)
	const deletionHistoryColumns = sqlite
		.prepare('PRAGMA table_info(deletion_history)')
		.all() as { name: string }[];
	if (!deletionHistoryColumns.some((c) => c.name === 'source')) {
		sqlite.exec("ALTER TABLE deletion_history ADD COLUMN source TEXT NOT NULL DEFAULT 'user'");
	}

	// ElevenLabs voice_settings columns added after tts_credentials shipped.
	const ttsCredentialColumns = sqlite
		.prepare('PRAGMA table_info(tts_credentials)')
		.all() as { name: string }[];
	for (const [col, type] of [
		['stability', 'REAL'],
		['similarity_boost', 'REAL'],
		['style', 'REAL'],
		['use_speaker_boost', 'INTEGER'],
		// ReLoq C settings (JSON), added when it replaced ELF.
		['reloq_settings', 'TEXT']
	] as const) {
		if (!ttsCredentialColumns.some((c) => c.name === col)) {
			sqlite.exec(`ALTER TABLE tts_credentials ADD COLUMN ${col} ${type}`);
		}
	}
	migrateElfToReloq(sqlite);
}

/**
 * One-time move from the removed ELF engine to ReLoq C (2026-12-09): the `elf`
 * credentials row becomes `reloq` (voice ids are the same "<Preset>-<lang>"
 * form), its voice knobs move into `reloq_settings`, a `ttsService` of `elf`
 * becomes `reloq`, and the old `elf_*` columns are dropped. Idempotent.
 */
function migrateElfToReloq(sqlite: InstanceType<typeof Database>) {
	const cols = (sqlite.prepare('PRAGMA table_info(tts_credentials)').all() as { name: string }[]).map(
		(c) => c.name
	);
	const hasElfCols = cols.includes('elf_customize');
	const elf = sqlite.prepare("SELECT * FROM tts_credentials WHERE service = 'elf'").get() as
		| Record<string, unknown>
		| undefined;
	const tx = sqlite.transaction(() => {
		if (elf) {
			const has = sqlite.prepare("SELECT 1 FROM tts_credentials WHERE service = 'reloq'").get();
			if (!has) {
				const knobs: Record<string, unknown> = {};
				if (hasElfCols) {
					knobs.customizeVoice = !!elf.elf_customize;
					for (const [k, c] of [
						['headSize', 'elf_head_size'],
						['pitch', 'elf_pitch'],
						['inflection', 'elf_inflection'],
						['roughness', 'elf_roughness'],
						['breathiness', 'elf_breathiness'],
						['volume', 'elf_volume']
					])
						if (elf[c] != null) knobs[k] = elf[c];
				}
				sqlite
					.prepare(
						"INSERT INTO tts_credentials (service, voice_id, enabled, reloq_settings) VALUES ('reloq', ?, ?, ?)"
					)
					.run(elf.voice_id ?? null, elf.enabled ?? 0, JSON.stringify(knobs));
			}
			sqlite.prepare("DELETE FROM tts_credentials WHERE service = 'elf'").run();
		}
		sqlite.prepare("UPDATE settings SET value = ? WHERE key = 'ttsService' AND value = ?").run(
			JSON.stringify('reloq'),
			JSON.stringify('elf')
		);
		sqlite.prepare("UPDATE settings SET value = 'reloq' WHERE key = 'ttsService' AND value = 'elf'").run();
	});
	tx();
	if (hasElfCols) {
		for (const c of cols.filter((n) => n.startsWith('elf_')))
			sqlite.exec(`ALTER TABLE tts_credentials DROP COLUMN ${c}`);
	}
}

export { schema };
