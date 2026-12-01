import SwiftUI

struct TopToolbarView: View {
    @ObservedObject var viewModel: BrowserViewModel
    @ObservedObject var downloadManager: DownloadManager
    let palette: NovaPalette
    let viewportWidth: CGFloat
    @FocusState.Binding var isAddressFocused: Bool

    private var isUltraNarrowSplit: Bool { viewportWidth < 430 }
    private var isNarrowSplit: Bool { viewportWidth < 540 }
    private var isMediumSplit: Bool { viewportWidth < 760 }
    private var buttonHitWidth: CGFloat {
        if isUltraNarrowSplit { return 36 }
        if isNarrowSplit { return 40 }
        return NovaMetrics.minTouchTarget
    }

    var body: some View {
        HStack(spacing: isUltraNarrowSplit ? 2 : (isNarrowSplit ? 4 : 6)) {
            // Left Safari-style navigation cluster
            HStack(spacing: 0) {
                ToolbarIconButton(
                    systemName: "chevron.left",
                    accessibilityLabel: "Atrás",
                    isEnabled: viewModel.activeTab.canGoBack,
                    width: buttonHitWidth,
                    palette: palette
                ) {
                    viewModel.goBack()
                }
                .keyboardShortcut("[", modifiers: .command)

                ToolbarIconButton(
                    systemName: "chevron.right",
                    accessibilityLabel: "Adelante",
                    isEnabled: viewModel.activeTab.canGoForward,
                    width: buttonHitWidth,
                    palette: palette
                ) {
                    viewModel.goForward()
                }
                .keyboardShortcut("]", modifiers: .command)

                if !isNarrowSplit {
                    if !viewModel.activeTab.isStartPage {
                        ToolbarIconButton(
                            systemName: "house",
                            accessibilityLabel: "Ir al inicio",
                            isEnabled: true,
                            width: buttonHitWidth,
                            palette: palette
                        ) {
                            viewModel.goHome()
                        }
                    }

                    ToolbarIconButton(
                        systemName: "book",
                        accessibilityLabel: "Favoritos e historial",
                        isEnabled: true,
                        width: buttonHitWidth,
                        palette: palette
                    ) {
                        viewModel.libraryInitialTab = .bookmarks
                        viewModel.showLibrary = true
                    }
                }
            }

            // Center Safari-style pill address & search bar
            HStack(spacing: 6) {
                Button {
                    viewModel.showAdBlockPopover.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: shieldIconName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(shieldColor)

                        if viewModel.activeTab.blockedCount > 0 && viewModel.settings.adBlockerEnabled && !isNarrowSplit {
                            Text("\(viewModel.activeTab.blockedCount)")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundColor(shieldColor)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(shieldColor.opacity(0.12))
                    .clipShape(Capsule())
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Estado del bloqueador de anuncios")
                .popover(isPresented: $viewModel.showAdBlockPopover) {
                    AdBlockerPopoverView(viewModel: viewModel, palette: palette)
                }

                if viewModel.activeTab.isIncognito {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.incognitoAccent)
                } else if let url = viewModel.activeTab.currentURL, !isAddressFocused {
                    Button {
                        viewModel.showSiteInfoPopover.toggle()
                    } label: {
                        let isSecure = url.scheme?.lowercased() == "https"
                        HStack(spacing: 4) {
                            Image(systemName: isSecure ? "lock.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(isSecure ? palette.shieldActive : palette.shieldPaused)

                            if !isSecure {
                                Text("No seguro")
                                    .font(.system(size: isNarrowSplit ? 10 : 10.5, weight: .semibold))
                                    .foregroundColor(palette.shieldPaused)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, !isSecure ? 6 : 3)
                        .padding(.vertical, 3)
                        .background(!isSecure ? palette.shieldPaused.opacity(0.14) : Color.clear)
                        .clipShape(Capsule())
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Información de seguridad del sitio")
                    .popover(isPresented: $viewModel.showSiteInfoPopover) {
                        SiteInfoPopoverView(viewModel: viewModel, palette: palette)
                    }
                }

                TextField(
                    isNarrowSplit ? "Buscar o URL" : "Buscar en Google o escribir URL",
                    text: $viewModel.addressBarText
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(palette.primaryText)
                .keyboardType(.webSearch)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .submitLabel(.go)
                .focused($isAddressFocused)
                .onChange(of: isAddressFocused) { focused in
                    viewModel.isEditingAddressBar = focused
                    if !focused {
                        viewModel.syncAddressBarToActiveTab()
                    }
                }
                .onSubmit {
                    viewModel.submitAddressOrSearch(viewModel.addressBarText)
                }

                if isAddressFocused && !viewModel.addressBarText.isEmpty {
                    Button {
                        viewModel.addressBarText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundColor(palette.secondaryText)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Borrar texto")
                } else if !viewModel.activeTab.isStartPage {
                    Button {
                        viewModel.reloadOrStop()
                    } label: {
                        Image(systemName: viewModel.activeTab.isLoading ? "xmark" : "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(palette.secondaryText)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("r", modifiers: .command)
                    .accessibilityLabel(viewModel.activeTab.isLoading ? "Detener carga" : "Recargar página")
                }
            }
            .padding(.horizontal, isUltraNarrowSplit ? 8 : 10)
            .frame(height: NovaMetrics.toolbarHeight - 16)
            .frame(minWidth: isUltraNarrowSplit ? 120 : 180, maxWidth: 560)
            .background(palette.addressBarBackground)
            .overlay(
                Capsule()
                    .stroke(isAddressFocused ? palette.accent : palette.border.opacity(0.8), lineWidth: isAddressFocused ? 1.5 : 0.6)
            )
            .clipShape(Capsule())
            .frame(maxWidth: .infinity)
            .layoutPriority(1)

            // Right utility controls
            HStack(spacing: 0) {
                if !viewModel.activeTab.isStartPage && viewModel.activeTab.hasVideoOnPage && !isUltraNarrowSplit {
                    ToolbarIconButton(
                        systemName: "pip.enter",
                        accessibilityLabel: "Ventana flotante (Picture in Picture)",
                        isEnabled: true,
                        tintOverride: palette.accent,
                        width: buttonHitWidth,
                        palette: palette
                    ) {
                        viewModel.triggerPictureInPicture()
                    }

                    if !isMediumSplit {
                        ToolbarIconButton(
                            systemName: "arrow.up.left.and.arrow.down.right",
                            accessibilityLabel: "Vídeo en pantalla completa",
                            isEnabled: true,
                            width: buttonHitWidth,
                            palette: palette
                        ) {
                            viewModel.triggerNativeVideoFullscreen()
                        }
                    }
                }

                if !isNarrowSplit && !viewModel.activeTab.isStartPage {
                    translateMenuButton
                }

                if !isMediumSplit {
                    ToolbarIconButton(
                        systemName: viewModel.settings.forceDarkWebPages ? "moon.fill" : "moon",
                        accessibilityLabel: "Forzar modo oscuro en páginas web",
                        isEnabled: true,
                        tintOverride: viewModel.settings.forceDarkWebPages ? palette.accent : nil,
                        width: buttonHitWidth,
                        palette: palette
                    ) {
                        viewModel.toggleForceDarkWebPages()
                    }
                }

                if !isNarrowSplit {
                    downloadsButton
                }

                // Chrome-style tab switcher counter [ N ]
                Button {
                    viewModel.openTabSwitcher()
                } label: {
                    let badgeColor = viewModel.activeTab.isIncognito
                        ? palette.incognitoAccent
                        : palette.primaryText.opacity(0.85)

                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(badgeColor, lineWidth: 1.6)
                            .frame(width: 22, height: 22)

                        Text(viewModel.tabs.count > 99 ? "99+" : "\(viewModel.tabs.count)")
                            .font(.system(size: viewModel.tabs.count > 9 ? 10 : 11.5, weight: .bold, design: .rounded))
                            .foregroundColor(badgeColor)
                    }
                    .frame(width: buttonHitWidth, height: NovaMetrics.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Mostrar todas las pestañas (\(viewModel.tabs.count))")

                // One-tap New Normal Tab button immediately beside [ N ]; long-press opens contextMenu for Private Tab
                ToolbarIconButton(
                    systemName: "plus",
                    accessibilityLabel: "Nueva pestaña",
                    isEnabled: true,
                    width: buttonHitWidth,
                    palette: palette
                ) {
                    viewModel.createNewTab(isIncognito: false)
                }
                .contextMenu {
                    Button {
                        viewModel.createNewTab(isIncognito: false)
                    } label: {
                        Label("Nueva pestaña", systemImage: "plus.square")
                    }

                    Button {
                        viewModel.createNewTab(isIncognito: true)
                    } label: {
                        Label("Nueva pestaña privada", systemImage: "eye.slash")
                    }
                }

                // Safari-style overflow Menu
                Menu {
                    Button {
                        viewModel.createNewTab(isIncognito: false)
                    } label: {
                        Label("Nueva pestaña", systemImage: "plus.square")
                    }

                    Button {
                        viewModel.createNewTab(isIncognito: true)
                    } label: {
                        Label("Nueva pestaña privada", systemImage: "eye.slash")
                    }

                    if !viewModel.recentlyClosedTabs.isEmpty {
                        Button {
                            viewModel.reopenLastClosedTab()
                        } label: {
                            Label("Reabrir última pestaña", systemImage: "arrow.uturn.backward.circle")
                        }
                    }

                    Divider()

                    if !viewModel.activeTab.isStartPage {
                        if viewModel.activeTab.hasVideoOnPage && (isMediumSplit || isUltraNarrowSplit) {
                            if isUltraNarrowSplit {
                                Button {
                                    viewModel.triggerPictureInPicture()
                                } label: {
                                    Label("Ventana flotante (PiP)", systemImage: "pip.enter")
                                }
                            }
                            Button {
                                viewModel.triggerNativeVideoFullscreen()
                            } label: {
                                Label("Vídeo en pantalla completa", systemImage: "arrow.up.left.and.arrow.down.right")
                            }
                            Divider()
                        }

                        Button {
                            viewModel.toggleBookmarkForActiveTab()
                        } label: {
                            Label(
                                viewModel.isCurrentPageBookmarked ? "Quitar favorito" : "Añadir a favoritos",
                                systemImage: viewModel.isCurrentPageBookmarked ? "star.fill" : "star"
                            )
                        }

                        if viewModel.activeTab.isPageTranslated {
                            Button {
                                viewModel.restoreOriginalPage()
                            } label: {
                                Label("Ver página original", systemImage: "arrow.uturn.backward")
                            }
                        }

                        Menu {
                            ForEach(TranslationLanguage.allCases) { lang in
                                Button {
                                    viewModel.requestTranslateActivePage(to: lang)
                                } label: {
                                    if viewModel.activeTab.translatedLanguageName == lang.displayName {
                                        Label("Traducido a \(lang.displayName)", systemImage: "checkmark")
                                    } else {
                                        Text("Traducir a \(lang.displayName)")
                                    }
                                }
                            }
                        } label: {
                            Label("Traducir página", systemImage: "character.bubble")
                        }

                        if !viewModel.matchingCredentialsForActiveTab.isEmpty {
                            ForEach(viewModel.matchingCredentialsForActiveTab) { cred in
                                Button {
                                    viewModel.fillCredential(cred)
                                } label: {
                                    Label("Rellenar (\(cred.username))", systemImage: "key.fill")
                                }
                            }
                        }

                        Button {
                            viewModel.toggleDesktopMode()
                        } label: {
                            Label(
                                viewModel.activeTab.isDesktopMode ? "Usar versión iPad" : "Versión de escritorio",
                                systemImage: viewModel.activeTab.isDesktopMode ? "ipad" : "desktopcomputer"
                            )
                        }

                        if viewModel.activeTab.currentURL != nil {
                            Button {
                                viewModel.shareFileURL = nil
                                viewModel.showShareSheet = true
                            } label: {
                                Label("Compartir página", systemImage: "square.and.arrow.up")
                            }
                        }

                        Button {
                            viewModel.copyPageDiagnostics()
                        } label: {
                            Label("Copiar diagnóstico de página", systemImage: "doc.on.clipboard")
                        }

                        Button {
                            viewModel.goHome()
                        } label: {
                            Label("Ir al inicio", systemImage: "house")
                        }

                        Divider()
                    }

                    Button {
                        viewModel.toggleForceDarkWebPages()
                    } label: {
                        Label(
                            viewModel.settings.forceDarkWebPages ? "Desactivar modo oscuro web" : "Modo oscuro en webs",
                            systemImage: viewModel.settings.forceDarkWebPages ? "moon.fill" : "moon"
                        )
                    }

                    Button {
                        viewModel.libraryInitialTab = .bookmarks
                        viewModel.showLibrary = true
                    } label: {
                        Label("Favoritos e historial", systemImage: "book")
                    }

                    Button {
                        viewModel.showPasswords = true
                    } label: {
                        Label("Contraseñas guardadas", systemImage: "key")
                    }

                    Button {
                        viewModel.showDownloads = true
                    } label: {
                        Label("Descargas", systemImage: "arrow.down.circle")
                    }

                    Divider()

                    Button {
                        viewModel.generateAndExportLogFile()
                    } label: {
                        Label("Exportar log.txt", systemImage: "doc.text")
                    }

                    Button {
                        viewModel.showSettings = true
                    } label: {
                        Label("Ajustes de \(AppIdentity.displayName)", systemImage: "gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(palette.primaryText.opacity(0.88))
                        .frame(width: buttonHitWidth, height: NovaMetrics.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Más opciones")
            }
            .layoutPriority(2)
        }
        .padding(.horizontal, isNarrowSplit ? 6 : 12)
        .frame(height: NovaMetrics.toolbarHeight)
        .background(palette.chromeBackground)
    }

    private var translateMenuButton: some View {
        let isTranslating = viewModel.activeTab.isTranslating
        let isTranslated = viewModel.activeTab.isPageTranslated

        return Menu {
            if isTranslated {
                Button {
                    viewModel.restoreOriginalPage()
                } label: {
                    Label("Ver idioma original", systemImage: "arrow.uturn.backward")
                }
                Divider()
            }

            ForEach(TranslationLanguage.allCases) { lang in
                Button {
                    viewModel.requestTranslateActivePage(to: lang)
                } label: {
                    if viewModel.activeTab.translatedLanguageName == lang.displayName {
                        Label("Traducido a \(lang.displayName)", systemImage: "checkmark")
                    } else {
                        Text("Traducir a \(lang.displayName)")
                    }
                }
            }
        } label: {
            ZStack {
                Image(systemName: isTranslated ? "character.bubble.fill" : "character.bubble")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(isTranslated ? palette.accent : palette.primaryText.opacity(0.88))
                    .opacity(isTranslating ? 0 : 1)

                ProgressView()
                    .scaleEffect(0.7)
                    .opacity(isTranslating ? 1 : 0)
            }
            .frame(width: buttonHitWidth, height: NovaMetrics.minTouchTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(isTranslating ? "Traduciendo página" : "Traducir página")
    }

    private var downloadsButton: some View {
        Button {
            viewModel.showDownloads = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: viewModel.activeTab.detectedVideoURLString != nil ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(
                        (downloadManager.activeDownloadsCount > 0 || viewModel.activeTab.detectedVideoURLString != nil)
                            ? palette.accent
                            : palette.primaryText.opacity(0.88)
                    )
                    .frame(width: buttonHitWidth, height: NovaMetrics.minTouchTarget)

                if downloadManager.activeDownloadsCount > 0 {
                    Text("\(downloadManager.activeDownloadsCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(palette.accent)
                        .clipShape(Capsule())
                        .offset(x: -4, y: 6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Descargas")
    }

    private var shieldIconName: String {
        if !viewModel.settings.adBlockerEnabled {
            return "shield.slash"
        }
        return viewModel.isCurrentSiteWhitelisted ? "shield.lefthalf.filled" : "checkmark.shield.fill"
    }

    private var shieldColor: Color {
        if !viewModel.settings.adBlockerEnabled {
            return palette.secondaryText
        }
        return viewModel.isCurrentSiteWhitelisted ? palette.shieldPaused : palette.shieldActive
    }
}

private struct SiteInfoPopoverView: View {
    @ObservedObject var viewModel: BrowserViewModel
    let palette: NovaPalette

    private var isHTTPS: Bool {
        viewModel.activeTab.currentURL?.scheme?.lowercased() == "https"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: isHTTPS ? "lock.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(isHTTPS ? palette.shieldActive : palette.shieldPaused)

                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.activeTab.currentHost ?? "Sitio actual")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(palette.primaryText)
                        .lineLimit(1)

                    Text(isHTTPS ? "Conexión cifrada (HTTPS)" : "Conexión HTTP sin cifrado")
                        .font(.system(size: 12))
                        .foregroundColor(isHTTPS ? palette.secondaryText : palette.shieldPaused)
                }
                Spacer()
            }

            if !isHTTPS {
                Text("No introduzcas contraseñas ni datos sensibles en este sitio si no admite HTTPS.")
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Button {
                viewModel.showSiteInfoPopover = false
                viewModel.toggleDesktopMode()
            } label: {
                Label(
                    viewModel.activeTab.isDesktopMode ? "Cambiar a versión iPad" : "Solicitar versión de escritorio",
                    systemImage: viewModel.activeTab.isDesktopMode ? "ipad" : "desktopcomputer"
                )
                .font(.system(size: 13.5, weight: .medium))
            }

            Button {
                viewModel.showSiteInfoPopover = false
                viewModel.copyPageDiagnostics()
            } label: {
                Label("Copiar diagnóstico de página", systemImage: "doc.on.clipboard")
                    .font(.system(size: 13.5, weight: .medium))
            }

            Button(role: .destructive) {
                viewModel.showSiteInfoPopover = false
                viewModel.clearDataForActiveSite()
            } label: {
                Label("Borrar cookies y datos de este sitio", systemImage: "trash")
                    .font(.system(size: 13.5, weight: .medium))
            }
        }
        .padding(18)
        .frame(width: 310)
    }
}

private struct ToolbarIconButton: View {
    let systemName: String
    let accessibilityLabel: String
    let isEnabled: Bool
    var tintOverride: Color? = nil
    var width: CGFloat = NovaMetrics.minTouchTarget
    let palette: NovaPalette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(
                    isEnabled
                        ? (tintOverride ?? palette.primaryText.opacity(0.88))
                        : palette.secondaryText.opacity(0.35)
                )
                .frame(width: width, height: NovaMetrics.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
    }
}
