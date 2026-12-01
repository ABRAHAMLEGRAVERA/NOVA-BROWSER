import Foundation
import MetricKit
import os.proc

struct NovaBreadcrumbEvent: Codable, Equatable {
    let timestamp: Date
    let action: String
    let urlRedacted: String
    let availableMemoryBytes: UInt64
    let liveWebViewCount: Int
    let details: String?
}

struct NovaJSErrorRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let timestamp: Date
    let host: String
    let type: String
    let message: String
    let source: String
    let line: Int

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        host: String,
        type: String,
        message: String,
        source: String,
        line: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.host = host
        self.type = type
        self.message = message
        self.source = source
        self.line = line
    }
}

struct NovaMetricKitDiagnosticRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let receivedAt: Date
    let kind: String
    let appVersion: String
    let osVersion: String
    let deviceType: String
    let summary: String
    let callStackExcerpt: String
}

struct NovaWebProcessTerminationRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let timestamp: Date
    let isPopup: Bool
    let urlRedacted: String
    let availableMemoryBytes: UInt64
    let liveWebViewCount: Int
    let recoveryAction: String
}

private struct NovaSessionMarker: Codable {
    var cleanExit: Bool
    var lastUpdatedAt: Date
}

final class NovaDiagnosticsLogger: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = NovaDiagnosticsLogger()

    static let maxBreadcrumbs = 200
    static let maxJSErrorsTotal = 60
    static let maxJSErrorsPerTab = 30
    static let maxMetricKitRecords = 30
    static let maxTerminations = 40

    private let lock = NSLock()
    private let diskQueue = DispatchQueue(label: "com.novabrowser.diagnostics", qos: .utility)
    private let directory: URL
    private let registerMetricKit: Bool

    private var isStarted = false
    private(set) var didDetectUncleanPreviousExit: Bool = false

    private var breadcrumbs: [NovaBreadcrumbEvent] = []
    private var jsErrors: [NovaJSErrorRecord] = []
    private var jsErrorsByTab: [UUID: [NovaJSErrorRecord]] = [:]
    private var metricKitRecords: [NovaMetricKitDiagnosticRecord] = []
    private var terminations: [NovaWebProcessTerminationRecord] = []

    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private var breadcrumbsFileURL: URL {
        directory.appendingPathComponent("nova-breadcrumbs.log")
    }

    private var sessionMarkerFileURL: URL {
        directory.appendingPathComponent("nova-session-marker.json")
    }

    private var metricKitFileURL: URL {
        directory.appendingPathComponent("nova-metrickit.json")
    }

    private var terminationsFileURL: URL {
        directory.appendingPathComponent("nova-webkit-terminations.json")
    }

    private var exportLogFileURL: URL {
        directory.appendingPathComponent("log.txt")
    }

    init(directory: URL? = nil, registerMetricKit: Bool = true) {
        let base = directory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = base
        self.registerMetricKit = registerMetricKit
        super.init()
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        loadPersistedState()
    }

    deinit {
        if registerMetricKit {
            MXMetricManager.shared.remove(self)
        }
    }

    func start() {
        lock.lock()
        let already = isStarted
        isStarted = true
        let previousUnclean = inspectUncleanExitLocked()
        didDetectUncleanPreviousExit = previousUnclean
        writeSessionMarkerLocked(cleanExit: false)
        lock.unlock()

        if !already && registerMetricKit {
            MXMetricManager.shared.add(self)
        }

        if previousUnclean {
            recordBreadcrumb(
                action: "cierre_inesperado_detectado",
                rawURL: nil,
                isIncognito: false,
                liveWebViewCount: 0,
                details: "Falta marca de cierre limpio de la sesión anterior"
            )
        }
        recordBreadcrumb(
            action: "iniciar",
            rawURL: nil,
            isIncognito: false,
            liveWebViewCount: 0,
            details: "iPadOS \(BrowserIdentity.osVersion)"
        )
    }

    func markRunning() {
        lock.lock()
        writeSessionMarkerLocked(cleanExit: false)
        lock.unlock()
    }

    func markCleanExit(reason: String, liveWebViewCount: Int) {
        lock.lock()
        writeSessionMarkerLocked(cleanExit: true)
        lock.unlock()

        recordBreadcrumb(
            action: "cierre_limpio",
            rawURL: nil,
            isIncognito: false,
            liveWebViewCount: liveWebViewCount,
            details: reason,
            synchronousDiskWrite: true
        )
    }

    func acknowledgeUncleanExitAlert() {
        lock.lock()
        didDetectUncleanPreviousExit = false
        lock.unlock()
    }

    static func redactURL(_ raw: String?, isIncognito: Bool) -> String {
        if isIncognito {
            return "(privada)"
        }
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "-"
        }
        if raw.lowercased().hasPrefix("about:blank") {
            return "about:blank"
        }
        if let comps = URLComponents(string: raw), let host = comps.host, !host.isEmpty {
            let scheme = comps.scheme ?? "https"
            let path = comps.path.isEmpty ? "/" : comps.path
            return "\(scheme)://\(host)\(path)"
        }
        if let noQuery = raw.components(separatedBy: "?").first?.components(separatedBy: "#").first, !noQuery.isEmpty {
            return String(noQuery.prefix(120))
        }
        return "-"
    }

    static func availableMemoryBytes() -> UInt64 {
        let bytes = os_proc_available_memory()
        return bytes > 0 ? UInt64(bytes) : 0
    }

    func recordBreadcrumb(
        action: String,
        rawURL: String?,
        isIncognito: Bool,
        liveWebViewCount: Int,
        details: String? = nil,
        synchronousDiskWrite: Bool = false
    ) {
        let event = NovaBreadcrumbEvent(
            timestamp: Date(),
            action: action,
            urlRedacted: Self.redactURL(rawURL, isIncognito: isIncognito),
            availableMemoryBytes: Self.availableMemoryBytes(),
            liveWebViewCount: liveWebViewCount,
            details: details.map { sanitizeText($0, maxLength: 160) }
        )

        lock.lock()
        breadcrumbs.append(event)
        if breadcrumbs.count > Self.maxBreadcrumbs {
            breadcrumbs.removeFirst(breadcrumbs.count - Self.maxBreadcrumbs)
        }
        let logText = formatBreadcrumbsLogLocked()
        lock.unlock()

        let targetURL = breadcrumbsFileURL
        if synchronousDiskWrite {
            try? Data(logText.utf8).write(to: targetURL, options: .atomic)
        } else {
            diskQueue.async {
                try? Data(logText.utf8).write(to: targetURL, options: .atomic)
            }
        }
    }

    func recordJSError(
        tabID: UUID,
        host: String?,
        isIncognito: Bool,
        type: String,
        message: String,
        source: String?,
        line: Int,
        liveWebViewCount: Int
    ) {
        let safeHost = isIncognito ? "(privada)" : (host ?? "-")
        let safeSource = Self.redactURL(source, isIncognito: isIncognito)
        let cleanType = sanitizeText(type, maxLength: 40)
        let cleanMessage = sanitizeText(message, maxLength: 240)
        let record = NovaJSErrorRecord(
            host: safeHost,
            type: cleanType,
            message: cleanMessage,
            source: safeSource,
            line: max(0, line)
        )

        lock.lock()
        jsErrors.append(record)
        if jsErrors.count > Self.maxJSErrorsTotal {
            jsErrors.removeFirst(jsErrors.count - Self.maxJSErrorsTotal)
        }
        var perTab = jsErrorsByTab[tabID] ?? []
        perTab.append(record)
        if perTab.count > Self.maxJSErrorsPerTab {
            perTab.removeFirst(perTab.count - Self.maxJSErrorsPerTab)
        }
        jsErrorsByTab[tabID] = perTab
        lock.unlock()

        recordBreadcrumb(
            action: "error_js",
            rawURL: safeSource == "-" ? safeHost : safeSource,
            isIncognito: isIncognito,
            liveWebViewCount: liveWebViewCount,
            details: "\(cleanType) L\(line): \(cleanMessage)"
        )
    }

    func jsErrors(for tabID: UUID) -> [NovaJSErrorRecord] {
        lock.lock()
        let list = jsErrorsByTab[tabID] ?? []
        lock.unlock()
        return list
    }

    func clearJSErrors(for tabID: UUID) {
        lock.lock()
        jsErrorsByTab.removeValue(forKey: tabID)
        lock.unlock()
    }

    func recordWebProcessTermination(
        rawURL: String?,
        isIncognito: Bool,
        isPopup: Bool,
        liveWebViewCount: Int,
        recoveryAction: String
    ) {
        let avail = Self.availableMemoryBytes()
        let rec = NovaWebProcessTerminationRecord(
            id: UUID(),
            timestamp: Date(),
            isPopup: isPopup,
            urlRedacted: Self.redactURL(rawURL, isIncognito: isIncognito),
            availableMemoryBytes: avail,
            liveWebViewCount: liveWebViewCount,
            recoveryAction: recoveryAction
        )

        lock.lock()
        terminations.append(rec)
        if terminations.count > Self.maxTerminations {
            terminations.removeFirst(terminations.count - Self.maxTerminations)
        }
        let snapshot = terminations
        lock.unlock()

        let url = terminationsFileURL
        diskQueue.async {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = .prettyPrinted
            if let data = try? enc.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }

        recordBreadcrumb(
            action: "proceso_webkit",
            rawURL: rawURL,
            isIncognito: isIncognito,
            liveWebViewCount: liveWebViewCount,
            details: "\(isPopup ? "popup" : "pestana"): \(recoveryAction)"
        )
    }

    // MARK: - MXMetricManagerSubscriber

    func didReceive(_ payloads: [MXMetricPayload]) {
        // Optional metric payloads; diagnostics are handled in didReceive(_ payloads: [MXDiagnosticPayload]).
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        var collected: [NovaMetricKitDiagnosticRecord] = []

        for payload in payloads {
            if let crashes = payload.crashDiagnostics {
                for crash in crashes {
                    let meta = crash.metaData
                    let summary = [
                        "signal=\(crash.signal?.stringValue ?? "-")",
                        "exceptionType=\(crash.exceptionType?.stringValue ?? "-")",
                        "exceptionCode=\(crash.exceptionCode?.stringValue ?? "-")",
                        "reason=\(crash.terminationReason ?? "-")"
                    ].joined(separator: " ")
                    let callStack = excerptCallStackJSON(crash.callStackTree.jsonRepresentation())
                    collected.append(
                        NovaMetricKitDiagnosticRecord(
                            id: UUID(),
                            receivedAt: payload.timeStampEnd,
                            kind: "Crash",
                            appVersion: crash.applicationVersion,
                            osVersion: meta.osVersion,
                            deviceType: meta.deviceType,
                            summary: summary,
                            callStackExcerpt: callStack
                        )
                    )
                }
            }

            if let hangs = payload.hangDiagnostics {
                for hang in hangs {
                    let meta = hang.metaData
                    let ms = Int(hang.hangDuration.converted(to: .milliseconds).value.rounded())
                    let callStack = excerptCallStackJSON(hang.callStackTree.jsonRepresentation())
                    collected.append(
                        NovaMetricKitDiagnosticRecord(
                            id: UUID(),
                            receivedAt: payload.timeStampEnd,
                            kind: "Hang",
                            appVersion: hang.applicationVersion,
                            osVersion: meta.osVersion,
                            deviceType: meta.deviceType,
                            summary: "hangDuration=\(ms)ms",
                            callStackExcerpt: callStack
                        )
                    )
                }
            }
        }

        guard !collected.isEmpty else { return }

        lock.lock()
        metricKitRecords.append(contentsOf: collected)
        if metricKitRecords.count > Self.maxMetricKitRecords {
            metricKitRecords.removeFirst(metricKitRecords.count - Self.maxMetricKitRecords)
        }
        let snapshot = metricKitRecords
        lock.unlock()

        let url = metricKitFileURL
        diskQueue.async {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = .prettyPrinted
            if let data = try? enc.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }

        recordBreadcrumb(
            action: "metrickit",
            rawURL: nil,
            isIncognito: false,
            liveWebViewCount: 0,
            details: "Recibidos \(collected.count) diagnósticos de MetricKit"
        )
    }

    // MARK: - Queries & Exports

    func recentBreadcrumbs(limit: Int = Self.maxBreadcrumbs) -> [NovaBreadcrumbEvent] {
        lock.lock()
        let copy = Array(breadcrumbs.suffix(limit))
        lock.unlock()
        return copy
    }

    func metricKitDiagnostics() -> [NovaMetricKitDiagnosticRecord] {
        lock.lock()
        let copy = metricKitRecords
        lock.unlock()
        return copy
    }

    func recentTerminations() -> [NovaWebProcessTerminationRecord] {
        lock.lock()
        let copy = terminations
        lock.unlock()
        return copy
    }

    func recentJSErrors() -> [NovaJSErrorRecord] {
        lock.lock()
        let copy = jsErrors
        lock.unlock()
        return copy
    }

    func breadcrumbsLogText() -> String {
        lock.lock()
        let text = formatBreadcrumbsLogLocked()
        lock.unlock()
        return text
    }

    func crashDiagnosticsText() -> String {
        lock.lock()
        let records = metricKitRecords
        let terms = terminations
        let unclean = didDetectUncleanPreviousExit
        lock.unlock()

        var lines: [String] = []
        lines.append("=== REGISTRO DE FALLOS NOVA BROWSER ===")
        lines.append("Generado: \(isoFormatter.string(from: Date()))")
        lines.append("iPadOS: \(BrowserIdentity.osVersion) | RAM libre actual: \(formatMemoryMB(Self.availableMemoryBytes()))")
        lines.append("Cierre inesperado previo pendiente: \(unclean ? "SÍ" : "NO")")
        lines.append("")
        lines.append("--- MetricKit (MXCrashDiagnostic / MXHangDiagnostic): \(records.count) ---")
        if records.isEmpty {
            lines.append("(Sin payloads de MetricKit recibidos todavía; iOS suele entregarlos periódicamente tras fallos reales.)")
        } else {
            for r in records {
                lines.append("[\(isoFormatter.string(from: r.receivedAt))] [\(r.kind)] v\(r.appVersion) \(r.deviceType) \(r.osVersion) | \(r.summary)")
                if !r.callStackExcerpt.isEmpty {
                    lines.append("  CallStack: \(r.callStackExcerpt)")
                }
            }
        }
        lines.append("")
        lines.append("--- Terminaciones WebContent: \(terms.count) ---")
        if terms.isEmpty {
            lines.append("(Sin terminaciones registradas)")
        } else {
            for t in terms {
                lines.append("[\(isoFormatter.string(from: t.timestamp))] popup=\(t.isPopup ? "sí" : "no") url=\(t.urlRedacted) ram=\(formatMemoryMB(t.availableMemoryBytes)) webviews=\(t.liveWebViewCount) accion=\(t.recoveryAction)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func generateFullLogText(
        liveWebViewCount: Int,
        normalTabsCount: Int,
        incognitoTabsCount: Int,
        settings: BrowserSettings
    ) -> String {
        lock.lock()
        let crumbsSnapshot = breadcrumbs
        let jsSnapshot = jsErrors
        let termsSnapshot = terminations
        let mkSnapshot = metricKitRecords
        let uncleanFlag = didDetectUncleanPreviousExit
        lock.unlock()

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let availBytes = Self.availableMemoryBytes()

        var out: [String] = []
        out.append("============================================================")
        out.append("NOVA BROWSER — REGISTRO DE ACTIVIDAD Y DIAGNÓSTICO (log.txt)")
        out.append("============================================================")
        out.append("Generado: \(isoFormatter.string(from: Date()))")
        out.append("Versión App: \(appVersion) (\(buildNumber))")
        out.append("Sistema: iPadOS \(BrowserIdentity.osVersion)")
        out.append("User-Agent real: \(BrowserIdentity.effectiveUserAgent)")
        out.append("RAM disponible proceso: \(formatMemoryMB(availBytes)) (\(availBytes) bytes)")
        out.append("WebViews vivos: \(liveWebViewCount) | Pestañas normales: \(normalTabsCount) | Privadas: \(incognitoTabsCount)")
        out.append("Cierre inesperado detectado al arrancar: \(uncleanFlag ? "SÍ" : "NO")")
        out.append("Nota de privacidad: sin contraseñas, cookies, tokens ni parámetros query; pestañas privadas redactadas.")
        out.append("")
        out.append("Interruptores activos:")
        out.append("  - Bloqueador de anuncios: \(settings.adBlockerEnabled)")
        out.append("  - Scripts de YouTube: \(settings.enableYouTubeScripts)")
        out.append("  - Traductor dinámico: \(settings.enableDynamicTranslator)")
        out.append("  - Captura de blobs y descargas: \(settings.enableBlobDownloadCapture)")
        out.append("  - Autorrelleno de contraseñas: \(settings.enablePasswordAutofill)")
        out.append("  - Detección de página en blanco: \(settings.enableBlankPageDetection)")
        out.append("  - Optimización vídeo YouTube: \(settings.videoPerformanceMode)")
        out.append("  - Modo oscuro forzado web: \(settings.forceDarkWebPages)")
        out.append("")

        out.append("--- 1. RASTRO DE ACTIVIDAD (últimos \(crumbsSnapshot.count) / \(Self.maxBreadcrumbs)) ---")
        if crumbsSnapshot.isEmpty {
            out.append("(Sin eventos registrados)")
        } else {
            for e in crumbsSnapshot {
                out.append(formatBreadcrumbLine(e))
            }
        }
        out.append("")

        out.append("--- 2. ERRORES DE JAVASCRIPT (\(jsSnapshot.count)) ---")
        if jsSnapshot.isEmpty {
            out.append("(Sin errores de JavaScript capturados)")
        } else {
            for err in jsSnapshot {
                out.append("[\(isoFormatter.string(from: err.timestamp))] host=\(err.host) tipo=\(err.type) linea=\(err.line) fuente=\(err.source) msg=\(err.message)")
            }
        }
        out.append("")

        out.append("--- 3. TERMINACIONES DE PROCESO WEBKIT (\(termsSnapshot.count)) ---")
        if termsSnapshot.isEmpty {
            out.append("(Sin terminaciones de WebContent registradas)")
        } else {
            for t in termsSnapshot {
                out.append("[\(isoFormatter.string(from: t.timestamp))] popup=\(t.isPopup ? "sí" : "no") url=\(t.urlRedacted) ram=\(formatMemoryMB(t.availableMemoryBytes)) webviews=\(t.liveWebViewCount) accion=\(t.recoveryAction)")
            }
        }
        out.append("")

        out.append("--- 4. METRICKIT CRASH / HANG DIAGNOSTICS (\(mkSnapshot.count)) ---")
        if mkSnapshot.isEmpty {
            out.append("(Sin diagnósticos de MetricKit almacenados todavía)")
        } else {
            for m in mkSnapshot {
                out.append("[\(isoFormatter.string(from: m.receivedAt))] [\(m.kind)] app=\(m.appVersion) os=\(m.osVersion) dev=\(m.deviceType) | \(m.summary)")
                if !m.callStackExcerpt.isEmpty {
                    out.append("  CallStack: \(m.callStackExcerpt)")
                }
            }
        }

        return out.joined(separator: "\n")
    }

    func writeExportLogFile(
        liveWebViewCount: Int,
        normalTabsCount: Int,
        incognitoTabsCount: Int,
        settings: BrowserSettings
    ) -> URL? {
        let text = generateFullLogText(
            liveWebViewCount: liveWebViewCount,
            normalTabsCount: normalTabsCount,
            incognitoTabsCount: incognitoTabsCount,
            settings: settings
        )
        let target = exportLogFileURL
        do {
            try Data(text.utf8).write(to: target, options: .atomic)
            return target
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private func loadPersistedState() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: breadcrumbsFileURL),
           let raw = String(data: data, encoding: .utf8) {
            let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
            var parsed: [NovaBreadcrumbEvent] = []
            for line in lines {
                if let event = parseBreadcrumbLine(String(line)) {
                    parsed.append(event)
                }
            }
            if parsed.count > Self.maxBreadcrumbs {
                parsed.removeFirst(parsed.count - Self.maxBreadcrumbs)
            }
            breadcrumbs = parsed
        }

        if let data = try? Data(contentsOf: metricKitFileURL),
           let list = try? dec.decode([NovaMetricKitDiagnosticRecord].self, from: data) {
            metricKitRecords = Array(list.suffix(Self.maxMetricKitRecords))
        }

        if let data = try? Data(contentsOf: terminationsFileURL),
           let list = try? dec.decode([NovaWebProcessTerminationRecord].self, from: data) {
            terminations = Array(list.suffix(Self.maxTerminations))
        }
    }

    private func inspectUncleanExitLocked() -> Bool {
        guard FileManager.default.fileExists(atPath: sessionMarkerFileURL.path),
              let data = try? Data(contentsOf: sessionMarkerFileURL) else {
            return false
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let marker = try? dec.decode(NovaSessionMarker.self, from: data) else {
            return false
        }
        return !marker.cleanExit
    }

    private func writeSessionMarkerLocked(cleanExit: Bool) {
        let marker = NovaSessionMarker(cleanExit: cleanExit, lastUpdatedAt: Date())
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(marker) {
            try? data.write(to: sessionMarkerFileURL, options: .atomic)
        }
    }

    private func formatBreadcrumbsLogLocked() -> String {
        breadcrumbs.map(formatBreadcrumbLine).joined(separator: "\n")
    }

    private func formatBreadcrumbLine(_ event: NovaBreadcrumbEvent) -> String {
        let ts = isoFormatter.string(from: event.timestamp)
        let mem = formatMemoryMB(event.availableMemoryBytes)
        let detailPart = event.details.map { " | detalle=\($0)" } ?? ""
        return "\(ts) | accion=\(event.action) | url=\(event.urlRedacted) | ram=\(mem) | webviews=\(event.liveWebViewCount)\(detailPart)"
    }

    private func parseBreadcrumbLine(_ line: String) -> NovaBreadcrumbEvent? {
        let parts = line.components(separatedBy: " | ")
        guard parts.count >= 5 else { return nil }
        let ts = isoFormatter.date(from: parts[0]) ?? Date()
        var action = "evento"
        var urlRedacted = "-"
        var memBytes: UInt64 = 0
        var webviews = 0
        var details: String?

        for part in parts.dropFirst() {
            if part.hasPrefix("accion=") {
                action = String(part.dropFirst("accion=".count))
            } else if part.hasPrefix("url=") {
                urlRedacted = String(part.dropFirst("url=".count))
            } else if part.hasPrefix("ram=") {
                let raw = String(part.dropFirst("ram=".count)).replacingOccurrences(of: "MB", with: "")
                if let mb = UInt64(raw.trimmingCharacters(in: .whitespaces)) {
                    memBytes = mb * 1024 * 1024
                }
            } else if part.hasPrefix("webviews=") {
                webviews = Int(part.dropFirst("webviews=".count)) ?? 0
            } else if part.hasPrefix("detalle=") {
                details = String(part.dropFirst("detalle=".count))
            }
        }
        return NovaBreadcrumbEvent(
            timestamp: ts,
            action: action,
            urlRedacted: urlRedacted,
            availableMemoryBytes: memBytes,
            liveWebViewCount: webviews,
            details: details
        )
    }

    private func formatMemoryMB(_ bytes: UInt64) -> String {
        let mb = bytes / (1024 * 1024)
        return "\(mb)MB"
    }

    private func sanitizeText(_ raw: String, maxLength: Int) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= maxLength {
            return collapsed
        }
        return String(collapsed.prefix(maxLength)) + "..."
    }

    private func excerptCallStackJSON(_ data: Data) -> String {
        guard let str = String(data: data, encoding: .utf8) else { return "" }
        let compacted = str
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
        if compacted.count <= 900 {
            return compacted
        }
        return String(compacted.prefix(900)) + "..."
    }
}
