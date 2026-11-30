import SwiftUI
import AVFoundation

struct EffectsSettingsView: View {
    @AppStorage("effectsEnabled") private var effectsEnabled = false
    @State private var settings: EffectsSettings = EffectsSettingsStore.load()
    @State private var selectedPreset: EffectsPreset = .flat
    @State private var compressorAvailable: Bool = AudioEngine.isCompressorAvailable()
    @State private var showCompressorAlert = false
    @State private var showCompressorInfo = false
    @State private var showEQInfo = false
    @State private var showLowCutInfo = false
    @State private var showReverbInfo = false
    let onDone: () -> Void

    var body: some View {
        Form {
            Section(header: Text(NSLocalizedString("General", comment: "settings section header"))) {
                Toggle(NSLocalizedString("Efectos", comment: "effects master toggle"), isOn: $effectsEnabled)
                    .onChange(of: effectsEnabled) { _, _ in
                        // Switching effects on/off handled by player rebuild in playback view
                    }
            }

            Section(header:
                        HStack(spacing: 6) {
                            Text(NSLocalizedString("Ecualizador", comment: "equalizer section title"))
                            Button { showEQInfo = true } label: { Image(systemName: "info.circle") }
                                .buttonStyle(.plain)
                                .accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(NSLocalizedString("Ecualizador", comment: "equalizer section title")))
                        .accessibilityHint(Text(eqInfoText))
            ) {
                Toggle(NSLocalizedString("Activar EQ", comment: "enable EQ"), isOn: $settings.eqEnabled)
                    .onChange(of: settings.eqEnabled) { _, _ in save() }

                Picker(NSLocalizedString("Preajuste", comment: "preset"), selection: $selectedPreset) {
                    ForEach(EffectsPreset.allCases, id: \.self) { p in Text(p.localizedName).tag(p) }
                }
                .onChange(of: selectedPreset) { _, newValue in
                    var s = settings
                    newValue.apply(to: &s)
                    s.lastPreset = newValue
                    settings = s
                    save()
                }

                ForEach($settings.eqBands) { $band in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(label(for: band))
                                .font(.subheadline)
                            Text(String(format: "%.0f Hz", band.frequency))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { !band.bypass }, set: { band.bypass = !$0; save() }))
                            .labelsHidden()
                        Slider(value: Binding(get: { band.gain }, set: { band.gain = $0; save() }), in: -12...12, step: 1)
                            .frame(width: 160)
                    }
                }
            }

            Section(header:
                        HStack(spacing: 6) {
                            Text(NSLocalizedString("Filtro de corte bajo", comment: "low-cut section title"))
                            Button { showLowCutInfo = true } label: { Image(systemName: "info.circle") }
                                .buttonStyle(.plain)
                                .accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(NSLocalizedString("Filtro de corte bajo", comment: "low-cut section title")))
                        .accessibilityHint(Text(lowCutInfoText))
            ) {
                Toggle(NSLocalizedString("Activar corte bajo", comment: "enable low-cut"), isOn: $settings.lowCutEnabled)
                    .onChange(of: settings.lowCutEnabled) { _, _ in save() }
                HStack {
                    Text(NSLocalizedString("Frecuencia", comment: "frequency label"))
                    Slider(value: Binding(get: { settings.lowCutFrequency }, set: { settings.lowCutFrequency = $0; save() }), in: 40...200)
                    Text(String(format: "%.0f Hz", settings.lowCutFrequency)).foregroundStyle(.secondary)
                }
            }

            Section(header:
                        HStack(spacing: 6) {
                            Text(NSLocalizedString("Compresor", comment: "compressor section title"))
                            Button {
                                showCompressorInfo = true
                            } label: {
                                Image(systemName: "info.circle")
                            }
                            .buttonStyle(.plain)
                            .accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(NSLocalizedString("Compresor", comment: "compressor section title")))
                        .accessibilityHint(Text(compressorInfoText))
            ) {
                if !compressorAvailable {
                    Text(NSLocalizedString("El compresor no está disponible en este dispositivo.", comment: "compressor unavailable message"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text(NSLocalizedString("El compresor no está disponible en este dispositivo.", comment: "compressor unavailable message")))
                }
                Toggle(NSLocalizedString("Activar compresor", comment: "enable compressor"), isOn: $settings.compressorEnabled)
                    .onChange(of: settings.compressorEnabled) { _, _ in save() }
                    .disabled(!compressorAvailable)
                HStack {
                    Text(NSLocalizedString("Umbral", comment: "threshold label"))
                    Slider(value: Binding(get: { settings.compressorThreshold }, set: { settings.compressorThreshold = $0; save() }), in: -40...0)
                    Text(String(format: "%.0f dB", settings.compressorThreshold)).foregroundStyle(.secondary)
                }.disabled(!compressorAvailable)
                HStack {
                    Text(NSLocalizedString("Relación", comment: "ratio label"))
                    Slider(value: Binding(get: { settings.compressorRatio }, set: { settings.compressorRatio = $0; save() }), in: 1...8, step: 0.5)
                    Text(String(format: "%.1f:1", settings.compressorRatio)).foregroundStyle(.secondary)
                }.disabled(!compressorAvailable)
                HStack {
                    Text(NSLocalizedString("Ataque", comment: "attack label"))
                    Slider(value: Binding(get: { settings.compressorAttack }, set: { settings.compressorAttack = $0; save() }), in: 0.001...0.2)
                    Text(String(format: "%.0f ms", settings.compressorAttack * 1000)).foregroundStyle(.secondary)
                }.disabled(!compressorAvailable)
                HStack {
                    Text(NSLocalizedString("Relajación", comment: "release label"))
                    Slider(value: Binding(get: { settings.compressorRelease }, set: { settings.compressorRelease = $0; save() }), in: 0.01...0.5)
                    Text(String(format: "%.0f ms", settings.compressorRelease * 1000)).foregroundStyle(.secondary)
                }.disabled(!compressorAvailable)
            }

            Section(header:
                        HStack(spacing: 6) {
                            Text(NSLocalizedString("Reverberación", comment: "reverb section title"))
                            Button { showReverbInfo = true } label: { Image(systemName: "info.circle") }
                                .buttonStyle(.plain)
                                .accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(NSLocalizedString("Reverberación", comment: "reverb section title")))
                        .accessibilityHint(Text(reverbInfoText))
            ) {
                Toggle(NSLocalizedString("Activar reverb", comment: "enable reverb"), isOn: $settings.reverbEnabled)
                    .onChange(of: settings.reverbEnabled) { _, _ in save() }
                // Subtle presets suitable for listening
                Picker(NSLocalizedString("Preajuste", comment: "preset"), selection: Binding(
                    get: { AVAudioUnitReverbPreset(rawValue: settings.reverbPreset) ?? .smallRoom },
                    set: { preset in settings.reverbPreset = preset.rawValue; save() }
                )) {
                    ForEach(reverbPresets, id: \.self) { p in
                        Text(label(for: p)).tag(p)
                    }
                }
                HStack {
                    Text(NSLocalizedString("Mezcla", comment: "mix label"))
                    Slider(value: Binding(get: { settings.reverbWetDryMix }, set: { settings.reverbWetDryMix = $0; save() }), in: 0...100)
                    Text(String(format: "%.0f%%", settings.reverbWetDryMix)).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(NSLocalizedString("Efectos", comment: "effects navigation title"))
        .tutorialTip(.effects)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button(NSLocalizedString("Restablecer", comment: "reset effects")) { reset() } }
            ToolbarItem(placement: .topBarTrailing) { Button(NSLocalizedString("Hecho", comment: "done")) { onDone() } }
        }
        .onAppear {
            selectedPreset = settings.lastPreset ?? .flat
            compressorAvailable = AudioEngine.isCompressorAvailable()
        }
        .onReceive(NotificationCenter.default.publisher(for: AudioEngine.compressorUnavailableNotification)) { _ in
            compressorAvailable = false
            showCompressorAlert = true
        }
        .alert(NSLocalizedString("Compresor no disponible", comment: "compressor unavailable title"), isPresented: $showCompressorAlert) {
            Button(NSLocalizedString("Aceptar", comment: "ok"), role: .cancel) { showCompressorAlert = false }
        } message: {
            Text(NSLocalizedString("Este dispositivo o versión del sistema no incluye el módulo de compresión.", comment: "compressor unavailable message detail"))
        }
        .sheet(isPresented: $showCompressorInfo) {
            NavigationView {
                ScrollView { Text(compressorInfoText).padding() }
                    .navigationTitle(NSLocalizedString("Compresor", comment: "compressor title"))
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(NSLocalizedString("Hecho", comment: "done")) { showCompressorInfo = false } } }
            }
        }
        .sheet(isPresented: $showEQInfo) {
            NavigationView {
                ScrollView { Text(eqInfoText).padding() }
                    .navigationTitle(NSLocalizedString("Ecualizador", comment: "equalizer title"))
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(NSLocalizedString("Hecho", comment: "done")) { showEQInfo = false } } }
            }
        }
        .sheet(isPresented: $showLowCutInfo) {
            NavigationView {
                ScrollView { Text(lowCutInfoText).padding() }
                    .navigationTitle(NSLocalizedString("Corte bajo", comment: "low-cut title"))
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(NSLocalizedString("Hecho", comment: "done")) { showLowCutInfo = false } } }
            }
        }
        .sheet(isPresented: $showReverbInfo) {
            NavigationView {
                ScrollView { Text(reverbInfoText).padding() }
                    .navigationTitle(NSLocalizedString("Reverberación", comment: "reverb title"))
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(NSLocalizedString("Hecho", comment: "done")) { showReverbInfo = false } } }
            }
        }
    }

    private var compressorInfoText: String {
        NSLocalizedString("El compresor reduce el rango dinámico: baja el volumen de los pasajes más fuertes para que todo suene más uniforme. Umbral: nivel (dB) a partir del cual empieza a comprimir. Headroom: margen por encima del umbral antes de aplicar una compresión intensa (más alto preserva transitorios). Ataque: qué tan rápido actúa (más corto = reacción más rápida). Relajación: cuánto tarda en dejar de comprimir. Recomendado: Umbral −18 dB, Headroom 6 dB, Ataque 10 ms, Relajación 100 ms.", comment: "Compressor info text")
    }

    private var eqInfoText: String {
        NSLocalizedString("El ecualizador ajusta el balance de frecuencias. Usa estantes bajos/altos para reforzar graves o agudos y bandas paramétricas para modelar zonas específicas (p. ej., 1–3 kHz para voces). Ajusta ‘Ganancia’ en dB: positivo aumenta, negativo reduce. Mantén cambios sutiles (±2–4 dB) para resultados naturales.", comment: "EQ info text")
    }

    private var lowCutInfoText: String {
        NSLocalizedString("El corte bajo (pasa-altos) elimina ruidos y retumbes por debajo de una frecuencia. Recomendado entre 60–100 Hz para voz/habla. Actívalo si notas ruido de fondo grave o vibraciones.", comment: "Low cut info text")
    }

    private var reverbInfoText: String {
        NSLocalizedString("La reverberación añade sensación de espacio sin distraer. Usa preajustes sutiles (Sala pequeña, Sala mediana, Placa) y mantén la mezcla entre 10–30% para escucha agradable. Evita valores altos en voz/podcast.", comment: "Reverb info text")
    }

    // MARK: - Reverb presets (subtle)
    private var reverbPresets: [AVAudioUnitReverbPreset] {
        [.smallRoom, .mediumRoom, .largeRoom, .plate, .mediumHall]
    }

    private func label(for preset: AVAudioUnitReverbPreset) -> String {
        switch preset {
        case .smallRoom: return NSLocalizedString("Sala pequeña", comment: "reverb preset")
        case .mediumRoom: return NSLocalizedString("Sala mediana", comment: "reverb preset")
        case .largeRoom: return NSLocalizedString("Sala grande", comment: "reverb preset")
        case .plate: return NSLocalizedString("Placa", comment: "reverb preset")
        case .mediumHall: return NSLocalizedString("Auditorio mediano", comment: "reverb preset")
        default: return NSLocalizedString("Personalizado", comment: "reverb preset")
        }
    }

    private func save() {
        EffectsSettingsStore.save(settings)
    }

    private func reset() {
        settings = .default()
        selectedPreset = settings.lastPreset ?? .flat
        save()
    }

    private func label(for band: EQBandSetting) -> String {
        switch band.type {
        case .lowShelf: return NSLocalizedString("Baja (estante)", comment: "low shelf label")
        case .highShelf: return NSLocalizedString("Alta (estante)", comment: "high shelf label")
        case .parametric: return NSLocalizedString("Paramétrica", comment: "parametric band label")
        case .highPass: return NSLocalizedString("Corte alto", comment: "high-pass label")
        }
    }
}
