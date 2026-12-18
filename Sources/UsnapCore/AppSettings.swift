import AppKit
import Foundation

public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let saveDirectory = "usnap.saveDirectory"
        static let defaultFormat = "usnap.defaultFormat"
        static let defaultColor = "usnap.defaultColor"
        static let defaultSize = "usnap.defaultSize"
        static let copyOnSave = "usnap.copyOnSave"
        static let playCaptureSound = "usnap.playCaptureSound"
        static let blurStyle = "usnap.blurStyle"
    }

    @Published public var saveDirectoryPath: String {
        didSet { defaults.set(saveDirectoryPath, forKey: Keys.saveDirectory) }
    }

    @Published public var defaultFormat: ExportFormat {
        didSet { defaults.set(defaultFormat.rawValue, forKey: Keys.defaultFormat) }
    }

    @Published public var defaultColor: ColorRGBA {
        didSet {
            if let data = try? JSONEncoder().encode(defaultColor) {
                defaults.set(data, forKey: Keys.defaultColor)
            }
        }
    }

    @Published public var defaultSize: CGFloat {
        didSet { defaults.set(Double(defaultSize), forKey: Keys.defaultSize) }
    }

    @Published public var copyOnSave: Bool {
        didSet { defaults.set(copyOnSave, forKey: Keys.copyOnSave) }
    }

    @Published public var playCaptureSound: Bool {
        didSet { defaults.set(playCaptureSound, forKey: Keys.playCaptureSound) }
    }

    @Published public var blurStyle: BlurStyle {
        didSet { defaults.set(blurStyle.rawValue, forKey: Keys.blurStyle) }
    }

    private init() {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Desktop")
        self.saveDirectoryPath = defaults.string(forKey: Keys.saveDirectory) ?? desktop

        if let rawFmt = defaults.string(forKey: Keys.defaultFormat),
           let fmt = ExportFormat(rawValue: rawFmt) {
            self.defaultFormat = fmt
        } else {
            self.defaultFormat = .png
        }

        if let colorData = defaults.data(forKey: Keys.defaultColor),
           let decoded = try? JSONDecoder().decode(ColorRGBA.self, from: colorData) {
            self.defaultColor = decoded
        } else {
            self.defaultColor = .monosnapRed
        }

        let storedSize = defaults.double(forKey: Keys.defaultSize)
        self.defaultSize = storedSize > 0 ? CGFloat(storedSize) : 4.2

        self.copyOnSave = defaults.object(forKey: Keys.copyOnSave) as? Bool ?? false
        self.playCaptureSound = defaults.object(forKey: Keys.playCaptureSound) as? Bool ?? true

        if let rawBlur = defaults.string(forKey: Keys.blurStyle),
           let style = BlurStyle(rawValue: rawBlur) {
            self.blurStyle = style
        } else {
            self.blurStyle = .pixelate
        }
    }

    public var saveDirectoryURL: URL {
        URL(fileURLWithPath: saveDirectoryPath, isDirectory: true)
    }

    public static func defaultFileName(appName: String? = nil, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let stamp = formatter.string(from: date)
        if let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let sanitized = appName
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            return "usnap \(sanitized) \(stamp)"
        }
        return "usnap \(stamp)"
    }
}
