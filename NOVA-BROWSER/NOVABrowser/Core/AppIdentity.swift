import Foundation

enum AppIdentity {
    static var displayName: String {
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "Brisavio"
    }

    static var marketingVersion: String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return version
        }
        return "1.4.0"
    }

    static var buildNumber: String {
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           !build.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return build
        }
        return "14"
    }

    static var formattedVersion: String {
        "\(marketingVersion) (\(buildNumber))"
    }

    static var userAgentProductToken: String {
        "Brisavio/\(marketingVersion) (iPadOS; build \(buildNumber))"
    }

    static var filesFolderDisplayPath: String {
        "Archivos > En mi iPad > \(displayName) > Descargas"
    }

    static var diagnosticsBannerTitle: String {
        "\(displayName.uppercased()) — REGISTRO DE ACTIVIDAD Y DIAGNÓSTICO (log.txt)"
    }

    static var crashHeaderTitle: String {
        "=== REGISTRO DE FALLOS \(displayName.uppercased()) ==="
    }
}
