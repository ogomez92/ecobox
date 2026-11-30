package com.oriolgomez.ecobox.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.effects.BandType
import com.oriolgomez.ecobox.effects.EffectsPreset
import com.oriolgomez.ecobox.effects.EffectsSettings
import com.oriolgomez.ecobox.effects.ReverbPresets

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EffectsScreen(nav: NavHostController) {
    val store = ServiceLocator.effectsStore
    var settings by remember { mutableStateOf(store.load()) }
    var effectsEnabled by remember { mutableStateOf(ServiceLocator.prefs.effectsEnabled) }
    var version by remember { mutableStateOf(0) }

    fun persist() {
        store.save(settings)
        ServiceLocator.playbackEngine.effects.apply(settings, effectsEnabled)
        version++
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.effects)) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.Default.ArrowBack, stringResource(R.string.close))
                    }
                },
                actions = {
                    TextButton(onClick = {
                        settings = EffectsSettings()
                        persist()
                    }) { Text(stringResource(R.string.reset)) }
                }
            )
        }
    ) { pad ->
        Column(Modifier.padding(pad).verticalScroll(rememberScrollState()).padding(16.dp)) {
            key(version) {
                SectionHeader(stringResource(R.string.general))
                SwitchRow(stringResource(R.string.use_audio_effects), effectsEnabled) {
                    effectsEnabled = it
                    ServiceLocator.prefs.effectsEnabled = it
                    ServiceLocator.playbackEngine.effects.apply(settings, it)
                }

                SectionHeader(stringResource(R.string.equalizer), stringResource(R.string.eq_info))
                SwitchRow(stringResource(R.string.enable_eq), settings.eqEnabled) {
                    settings.eqEnabled = it; persist()
                }
                Text(stringResource(R.string.preset), style = MaterialTheme.typography.bodyMedium)
                Row {
                    EffectsPreset.entries.forEach { p ->
                        FilterChip(
                            selected = settings.lastPreset == p.key,
                            onClick = {
                                p.apply(settings.eqBands)
                                settings.lastPreset = p.key
                                persist()
                            },
                            label = {
                                Text(stringResource(when (p) {
                                    EffectsPreset.flat -> R.string.preset_flat
                                    EffectsPreset.dialogBoost -> R.string.preset_dialog
                                    EffectsPreset.bassBoost -> R.string.preset_bass
                                    EffectsPreset.trebleBoost -> R.string.preset_treble
                                }))
                            },
                            modifier = Modifier.padding(end = 4.dp)
                        )
                    }
                }
                settings.eqBands.forEachIndexed { i, band ->
                    Column(Modifier.padding(vertical = 4.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("${bandLabel(band.type)} ${band.frequency.toInt()} Hz",
                                Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                            Switch(checked = !band.bypass, onCheckedChange = {
                                settings.eqBands[i].bypass = !it; persist()
                            })
                        }
                        Slider(
                            value = band.gain,
                            onValueChange = { settings.eqBands[i].gain = it },
                            onValueChangeFinished = { persist() },
                            valueRange = -12f..12f, steps = 23
                        )
                    }
                }

                SectionHeader(stringResource(R.string.low_cut_filter), stringResource(R.string.low_cut_info))
                SwitchRow(stringResource(R.string.enable_low_cut), settings.lowCutEnabled) {
                    settings.lowCutEnabled = it; persist()
                }
                LabeledSlider(stringResource(R.string.frequency),
                    settings.lowCutFrequency, 40f..200f,
                    { settings.lowCutFrequency = it }, { persist() },
                    "${settings.lowCutFrequency.toInt()} Hz")

                SectionHeader(stringResource(R.string.compressor), stringResource(R.string.compressor_info))
                // Disable the compressor controls when the platform effect is unavailable,
                // like iOS (.disabled), instead of leaving dead interactive controls.
                val compAvailable = ServiceLocator.playbackEngine.effects.isCompressorAvailable()
                if (!compAvailable)
                    Caption(stringResource(R.string.compressor_unavailable_note))
                SwitchRow(stringResource(R.string.enable_compressor), settings.compressorEnabled,
                    enabled = compAvailable) {
                    settings.compressorEnabled = it; persist()
                }
                LabeledSlider(stringResource(R.string.threshold),
                    settings.compressorThreshold, -40f..0f,
                    { settings.compressorThreshold = it }, { persist() },
                    "${settings.compressorThreshold.toInt()} dB", enabled = compAvailable)
                LabeledSlider(stringResource(R.string.ratio),
                    settings.compressorRatio, 1f..8f,
                    { settings.compressorRatio = it }, { persist() },
                    String.format("%.1f:1", settings.compressorRatio),
                    enabled = compAvailable, steps = 13) // 1..8 by 0.5, matching iOS step:0.5
                LabeledSlider(stringResource(R.string.attack),
                    settings.compressorAttack, 0.001f..0.2f,
                    { settings.compressorAttack = it }, { persist() },
                    "${(settings.compressorAttack * 1000).toInt()} ms", enabled = compAvailable)
                LabeledSlider(stringResource(R.string.release),
                    settings.compressorRelease, 0.01f..0.5f,
                    { settings.compressorRelease = it }, { persist() },
                    "${(settings.compressorRelease * 1000).toInt()} ms", enabled = compAvailable)

                SectionHeader(stringResource(R.string.reverb), stringResource(R.string.reverb_info))
                SwitchRow(stringResource(R.string.enable_reverb), settings.reverbEnabled) {
                    settings.reverbEnabled = it; persist()
                }
                Row {
                    ReverbPresets.options.forEach { rp ->
                        FilterChip(
                            selected = settings.reverbPreset == rp,
                            onClick = { settings.reverbPreset = rp; persist() },
                            label = { Text(stringResource(reverbLabel(rp))) },
                            modifier = Modifier.padding(end = 4.dp)
                        )
                    }
                }
                LabeledSlider(stringResource(R.string.mix),
                    settings.reverbWetDryMix, 0f..100f,
                    { settings.reverbWetDryMix = it }, { persist() },
                    "${settings.reverbWetDryMix.toInt()}%")
            }
        }
    }
    com.oriolgomez.ecobox.ui.TutorialTipHost(com.oriolgomez.ecobox.ui.TutorialTip.EFFECTS)
}

