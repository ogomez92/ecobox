import Foundation
import AVFoundation
#if canImport(AVFAudio)
import AVFAudio
#endif

public struct EQBandSetting: Codable, Sendable, Identifiable {
    public enum BandType: String, Codable, Sendable { case lowShelf, highShelf, parametric, highPass }
    public var id: UUID = UUID()
    public var type: BandType
    public var frequency: Float
    public var bandwidth: Float // in octaves (for parametric); Q handled by AVAudioUnitEQ via bandwidth
    public var gain: Float // dB for shelf/parametric
    public var bypass: Bool
}

public struct EffectsSettings: Codable, Sendable {
    enum CodingKeys: String, CodingKey {
        case eqEnabled, eqBands, lastPreset, compressorEnabled, compressorThreshold, compressorHeadRoom, compressorAttack, compressorRelease, compressorRatio, lowCutEnabled, lowCutFrequency, reverbEnabled, reverbWetDryMix, reverbPreset
    }

    public init(
        eqEnabled: Bool,
        eqBands: [EQBandSetting],
        lastPreset: EffectsPreset?,
        compressorEnabled: Bool,
        compressorThreshold: Float,
        compressorHeadRoom: Float,
        compressorAttack: Float,
        compressorRelease: Float,
        compressorRatio: Float,
        lowCutEnabled: Bool,
        lowCutFrequency: Float,
        reverbEnabled: Bool,
        reverbWetDryMix: Float,
        reverbPreset: AVAudioUnitReverbPreset.RawValue
    ) {
        self.eqEnabled = eqEnabled
        self.eqBands = eqBands
        self.lastPreset = lastPreset
        self.compressorEnabled = compressorEnabled
        self.compressorThreshold = compressorThreshold
        self.compressorHeadRoom = compressorHeadRoom
        self.compressorAttack = compressorAttack
        self.compressorRelease = compressorRelease
        self.compressorRatio = compressorRatio
        self.lowCutEnabled = lowCutEnabled
        self.lowCutFrequency = lowCutFrequency
        self.reverbEnabled = reverbEnabled
        self.reverbWetDryMix = reverbWetDryMix
        self.reverbPreset = reverbPreset
    }

    public init(from decoder: Decoder) throws {
        let def = EffectsSettings.default()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.eqEnabled = try c.decodeIfPresent(Bool.self, forKey: .eqEnabled) ?? def.eqEnabled
        self.eqBands = try c.decodeIfPresent([EQBandSetting].self, forKey: .eqBands) ?? def.eqBands
        self.lastPreset = try c.decodeIfPresent(EffectsPreset.self, forKey: .lastPreset) ?? def.lastPreset
        self.compressorEnabled = try c.decodeIfPresent(Bool.self, forKey: .compressorEnabled) ?? def.compressorEnabled
        self.compressorThreshold = try c.decodeIfPresent(Float.self, forKey: .compressorThreshold) ?? def.compressorThreshold
        self.compressorHeadRoom = try c.decodeIfPresent(Float.self, forKey: .compressorHeadRoom) ?? def.compressorHeadRoom
        self.compressorAttack = try c.decodeIfPresent(Float.self, forKey: .compressorAttack) ?? def.compressorAttack
        self.compressorRelease = try c.decodeIfPresent(Float.self, forKey: .compressorRelease) ?? def.compressorRelease
        self.compressorRatio = try c.decodeIfPresent(Float.self, forKey: .compressorRatio) ?? def.compressorRatio
        self.lowCutEnabled = try c.decodeIfPresent(Bool.self, forKey: .lowCutEnabled) ?? def.lowCutEnabled
        self.lowCutFrequency = try c.decodeIfPresent(Float.self, forKey: .lowCutFrequency) ?? def.lowCutFrequency
        self.reverbEnabled = try c.decodeIfPresent(Bool.self, forKey: .reverbEnabled) ?? def.reverbEnabled
        self.reverbWetDryMix = try c.decodeIfPresent(Float.self, forKey: .reverbWetDryMix) ?? def.reverbWetDryMix
        self.reverbPreset = try c.decodeIfPresent(AVAudioUnitReverbPreset.RawValue.self, forKey: .reverbPreset) ?? def.reverbPreset
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(eqEnabled, forKey: .eqEnabled)
        try c.encode(eqBands, forKey: .eqBands)
        try c.encodeIfPresent(lastPreset, forKey: .lastPreset)
        try c.encode(compressorEnabled, forKey: .compressorEnabled)
        try c.encode(compressorThreshold, forKey: .compressorThreshold)
        try c.encode(compressorHeadRoom, forKey: .compressorHeadRoom)
        try c.encode(compressorAttack, forKey: .compressorAttack)
        try c.encode(compressorRelease, forKey: .compressorRelease)
        try c.encode(compressorRatio, forKey: .compressorRatio)
        try c.encode(lowCutEnabled, forKey: .lowCutEnabled)
        try c.encode(lowCutFrequency, forKey: .lowCutFrequency)
        try c.encode(reverbEnabled, forKey: .reverbEnabled)
        try c.encode(reverbWetDryMix, forKey: .reverbWetDryMix)
        try c.encode(reverbPreset, forKey: .reverbPreset)
    }
    public var eqEnabled: Bool
    public var eqBands: [EQBandSetting]
    public var lastPreset: EffectsPreset? // for UI selection persistence
    public var compressorEnabled: Bool
    public var compressorThreshold: Float // dB (-40..0)
    public var compressorHeadRoom: Float // dB (0..40) maps to makeup via dynamics processor
    public var compressorAttack: Float // seconds
    public var compressorRelease: Float // seconds
    public var compressorRatio: Float // 1..8
    public var lowCutEnabled: Bool
    public var lowCutFrequency: Float // Hz
    public var reverbEnabled: Bool
    public var reverbWetDryMix: Float // 0..100
    public var reverbPreset: AVAudioUnitReverbPreset.RawValue // store as rawValue

