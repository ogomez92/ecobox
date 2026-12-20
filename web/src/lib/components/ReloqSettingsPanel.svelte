<!--
  Every ReLoq C engine setting, grouped like its NVDA add-on. Each change is
  persisted at once through ttsConfigStore.setReloqSettings (PUT /api/tts/config),
  normalized on both sides, and folded into the audio-cache key — so the next
  unit the reader asks for is synthesized with it.
-->
<script lang="ts">
	import { t } from '$lib/i18n/index.svelte';
	import type { MessageKey } from '$lib/i18n/locales/en';
	import { ttsConfigStore } from '$lib/stores/ttsConfig.svelte';
	import { DEFAULT_RELOQ_SETTINGS, RELOQ_SAMPLE_RATES, RELOQ_DICTIONARY_CHOICES } from '$lib/utils/reloqSettings';
	import type { ReloqSettings, ReloqEqFilter } from '$lib/types';

	const s = $derived(ttsConfigStore.get('reloq').reloqSettings);
	let announcement = $state('');

	function set<K extends keyof ReloqSettings>(key: K, value: ReloqSettings[K]) {
		ttsConfigStore.setReloqSettings({ [key]: value } as Partial<ReloqSettings>);
	}
	function num(e: Event): number {
		return Number((e.target as HTMLInputElement | HTMLSelectElement).value);
	}
	function checked(e: Event): boolean {
		return (e.target as HTMLInputElement).checked;
	}
	function setFilter(i: number, patch: Partial<ReloqEqFilter>) {
		const eqFilters = s.eqFilters.map((f, j) => (j === i ? { ...f, ...patch } : f));
		set('eqFilters', eqFilters);
	}
	function reset() {
		ttsConfigStore.setReloqSettings(structuredClone(DEFAULT_RELOQ_SETTINGS));
		announcement = t('settings.reloqResetDone');
	}

	type Slider = { key: keyof ReloqSettings; label: MessageKey; min: number; max: number; step?: number };
	const voiceSliders: Slider[] = [
		{ key: 'headSize', label: 'settings.reloqHeadSize', min: 0, max: 100 },
		{ key: 'pitch', label: 'settings.reloqPitch', min: 0, max: 100 },
		{ key: 'inflection', label: 'settings.reloqInflection', min: 0, max: 100 },
		{ key: 'roughness', label: 'settings.reloqRoughness', min: 0, max: 100 },
		{ key: 'breathiness', label: 'settings.reloqBreathiness', min: 0, max: 100 }
	];
	const eqSliders: Slider[] = [
		{ key: 'eqLow', label: 'settings.reloqEqLow', min: -12, max: 12 },
		{ key: 'eqMid', label: 'settings.reloqEqMid', min: -12, max: 12 },
		{ key: 'eqHigh', label: 'settings.reloqEqHigh', min: -12, max: 12 }
	];
	const germanSliders: Slider[] = [
		{ key: 'germanGlideOpening', label: 'settings.reloqGlideOpening', min: 0, max: 100 },
		{ key: 'germanGlideBackness', label: 'settings.reloqGlideBackness', min: 0, max: 100 },
		{ key: 'germanGlideSoftness', label: 'settings.reloqGlideSoftness', min: 0, max: 100 }
	];
	type Toggle = { key: keyof ReloqSettings; label: MessageKey; desc?: MessageKey };
	const textToggles: Toggle[] = [
		{ key: 'abbreviations', label: 'settings.reloqAbbreviations', desc: 'settings.reloqAbbreviationsDesc' },
		{ key: 'phrasePrediction', label: 'settings.reloqPhrasePrediction', desc: 'settings.reloqPhrasePredictionDesc' },
		{ key: 'wordSegmentation', label: 'settings.reloqWordSegmentation' },
		{ key: 'camelCase', label: 'settings.reloqCamelCase', desc: 'settings.reloqCamelCaseDesc' },
		{ key: 'camelIgnoreDictionary', label: 'settings.reloqCamelIgnoreDictionary' },
		{ key: 'processTags', label: 'settings.reloqProcessTags', desc: 'settings.reloqProcessTagsDesc' }
	];
	const intonationToggles: Toggle[] = [
		{ key: 'originalQuestions', label: 'settings.reloqOriginalQuestions', desc: 'settings.reloqOriginalQuestionsDesc' },
		{ key: 'pitchSmoothing', label: 'settings.reloqPitchSmoothing', desc: 'settings.reloqPitchSmoothingDesc' }
	];
	const dictLabels: Record<string, MessageKey> = {
		both: 'settings.reloqDictBoth',
		community: 'settings.reloqDictCommunity',
		custom: 'settings.reloqDictCustom',
		off: 'settings.reloqDictOff'
	};
	const legend = 'text-sm font-semibold text-gray-800 dark:text-gray-200 mb-2';
	const label = 'block text-sm font-medium text-gray-700 dark:text-gray-300 mb-1';
	const desc = 'text-sm text-gray-500 dark:text-gray-400';
