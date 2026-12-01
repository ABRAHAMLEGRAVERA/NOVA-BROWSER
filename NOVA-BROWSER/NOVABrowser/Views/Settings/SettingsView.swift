import SwiftUI
import WebKit

struct SettingsView: View {
    @Environment(\.presentationMode) private var presentationMode
    @ObservedObject var viewModel: BrowserViewModel

    private enum SettingsAlertType: Identifiable {
        case clearHistory
        case clearCookies
        case clearPasswords
        case clearAllData

        var id: Int {
            switch self {
            case .clearHistory: return 1
            case .clearCookies: return 2
            case .clearPasswords: return 3
            case .clearAllData: return 4
            }
        }
    }

    private struct ExportedLogItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var breakdown = StorageBreakdown()
    @State private var activeAlert: SettingsAlertType? = nil
    @State private var exportedLogItem: ExportedLogItem? = nil

    private var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationView {
            Form {
                // 1. Apariencia
                Section(
                    header: Text("Apariencia"),
                    footer: Text("El modo oscuro web oscurece páginas claras (y activa el tema oscuro de YouTube) manteniendo imágenes y vídeos con sus colores reales.")
                ) {
                    Picker("Tema de la aplicación", selection: Binding(
                        get: { viewModel.settings.appearanceMode },
                        set: { mode in
                            viewModel.updateSettings { $0.appearanceMode = mode }
                        }
                    )) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Toggle("Forzar modo oscuro en páginas web", isOn: Binding(
                        get: { viewModel.settings.forceDarkWebPages },
                        set: { enabled in
                            viewModel.setForceDarkWebPages(enabled)
                        }
                    ))
                }

                // 2. Navegación
                Section(header: Text("Navegación")) {
                    HStack {
                        Text("Motor de búsqueda")
                        Spacer()
                        Text("Google")
                            .foregroundColor(.secondary)
                    }

                    Picker("Página de inicio", selection: Binding(
                        get: { viewModel.settings.homePageMode },
                        set: { mode in
                            viewModel.updateSettings { $0.homePageMode = mode }
                        }
                    )) {
                        ForEach(HomePageMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    if viewModel.settings.homePageMode == .customURL {
                        TextField("URL de inicio personalizada", text: Binding(
                            get: { viewModel.settings.customHomeURLString },
                            set: { value in
                                viewModel.updateSettings { $0.customHomeURLString = value }
                            }
                        ))
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    }

                    Toggle("Modo escritorio predeterminado", isOn: Binding(
                        get: { viewModel.settings.defaultDesktopMode },
                        set: { value in
                            viewModel.updateSettings { $0.defaultDesktopMode = value }
                        }
                    ))

                    Toggle("Restaurar pestañas al abrir", isOn: Binding(
                        get: { viewModel.settings.restoreTabsOnLaunch },
                        set: { value in
                            viewModel.updateSettings { $0.restoreTabsOnLaunch = value }
                        }
                    ))

                    NavigationLink(destination: BookmarksSettingsManagerView(viewModel: viewModel)) {
                        HStack {
                            Text("Administrar favoritos")
                            Spacer()
                            Text("\(viewModel.bookmarks.count)")
                                .foregroundColor(.secondary)
                        }
                    }
                }

                // 3. Privacidad y seguridad
                Section(
                    header: Text("Privacidad y seguridad"),
                    footer: Text("Las contraseñas se cifran en el Llavero de iOS. Si un sitio no admite HTTPS, NOVA vuelve a HTTP automáticamente y muestra «No seguro» en la barra.")
                ) {
                    Toggle("Actualizar HTTP a HTTPS automáticamente", isOn: Binding(
                        get: { viewModel.settings.upgradeHTTPToHTTPS },
                        set: { value in
                            viewModel.updateSettings { $0.upgradeHTTPToHTTPS = value }
                        }
                    ))

                    Toggle("Guardar contraseñas al iniciar sesión", isOn: Binding(
                        get: { viewModel.settings.autoSavePasswords },
                        set: { value in
                            viewModel.updateSettings { $0.autoSavePasswords = value }
                        }
                    ))

                    NavigationLink(
                        destination: PasswordsManagerListView(viewModel: viewModel, passwordStore: viewModel.passwordStore) {
                            presentationMode.wrappedValue.dismiss()
                        }
                    ) {
                        HStack {
                            Text("Administrar contraseñas")
                            Spacer()
                            Text("\(viewModel.passwordStore.credentials.count)")
                                .foregroundColor(.secondary)
                        }
                    }

                    Button("Borrar contraseñas guardadas") {
                        activeAlert = .clearPasswords
                    }
                    .foregroundColor(.red)
                }

                // 4. Bloqueador de anuncios
                Section(
                    header: Text("Bloqueador de anuncios"),
                    footer: Text("Utiliza reglas nativas WKContentRuleList de WebKit junto con protección automática para YouTube, Google Drive e inicios de sesión.")
                ) {
                    Toggle("Activar bloqueador inteligente", isOn: Binding(
                        get: { viewModel.settings.adBlockerEnabled },
                        set: { viewModel.setAdBlockerEnabled($0) }
                    ))

                    HStack {
                        Text("Estado")
                        Spacer()
                        Text(adBlockStatusLabel)
                            .foregroundColor(.secondary)
                    }

                    if let lastUpdated = viewModel.adBlocker.metadata.lastUpdated {
                        HStack {
                            Text("Última actualización")
                            Spacer()
                            Text(lastUpdated, style: .date)
                                .foregroundColor(.secondary)
                        }
                    }

                    Button {
                        viewModel.refreshAdBlockerList()
                    } label: {
                        HStack {
                            Text("Actualizar listas ahora")
                            Spacer()
                            if viewModel.adBlocker.isUpdatingList {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(viewModel.adBlocker.isUpdatingList)

                    if let msg = viewModel.adBlocker.lastUpdateMessage {
                        Text(msg)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }

                    NavigationLink(destination: ExceptionsManagerView(viewModel: viewModel)) {
                        HStack {
                            Text("Administrar excepciones")
                            Spacer()
                            Text("\(viewModel.settings.whitelistedDomains.count)")
                                .foregroundColor(.secondary)
                        }
                    }
                }

                // 5. Descargas
                Section(
                    header: Text("Descargas"),
                    footer: Text("Los archivos descargados se guardan en Archivos > En mi iPad > NOVA Browser > Descargas.")
                ) {
                    HStack {
                        Text("Descargas activas")
                        Spacer()
                        Text("\(viewModel.downloadManager.activeDownloadsCount)")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Elementos registrados")
                        Spacer()
                        Text("\(viewModel.downloadManager.items.count)")
                            .foregroundColor(.secondary)
                    }
                    Button("Abrir gestor de descargas") {
                        presentationMode.wrappedValue.dismiss()
                        viewModel.showDownloads = true
                    }
                }

                // 6. Traductor
                Section(
                    header: Text("Traductor"),
                    footer: Text("Cuando traduces una página, el texto visible se envía a Google Translate.")
                ) {
                    Picker("Idioma predeterminado", selection: Binding(
                        get: { viewModel.settings.defaultTranslationLanguage },
                        set: { lang in
                            viewModel.updateSettings { $0.defaultTranslationLanguage = lang }
                        }
                    )) {
                        ForEach(TranslationLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }

                    HStack {
                        Text("Idiomas recordados por sitio")
                        Spacer()
                        Text("\(viewModel.settings.siteTranslationLanguages.count)")
                            .foregroundColor(.secondary)
                    }

                    if !viewModel.settings.siteTranslationLanguages.isEmpty {
                        Button("Olvidar preferencias por sitio") {
                            viewModel.updateSettings { $0.siteTranslationLanguages.removeAll() }
                            viewModel.showToast("Preferencias de idioma por sitio restablecidas")
                        }
                    }
                }

                // 7. Almacenamiento y caché
                Section(
                    header: Text("Almacenamiento y caché"),
                    footer: Text("Las cookies normales y el caché de WebKit se conservan entre sesiones. Puedes liberar espacio por categoría o por sitio web.")
                ) {
                    storageRow("Archivos descargados", bytes: breakdown.downloadsBytes)
                    storageRow("Estados de pestañas", bytes: breakdown.tabStatesBytes)
                    storageRow("Miniaturas de pestañas", bytes: breakdown.tabThumbsBytes)
                    storageRow("Caché URLSession", bytes: breakdown.urlCacheBytes)

                    NavigationLink(destination: WebsiteDataRecordsView(viewModel: viewModel)) {
                        Text("Datos por sitio web (cookies y caché)")
                    }

                    Button("Limpiar caché web (conserva sesiones)") {
                        viewModel.clearCacheOnly()
                        refreshStorage()
                    }

                    Button("Limpiar miniaturas y estados guardados") {
                        viewModel.clearSavedStatesAndThumbs()
                        refreshStorage()
                    }

                    Button("Limpiar historial") {
                        activeAlert = .clearHistory
                    }
                    .foregroundColor(.red)

                    Button("Limpiar cookies y sesiones") {
                        activeAlert = .clearCookies
                    }
                    .foregroundColor(.red)

                    Button("Limpiar todos los datos de navegación") {
                        activeAlert = .clearAllData
                    }
                    .foregroundColor(.red)
                }

                // 8. Avanzado y Diagnóstico
                Section(
                    header: Text("Avanzado y Diagnóstico"),
                    footer: Text("El archivo log.txt reúne actividad reciente, errores JS, terminaciones de WebKit y diagnósticos MetricKit sin incluir contraseñas, cookies, consultas ni URLs privadas.")
                ) {
                    Toggle("Optimización de vídeo y YouTube", isOn: Binding(
                        get: { viewModel.settings.videoPerformanceMode },
                        set: { value in
                            viewModel.updateSettings { $0.videoPerformanceMode = value }
                        }
                    ))

                    Button {
                        if let url = viewModel.createExportLogFileURL() {
                            exportedLogItem = ExportedLogItem(url: url)
                        } else {
                            viewModel.showToast("No se pudo generar log.txt")
                        }
                    } label: {
                        Label("Generar y exportar log.txt", systemImage: "doc.text.fill")
                    }

                    Button {
                        viewModel.copyFullLogToClipboard()
                    } label: {
                        Label("Copiar log completo al portapapeles", systemImage: "doc.on.doc")
                    }

                    Button("Copiar registro de actividad (breadcrumbs)") {
                        viewModel.copyBreadcrumbsLog()
                    }

                    Button("Copiar registro de fallos (MetricKit)") {
                        viewModel.copyCrashDiagnostics()
                    }

                    Button("Copiar diagnóstico de la página activa") {
                        viewModel.copyPageDiagnostics()
                    }

                    HStack {
                        Text("RAM disponible")
                        Spacer()
                        Text("\(NovaDiagnosticsLogger.availableMemoryBytes() / (1024 * 1024)) MB")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("WebViews vivos")
                        Spacer()
                        Text("\(viewModel.webViewPool.liveWebViewsCount)")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Errores JS / MetricKit")
                        Spacer()
                        Text("\(viewModel.diagnosticsLogger.recentJSErrors().count) / \(viewModel.diagnosticsLogger.metricKitDiagnostics().count)")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Aplicación")
                        Spacer()
                        Text("NOVA Browser")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Versión")
                        Spacer()
                        Text(appVersionText)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Motor web")
                        Spacer()
                        Text("WKWebView (WebKit)")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Compatibilidad")
                        Spacer()
                        Text("iPadOS 15.0+ · iPad Air 2")
                            .foregroundColor(.secondary)
                    }
                }

                // 9. Aislamiento de scripts (diagnóstico)
                Section(
                    header: Text("Aislamiento de scripts (diagnóstico)"),
                    footer: Text("Permite activar o desactivar por separado cada módulo inyectado de NOVA para aislar fallos en sitios concretos.")
                ) {
                    Toggle("Scripts de YouTube", isOn: Binding(
                        get: { viewModel.settings.enableYouTubeScripts },
                        set: { value in
                            viewModel.updateSettings { $0.enableYouTubeScripts = value }
                        }
                    ))

                    Toggle("Traductor dinámico", isOn: Binding(
                        get: { viewModel.settings.enableDynamicTranslator },
                        set: { value in
                            viewModel.updateSettings { $0.enableDynamicTranslator = value }
                        }
                    ))

                    Toggle("Captura de blobs y descargas", isOn: Binding(
                        get: { viewModel.settings.enableBlobDownloadCapture },
                        set: { value in
                            viewModel.updateSettings { $0.enableBlobDownloadCapture = value }
                        }
                    ))

                    Toggle("Autorrelleno de contraseñas", isOn: Binding(
                        get: { viewModel.settings.enablePasswordAutofill },
                        set: { value in
                            viewModel.updateSettings { $0.enablePasswordAutofill = value }
                        }
                    ))

                    Toggle("Detección de página en blanco", isOn: Binding(
                        get: { viewModel.settings.enableBlankPageDetection },
                        set: { value in
                            viewModel.updateSettings { $0.enableBlankPageDetection = value }
                        }
                    ))

                    Toggle("Bloqueador de anuncios", isOn: Binding(
                        get: { viewModel.settings.adBlockerEnabled },
                        set: { value in
                            viewModel.setAdBlockerEnabled(value)
                        }
                    ))
                }
            }
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onAppear {
                refreshStorage()
            }
            .sheet(item: $exportedLogItem) { item in
                ShareSheetView(activityItems: [item.url])
            }
            .alert(item: $activeAlert) { alertType in
                switch alertType {
                case .clearHistory:
                    return Alert(
                        title: Text("¿Limpiar historial?"),
                        message: Text("Se borrará todo el historial de navegación guardado."),
                        primaryButton: .destructive(Text("Limpiar")) {
                            viewModel.clearHistory()
                        },
                        secondaryButton: .cancel(Text("Cancelar"))
                    )
                case .clearCookies:
                    return Alert(
                        title: Text("¿Limpiar cookies?"),
                        message: Text("Esto cerrará sesión en los sitios web donde hayas iniciado sesión."),
                        primaryButton: .destructive(Text("Limpiar")) {
                            viewModel.clearCookies()
                            refreshStorage()
                        },
                        secondaryButton: .cancel(Text("Cancelar"))
                    )
                case .clearPasswords:
                    return Alert(
                        title: Text("¿Borrar contraseñas?"),
                        message: Text("Se eliminarán todas las contraseñas guardadas en el Llavero de NOVA."),
                        primaryButton: .destructive(Text("Borrar todas")) {
                            viewModel.passwordStore.deleteAllCredentials()
                            viewModel.showToast("Contraseñas eliminadas")
                        },
                        secondaryButton: .cancel(Text("Cancelar"))
                    )
                case .clearAllData:
                    return Alert(
                        title: Text("¿Limpiar todos los datos?"),
                        message: Text("Se eliminarán el historial, las cookies, la caché, las miniaturas y el almacenamiento local de sitios web."),
                        primaryButton: .destructive(Text("Limpiar todo")) {
                            viewModel.clearAllBrowsingData()
                            refreshStorage()
                        },
                        secondaryButton: .cancel(Text("Cancelar"))
                    )
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func storageRow(_ title: String, bytes: Int64) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .foregroundColor(.secondary)
        }
    }

    private func refreshStorage() {
        breakdown = viewModel.storageBreakdown()
    }

    private var adBlockStatusLabel: String {
        switch viewModel.adBlocker.status {
        case .ready(let count):
            return "\(count) reglas activas"
        case .compiling:
            return "Compilando..."
        case .disabled:
            return "Desactivado"
        case .idle:
            return "Inactivo"
        case .error:
            return "Protección local"
        }
    }
}

struct WebsiteDataRecordsView: View {
    @ObservedObject var viewModel: BrowserViewModel
    @State private var records: [WebsiteDataRecordItem] = []
    @State private var searchText: String = ""
    @State private var isLoading: Bool = true

    private var filteredRecords: [WebsiteDataRecordItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return records }
        return records.filter { $0.displayName.lowercased().contains(q) }
    }

    var body: some View {
        List {
            if isLoading {
                HStack {
                    ProgressView()
                    Text("Consultando datos de WebKit...")
                        .foregroundColor(.secondary)
                }
            } else if filteredRecords.isEmpty {
                Text(records.isEmpty ? "No hay datos almacenados por sitios web." : "Sin coincidencias.")
                    .foregroundColor(.secondary)
            } else {
                ForEach(filteredRecords) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName)
                            .font(.system(size: 14, weight: .medium))
                        Text(describeTypes(item.dataTypes))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .onDelete { offsets in
                    let targets = offsets.map { filteredRecords[$0] }
                    let rawRecords = targets.map(\.record)
                    let ids = Set(targets.map(\.id))
                    records.removeAll { ids.contains($0.id) }
                    viewModel.removeWebsiteDataRecords(rawRecords) {
                        viewModel.showToast("Datos del sitio eliminados")
                    }
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .searchable(text: $searchText, prompt: "Buscar dominio")
        .navigationTitle("Datos por sitio")
        .task {
            let fetched = await viewModel.fetchWebsiteDataRecords()
            records = fetched
            isLoading = false
        }
    }

    private func describeTypes(_ types: Set<String>) -> String {
        var labels: [String] = []
        if types.contains(WKWebsiteDataTypeCookies) { labels.append("Cookies") }
        if types.contains(WKWebsiteDataTypeLocalStorage) || types.contains(WKWebsiteDataTypeSessionStorage) {
            labels.append("Almacenamiento")
        }
        if types.contains(WKWebsiteDataTypeDiskCache) || types.contains(WKWebsiteDataTypeMemoryCache) {
            labels.append("Caché")
        }
        if types.contains(WKWebsiteDataTypeIndexedDBDatabases) { labels.append("IndexedDB") }
        if labels.isEmpty { labels.append("\(types.count) tipos") }
        return labels.joined(separator: " · ")
    }
}

struct ExceptionsManagerView: View {
    @ObservedObject var viewModel: BrowserViewModel
    @State private var newDomain: String = ""

    var body: some View {
        List {
            Section(
                header: Text("Añadir excepción"),
                footer: Text("Los sitios en esta lista cargarán sin bloqueo de anuncios ni rastreadores.")
            ) {
                HStack {
                    TextField("ejemplo.com", text: $newDomain)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)

                    Button("Añadir") {
                        viewModel.addWhitelistDomain(newDomain)
                        newDomain = ""
                    }
                    .disabled(newDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section(header: Text("Sitios permitidos")) {
                if viewModel.settings.whitelistedDomains.isEmpty {
                    Text("No hay excepciones configuradas")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(viewModel.settings.whitelistedDomains, id: \.self) { domain in
                        Text(domain)
                    }
                    .onDelete { offsets in
                        let domains = offsets.map { viewModel.settings.whitelistedDomains[$0] }
                        for d in domains {
                            viewModel.removeWhitelistDomain(d)
                        }
                    }
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("Excepciones")
    }
}

struct BookmarksSettingsManagerView: View {
    @ObservedObject var viewModel: BrowserViewModel
    @State private var showAddSheet = false
    @State private var editingBookmark: BookmarkItem? = nil

    var body: some View {
        List {
            if viewModel.bookmarks.isEmpty {
                Text("No hay favoritos guardados")
                    .foregroundColor(.secondary)
            } else {
                ForEach(viewModel.bookmarks) { item in
                    Button {
                        editingBookmark = item
                        showAddSheet = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .foregroundColor(.primary)
                            Text(item.urlString)
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .onDelete { offsets in
                    let items = offsets.map { viewModel.bookmarks[$0] }
                    for item in items {
                        viewModel.deleteBookmark(item)
                    }
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle("Administrar favoritos")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    editingBookmark = nil
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            BookmarkEditorSheet(bookmark: editingBookmark) { title, urlString in
                if let existing = editingBookmark {
                    viewModel.updateBookmark(existing, title: title, urlString: urlString)
                } else {
                    viewModel.addBookmark(title: title, urlString: urlString)
                }
            }
        }
    }
}