    public static func `default`() -> EffectsSettings {
        EffectsSettings(
            eqEnabled: true,
            eqBands: [
                // Low cut via high-pass band; enabled toggled by lowCutEnabled
                EQBandSetting(type: .highPass, frequency: 80, bandwidth: 0.5, gain: 0, bypass: true),
                EQBandSetting(type: .lowShelf, frequency: 100, bandwidth: 0.7, gain: 0, bypass: false),
                EQBandSetting(type: .parametric, frequency: 300, bandwidth: 1.0, gain: 0, bypass: false),
                EQBandSetting(type: .parametric, frequency: 1000, bandwidth: 1.0, gain: 0, bypass: false),
                EQBandSetting(type: .parametric, frequency: 3000, bandwidth: 1.0, gain: 0, bypass: false),
                EQBandSetting(type: .highShelf, frequency: 10000, bandwidth: 0.7, gain: 0, bypass: false)
            ],
            lastPreset: EffectsPreset.flat,
            compressorEnabled: false,
            compressorThreshold: -18,
            compressorHeadRoom: 6,
            compressorAttack: 0.01,
            compressorRelease: 0.1,
            compressorRatio: 3.0,
            lowCutEnabled: false,
            lowCutFrequency: 80,
            reverbEnabled: true,
            reverbWetDryMix: 25,
            reverbPreset: AVAudioUnitReverbPreset.smallRoom.rawValue
        )
    }
}

public enum EffectsPreset: String, CaseIterable, Sendable, Codable {
    case flat = "flat"
    case dialogBoost = "dialogBoost"
    case bassBoost = "bassBoost"
    case trebleBoost = "trebleBoost"

    public var localizedName: String {
        switch self {
        case .flat: return NSLocalizedString("Plano", comment: "EQ preset: flat")
        case .dialogBoost: return NSLocalizedString("Realzar diálogos", comment: "EQ preset: dialog boost")
        case .bassBoost: return NSLocalizedString("Aumentar graves", comment: "EQ preset: bass boost")
        case .trebleBoost: return NSLocalizedString("Aumentar agudos", comment: "EQ preset: treble boost")
        }
    }

    public func apply(to settings: inout EffectsSettings) {
        switch self {
        case .flat:
            for i in settings.eqBands.indices { settings.eqBands[i].gain = 0 }
        case .dialogBoost:
            // reduce lows, boost mids (1–3 kHz)
            for i in settings.eqBands.indices {
                let f = settings.eqBands[i].frequency
                if f < 200 { settings.eqBands[i].gain = -2 }
                else if f >= 800 && f <= 4000 { settings.eqBands[i].gain = 3 }
                else { settings.eqBands[i].gain = 0 }
            }
        case .bassBoost:
            for i in settings.eqBands.indices {
                let f = settings.eqBands[i].frequency
                settings.eqBands[i].gain = (f <= 150) ? 4 : (f <= 400 ? 2 : 0)
            }
        case .trebleBoost:
            for i in settings.eqBands.indices {
                let f = settings.eqBands[i].frequency
                settings.eqBands[i].gain = (f >= 6000) ? 4 : (f >= 3000 ? 2 : 0)
            }
        }
    }
}

public enum EffectsSettingsStore {
    private static let key = "effects.settings"
    public static let didChangeNotification = Notification.Name("EffectsSettings.didChange")

    public static func load() -> EffectsSettings {
        let df = UserDefaults.standard
        if let data = df.data(forKey: key) {
            let dec = JSONDecoder()
            if let decoded = try? dec.decode(EffectsSettings.self, from: data) {
                return decoded
            }
        }
        return .default()
    }

    public static func save(_ settings: EffectsSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }
}

// Optional capability for players that support runtime audio effects configuration
public protocol EffectsConfigurable: AnyObject {
    func applyEffects(_ settings: EffectsSettings)
}
