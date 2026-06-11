//
//  SamiSettingsIntents.swift
//  Sami
//
//  Get/Set intents over a curated list of Sami's global optimization
//  settings. Sensitive values (e.g. the security-scoped backup folder
//  bookmark) are intentionally NOT exposed and must never be added.
//

import AppIntents
import Foundation

enum SamiSettingOption: String, AppEnum {
    case imageQuality
    case videoQuality
    case autoVideoQuality
    case videoCodec
    case maxVideoResolution
    case maxFrameRate
    case timeWindow
    case resourceUsageLevel
    case createBackup

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Sami Setting")
    static let caseDisplayRepresentations: [SamiSettingOption: DisplayRepresentation] = [
        .imageQuality: "Image Quality (%)",
        .videoQuality: "Video Quality (%)",
        .autoVideoQuality: "Auto Video Quality",
        .videoCodec: "Video Codec",
        .maxVideoResolution: "Max Video Resolution",
        .maxFrameRate: "Max Frame Rate",
        .timeWindow: "Time Window",
        .resourceUsageLevel: "Resource Usage",
        .createBackup: "Create Backup",
    ]
}

struct GetSamiSettingIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Setting"
    static let description = IntentDescription(
        "Reads one of Sami's optimization settings.",
        categoryName: "Settings",
        resultValueName: "Setting Value"
    )

    @Parameter(title: "Setting")
    var setting: SamiSettingOption

    static var parameterSummary: some ParameterSummary {
        Summary("Get \(\.$setting)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let settings = SamiIntentServices.loadSettings()
        let value: String
        switch setting {
        case .imageQuality: value = String(Int((settings.imageQuality * 100).rounded()))
        case .videoQuality: value = String(Int((settings.videoQuality * 100).rounded()))
        case .autoVideoQuality: value = settings.autoVideoQuality ? "on" : "off"
        case .videoCodec: value = settings.videoCodec.rawValue
        case .maxVideoResolution: value = settings.maxVideoResolution.rawValue
        case .maxFrameRate: value = settings.maxFrameRate.rawValue
        case .timeWindow: value = settings.timeWindow.rawValue
        case .resourceUsageLevel: value = settings.resourceUsageLevel.rawValue
        case .createBackup: value = settings.createBackup ? "on" : "off"
        }
        return .result(value: value)
    }
}

struct SetSamiSettingIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Setting"
    static let description = IntentDescription(
        "Changes one of Sami's optimization settings.",
        categoryName: "Settings"
    )

    @Parameter(title: "Setting")
    var setting: SamiSettingOption

    @Parameter(title: "Value", description: "Percentages: 30–100. Toggles: on/off. Codecs/resolutions/etc.: the option's name (e.g. \"H.265 / HEVC\", \"1080p\", \"1 Month\").")
    var value: String

    static var parameterSummary: some ParameterSummary {
        Summary("Set \(\.$setting) to \(\.$value)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var settings = SamiIntentServices.loadSettings()
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)

        switch setting {
        case .imageQuality:
            guard let pct = Int(trimmed), (50...100).contains(pct) else {
                throw SamiIntentError.invalidValue(value, hint: "Use a number from 50 to 100.")
            }
            settings.imageQuality = Double(pct) / 100.0
        case .videoQuality:
            guard let pct = Int(trimmed), (30...100).contains(pct) else {
                throw SamiIntentError.invalidValue(value, hint: "Use a number from 30 to 100.")
            }
            settings.videoQuality = Double(pct) / 100.0
        case .autoVideoQuality:
            guard let flag = Self.parseBool(trimmed) else {
                throw SamiIntentError.invalidValue(value, hint: "Use on/off, true/false, or yes/no.")
            }
            settings.autoVideoQuality = flag
        case .videoCodec:
            guard let parsed = Self.parseEnum(VideoCodec.self, trimmed) else {
                throw SamiIntentError.invalidValue(value, hint: "Use one of: \(Self.options(VideoCodec.self)).")
            }
            settings.videoCodec = parsed
        case .maxVideoResolution:
            guard let parsed = Self.parseEnum(VideoResolution.self, trimmed) else {
                throw SamiIntentError.invalidValue(value, hint: "Use one of: \(Self.options(VideoResolution.self)).")
            }
            settings.maxVideoResolution = parsed
        case .maxFrameRate:
            guard let parsed = Self.parseEnum(MaxFrameRate.self, trimmed) else {
                throw SamiIntentError.invalidValue(value, hint: "Use one of: \(Self.options(MaxFrameRate.self)).")
            }
            settings.maxFrameRate = parsed
        case .timeWindow:
            guard let parsed = Self.parseEnum(TimeWindow.self, trimmed) else {
                throw SamiIntentError.invalidValue(value, hint: "Use one of: \(Self.options(TimeWindow.self)).")
            }
            settings.timeWindow = parsed
        case .resourceUsageLevel:
            guard let parsed = Self.parseEnum(ResourceUsageLevel.self, trimmed) else {
                throw SamiIntentError.invalidValue(value, hint: "Use one of: \(Self.options(ResourceUsageLevel.self)).")
            }
            settings.resourceUsageLevel = parsed
        case .createBackup:
            guard let flag = Self.parseBool(trimmed) else {
                throw SamiIntentError.invalidValue(value, hint: "Use on/off, true/false, or yes/no.")
            }
            settings.createBackup = flag
        }

        SamiIntentServices.saveSettings(settings)

        // Echo the value back the same way Get Setting reports it.
        let echo: String
        switch setting {
        case .imageQuality: echo = String(Int((settings.imageQuality * 100).rounded()))
        case .videoQuality: echo = String(Int((settings.videoQuality * 100).rounded()))
        case .autoVideoQuality: echo = settings.autoVideoQuality ? "on" : "off"
        case .videoCodec: echo = settings.videoCodec.rawValue
        case .maxVideoResolution: echo = settings.maxVideoResolution.rawValue
        case .maxFrameRate: echo = settings.maxFrameRate.rawValue
        case .timeWindow: echo = settings.timeWindow.rawValue
        case .resourceUsageLevel: echo = settings.resourceUsageLevel.rawValue
        case .createBackup: echo = settings.createBackup ? "on" : "off"
        }
        return .result(value: echo)
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "on", "true", "yes", "1": return true
        case "off", "false", "no", "0": return false
        default: return nil
        }
    }

    private static func parseEnum<T: RawRepresentable & CaseIterable>(_ type: T.Type, _ raw: String) -> T? where T.RawValue == String {
        if let exact = T(rawValue: raw) { return exact }
        return T.allCases.first { $0.rawValue.lowercased() == raw.lowercased() }
    }

    private static func options<T: RawRepresentable & CaseIterable>(_ type: T.Type) -> String where T.RawValue == String {
        T.allCases.map(\.rawValue).joined(separator: ", ")
    }
}
