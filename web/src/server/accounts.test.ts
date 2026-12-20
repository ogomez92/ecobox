import { describe, it, expect, vi } from 'vitest';

const mockEnv: Record<string, string | undefined> = { APP_PASSWORD: 'main', MEDIA_ROOT: '/media/main', RELOQ_DIR: '/reloq', ANTHROPIC_API_KEY: 'sk-main' };
vi.mock('$env/dynamic/private', () => ({ env: mockEnv }));

const { parseAccountsToml, buildAccounts, runAs, accountEnv, scopedKey, unscopedKey, defaultAccount } = await import('./accounts');

describe('parseAccountsToml', () => {
	it('reads tables, quoted values and comments', () => {
		const parsed = parseAccountsToml(`
# extra accounts
[accounts.anna]
password = "pa#ss\\"word" # trailing comment
MEDIA_ROOT = '/mnt/anna'

[accounts."bob"]
password = "b"
`);
		expect(parsed).toEqual({
			anna: { password: 'pa#ss"word', MEDIA_ROOT: '/mnt/anna' },
			bob: { password: 'b' }
		});
	});

	it('rejects keys outside an account table and unquoted strings', () => {
		expect(() => parseAccountsToml('password = "x"')).toThrow();
		expect(() => parseAccountsToml('[accounts.a]\nMEDIA_ROOT = /x')).toThrow();
		expect(() => parseAccountsToml('[other]\n')).toThrow();
	});
});

describe('buildAccounts', () => {
	it('skips accounts without a password or media root, or reusing a password', () => {
		const err = vi.spyOn(console, 'error').mockImplementation(() => {});
		const accounts = buildAccounts(
			{
				ok: { password: 'p1', MEDIA_ROOT: '/a' },
				nopw: { MEDIA_ROOT: '/a' },
				nomedia: { password: 'p2' },
				dupmain: { password: 'main', MEDIA_ROOT: '/a' },
				dup: { password: 'p1', MEDIA_ROOT: '/b' },
				default: { password: 'p3', MEDIA_ROOT: '/c' }
			},
			'main'
		);
		err.mockRestore();
		expect(accounts.map((a) => a.id)).toEqual(['ok']);
		expect(accounts[0].env.DATABASE_URL).toBe('file:./data/accounts/ok/ecobox.db');
	});
});

describe('accountEnv', () => {
	const anna = buildAccounts({ anna: { password: 'p', MEDIA_ROOT: '/mnt/anna' } }, 'main')[0];

	it('is the plain env for the default account', () => {
		expect(accountEnv.MEDIA_ROOT).toBe('/media/main');
		expect(accountEnv.ANTHROPIC_API_KEY).toBe('sk-main');
	});

	it('isolates account keys but shares engine config', () => {
		runAs(anna, () => {
			expect(accountEnv.MEDIA_ROOT).toBe('/mnt/anna');
			expect(accountEnv.ANTHROPIC_API_KEY).toBeUndefined();
			expect(accountEnv.RELOQ_DIR).toBe('/reloq');
		});
	});

	it('survives an await', async () => {
		await runAs(anna, async () => {
			await new Promise((r) => setTimeout(r, 1));
			expect(accountEnv.MEDIA_ROOT).toBe('/mnt/anna');
		});
	});

	it('scopes map keys per account', () => {
		expect(scopedKey('a/b')).toBe('a/b');
		const k = scopedKey('a/b', anna);
		expect(k).not.toBe('a/b');
		expect(unscopedKey(k, anna)).toBe('a/b');
		expect(unscopedKey(k, defaultAccount())).toBeNull();
		expect(unscopedKey('a/b', anna)).toBeNull();
	});
});