</script>

{#snippet slider(f: Slider)}
	<div>
		<label for={`reloq-${f.key}`} class={label}>{t(f.label)}: {s[f.key]}</label>
		<input
			id={`reloq-${f.key}`}
			type="range"
			min={f.min}
			max={f.max}
			step={f.step ?? 1}
			value={s[f.key] as number}
			onchange={(e) => set(f.key, num(e) as never)}
			aria-valuetext={`${s[f.key]}`}
			class="w-full"
		/>
	</div>
{/snippet}

{#snippet toggle(f: Toggle)}
	<div class="flex items-start gap-3 py-1">
		<input
			id={`reloq-${f.key}`}
			type="checkbox"
			class="mt-1 h-4 w-4"
			checked={s[f.key] as boolean}
			onchange={(e) => set(f.key, checked(e) as never)}
			aria-describedby={f.desc ? `reloq-${f.key}-desc` : undefined}
		/>
		<div>
			<label for={`reloq-${f.key}`} class="text-gray-700 dark:text-gray-300">{t(f.label)}</label>
			{#if f.desc}<p id={`reloq-${f.key}-desc`} class={desc}>{t(f.desc)}</p>{/if}
		</div>
	</div>
{/snippet}

<div class="space-y-6">
	<fieldset class="space-y-3">
		<legend class={legend}>{t('settings.reloqVoiceGroup')}</legend>
		{@render toggle({ key: 'customizeVoice', label: 'settings.reloqCustomize', desc: 'settings.reloqCustomizeDesc' })}
		{#if s.customizeVoice}
			<div>
				<label for="reloq-gender" class={label}>{t('settings.reloqGender')}</label>
				<select id="reloq-gender" class="input" value={s.gender} onchange={(e) => set('gender', num(e))}>
					<option value={0}>{t('settings.reloqMale')}</option>
					<option value={1}>{t('settings.reloqFemale')}</option>
				</select>
			</div>
			{#each voiceSliders as f (f.key)}{@render slider(f)}{/each}
			<div>
				<label for="reloq-pitchHz" class={label}>{t('settings.reloqPitchHz')}</label>
				<input
					id="reloq-pitchHz"
					type="number"
					min="0"
					max="1000"
					class="input w-32"
					value={s.pitchHz}
					onchange={(e) => set('pitchHz', num(e))}
					aria-describedby="reloq-pitchHz-desc"
				/>
				<p id="reloq-pitchHz-desc" class={desc}>{t('settings.reloqPitchHzDesc')}</p>
			</div>
		{/if}
		{@render slider({ key: 'volume', label: 'settings.reloqVolume', min: 0, max: 100 })}
	</fieldset>

	<fieldset class="space-y-3">
		<legend class={legend}>{t('settings.reloqSpeedGroup')}</legend>
		<div>
			<label for="reloq-wpm" class={label}>{t('settings.reloqWpm')}</label>
			<input
				id="reloq-wpm"
				type="number"
				min="0"
				max="1000"
				class="input w-32"
				value={s.wpm}
				onchange={(e) => set('wpm', num(e))}
				aria-describedby="reloq-wpm-desc"
			/>
			<p id="reloq-wpm-desc" class={desc}>{t('settings.reloqWpmDesc')}</p>
		</div>
		<div>
			<label for="reloq-pauseMode" class={label}>{t('settings.reloqPauseMode')}</label>
			<select id="reloq-pauseMode" class="input" value={s.pauseMode} onchange={(e) => set('pauseMode', num(e))}>
				<option value={0}>{t('settings.reloqPauseNever')}</option>
				<option value={1}>{t('settings.reloqPauseEnd')}</option>
				<option value={2}>{t('settings.reloqPauseAlways')}</option>
			</select>
		</div>
		<div>
			<label for="reloq-acousticClock" class={label}>{t('settings.reloqAcousticClock')}</label>
			<select
				id="reloq-acousticClock"
				class="input"
				value={s.acousticClock}
				onchange={(e) => set('acousticClock', num(e))}
			>
				<option value={2}>{t('settings.reloqClockAuto')}</option>
				<option value={0}>{t('settings.reloqClock1')}</option>
				<option value={1}>{t('settings.reloqClock5')}</option>
			</select>
		</div>
	</fieldset>

	<fieldset class="space-y-3">
		<legend class={legend}>{t('settings.reloqSoundGroup')}</legend>
		<div>
			<label for="reloq-sampleRate" class={label}>{t('settings.reloqSampleRate')}</label>
			<select
				id="reloq-sampleRate"
				class="input"
				value={s.sampleRate}
				onchange={(e) => set('sampleRate', num(e))}
				aria-describedby="reloq-sampleRate-desc"
			>
				{#each RELOQ_SAMPLE_RATES as hz (hz)}
					<option value={hz}>{(hz / 1000).toLocaleString()} kHz</option>
				{/each}
			</select>
			<p id="reloq-sampleRate-desc" class={desc}>{t('settings.reloqSampleRateDesc')}</p>
		</div>
		{@render toggle({ key: 'mellow', label: 'settings.reloqMellow', desc: 'settings.reloqMellowDesc' })}
	</fieldset>

	<fieldset class="space-y-3">
		<legend class={legend}>{t('settings.reloqEqGroup')}</legend>
		{#each eqSliders as f (f.key)}{@render slider(f)}{/each}
		{#each s.eqFilters as filter, i (i)}
			<fieldset class="border border-gray-200 dark:border-gray-700 rounded p-3 space-y-2">
				<legend class="text-sm text-gray-700 dark:text-gray-300 px-1">
					{t('settings.reloqEqFilter', { n: i + 1 })}
				</legend>
				<div class="flex items-center gap-3">
					<input
						id={`reloq-filter-${i}-on`}
						type="checkbox"
						class="h-4 w-4"
						checked={filter.enabled}
						onchange={(e) => setFilter(i, { enabled: checked(e) })}
					/>
					<label for={`reloq-filter-${i}-on`} class="text-gray-700 dark:text-gray-300">
						{t('settings.reloqEqFilterEnabled', { n: i + 1 })}
					</label>
				</div>
				{#if filter.enabled}
					<div>
						<label for={`reloq-filter-${i}-freq`} class={label}>{t('settings.reloqEqFrequency')}</label>
						<input
							id={`reloq-filter-${i}-freq`}
							type="number"
							min="1"
							max="24000"
							class="input w-32"
							value={filter.frequency}
							onchange={(e) => setFilter(i, { frequency: num(e) })}
						/>
					</div>
					<div>
						<label for={`reloq-filter-${i}-gain`} class={label}>{t('settings.reloqEqGain')}: {filter.gain}</label>
						<input
							id={`reloq-filter-${i}-gain`}
							type="range"
							min="-12"
							max="12"
							value={filter.gain}
							onchange={(e) => setFilter(i, { gain: num(e) })}
							aria-valuetext={`${filter.gain} dB`}
							class="w-full"
						/>
					</div>
					<div>
						<label for={`reloq-filter-${i}-width`} class={label}>{t('settings.reloqEqWidth')}: {filter.width}</label>
						<input
							id={`reloq-filter-${i}-width`}
							type="range"
							min="10"
							max="400"
							step="5"
							value={filter.width}
							onchange={(e) => setFilter(i, { width: num(e) })}
							aria-valuetext={`${filter.width}%`}
							class="w-full"
						/>
					</div>
				{/if}
			</fieldset>
		{/each}
	</fieldset>

	<fieldset class="space-y-3">
		<legend class={legend}>{t('settings.reloqIntonationGroup')}</legend>
		{#each intonationToggles as f (f.key)}{@render toggle(f)}{/each}
		{@render slider({ key: 'pitchDeclination', label: 'settings.reloqPitchDeclination', min: 0, max: 100 })}
		<p class={desc}>{t('settings.reloqPitchDeclinationDesc')}</p>
		{@render slider({ key: 'pitchGlideMs', label: 'settings.reloqPitchGlide', min: 0, max: 500, step: 10 })}
		<p class={desc}>{t('settings.reloqPitchGlideDesc')}</p>
	</fieldset>

	<fieldset class="space-y-3">
		<legend class={legend}>{t('settings.reloqTextGroup')}</legend>
		<div>
			<label for="reloq-dictionaries" class={label}>{t('settings.reloqDictionaries')}</label>
			<select
				id="reloq-dictionaries"
				class="input"
				value={s.dictionaries}
				onchange={(e) => set('dictionaries', (e.target as HTMLSelectElement).value as ReloqSettings['dictionaries'])}
				aria-describedby="reloq-dictionaries-desc"
			>
				{#each RELOQ_DICTIONARY_CHOICES as d (d)}
					<option value={d}>{t(dictLabels[d])}</option>
				{/each}
			</select>
			<p id="reloq-dictionaries-desc" class={desc}>{t('settings.reloqDictionariesDesc')}</p>
		</div>
		{#each textToggles as f (f.key)}{@render toggle(f)}{/each}
	</fieldset>

	<fieldset class="space-y-3">
		<legend class={legend}>{t('settings.reloqGermanGroup')}</legend>
		{#each germanSliders as f (f.key)}{@render slider(f)}{/each}
	</fieldset>

	<div>
		<button type="button" class="btn-secondary" onclick={reset}>{t('settings.reloqReset')}</button>
		<p class="sr-only" role="status" aria-live="polite">{announcement}</p>
	</div>
</div>
