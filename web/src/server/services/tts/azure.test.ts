import { describe, it, expect, vi, afterEach } from 'vitest';
import { azureSynthesize, azureVoices, isValidAzureRegion } from './azure';

afterEach(() => vi.unstubAllGlobals());

describe('isValidAzureRegion', () => {
	it('accepts real region names', () => {
		for (const r of ['westeurope', 'eastus', 'eastus2', 'WestEurope']) {
			expect(isValidAzureRegion(r)).toBe(true);
		}
	});

	it('rejects anything that could change the host', () => {
		for (const r of ['', 'attacker.example/x#', 'a.b', 'west europe', 'x@y', 'eastus:443', 'a/b', 'x#']) {
			expect(isValidAzureRegion(r)).toBe(false);
		}
	});
});

describe('Azure requests', () => {
	it('never sends the key to a host built from a bad stored region', async () => {
		const fetchMock = vi.fn();
		vi.stubGlobal('fetch', fetchMock);
		const opts = { apiKey: 'secret', region: 'attacker.example/x#', voiceId: 'v', text: 'hi', lang: 'en-US' };
		await expect(azureSynthesize(opts)).rejects.toMatchObject({ status: 400 });
		await expect(azureVoices(opts)).rejects.toMatchObject({ status: 400 });
		expect(fetchMock).not.toHaveBeenCalled();
	});

	it('calls the regional endpoint for a valid region', async () => {
		const fetchMock = vi.fn().mockResolvedValue(new Response('[]', { status: 200 }));
		vi.stubGlobal('fetch', fetchMock);
		await azureVoices({ apiKey: 'k', region: 'westeurope' });
		expect(fetchMock.mock.calls[0][0]).toBe(
			'https://westeurope.tts.speech.microsoft.com/cognitiveservices/voices/list'
		);
	});
});
