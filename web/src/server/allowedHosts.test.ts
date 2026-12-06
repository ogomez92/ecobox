import { describe, it, expect } from 'vitest';
import { isHostAllowed, parseAllowedHosts } from './allowedHosts';

describe('parseAllowedHosts', () => {
	it('splits, trims, lowercases and drops empties', () => {
		expect(parseAllowedHosts(' Media.Example.com, localhost:4923 ,,')).toEqual([
			'media.example.com',
			'localhost:4923'
		]);
		expect(parseAllowedHosts(undefined)).toEqual([]);
		expect(parseAllowedHosts('')).toEqual([]);
	});
});

describe('isHostAllowed', () => {
	const allowed = parseAllowedHosts('media.example.com,localhost:4923,[::1]');

	it('allows everything when the list is empty', () => {
		expect(isHostAllowed('evil.example', [])).toBe(true);
		expect(isHostAllowed(null, [])).toBe(true);
	});

	it('matches a bare entry on any port, case-insensitively', () => {
		expect(isHostAllowed('media.example.com', allowed)).toBe(true);
		expect(isHostAllowed('MEDIA.example.com:443', allowed)).toBe(true);
		expect(isHostAllowed('media.example.com.', allowed)).toBe(true);
	});

	it('requires the exact port when the entry has one', () => {
		expect(isHostAllowed('localhost:4923', allowed)).toBe(true);
		expect(isHostAllowed('localhost:80', allowed)).toBe(false);
		expect(isHostAllowed('localhost', allowed)).toBe(false);
	});

	it('handles IPv6 literals', () => {
		expect(isHostAllowed('[::1]:4923', allowed)).toBe(true);
		expect(isHostAllowed('[::2]', allowed)).toBe(false);
	});

	it('rejects other hosts and a missing header', () => {
		expect(isHostAllowed('rebind.attacker.example', allowed)).toBe(false);
		expect(isHostAllowed('media.example.com.attacker.example', allowed)).toBe(false);
		expect(isHostAllowed(null, allowed)).toBe(false);
	});
});