@Composable
private fun LabeledSlider(
    label: String, value: Float, range: ClosedFloatingPointRange<Float>,
    onValue: (Float) -> Unit, onFinished: () -> Unit, display: String,
    enabled: Boolean = true, steps: Int = 0
) {
    var v by remember(label) { mutableStateOf(value) }
    Column(Modifier.padding(vertical = 4.dp)) {
        Row(horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
            Text(label, style = MaterialTheme.typography.bodyMedium)
            Text(display, style = MaterialTheme.typography.bodySmall)
        }
        Slider(value = v, onValueChange = { v = it; onValue(it) },
            onValueChangeFinished = onFinished, valueRange = range,
            enabled = enabled, steps = steps)
    }
}

@Composable
private fun bandLabel(type: BandType): String = stringResource(when (type) {
    BandType.lowShelf -> R.string.eq_band_low_shelf
    BandType.highShelf -> R.string.eq_band_high_shelf
    BandType.parametric -> R.string.eq_band_parametric
    BandType.highPass -> R.string.eq_band_high_pass
})

private fun reverbLabel(rp: Int): Int = when (rp) {
    ReverbPresets.SMALL_ROOM -> R.string.reverb_small_room
    ReverbPresets.MEDIUM_ROOM -> R.string.reverb_medium_room
    ReverbPresets.LARGE_ROOM -> R.string.reverb_large_room
    ReverbPresets.PLATE -> R.string.reverb_plate
    ReverbPresets.MEDIUM_HALL -> R.string.reverb_medium_hall
    else -> R.string.reverb_small_room
}
