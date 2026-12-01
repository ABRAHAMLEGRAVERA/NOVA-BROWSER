import SwiftUI

struct MainBrowserView: View {
    @ObservedObject var viewModel: BrowserViewModel
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isAddressFocused: Bool

    private var effectiveColorScheme: ColorScheme {
        switch viewModel.settings.appearanceMode {
        case .automatic: return systemColorScheme
        case .light: return .light
        case .dark: return .dark
        }
    }

    private var palette: NovaPalette {
        NovaPalette.resolve(
            colorScheme: effectiveColorScheme,
            isIncognito: viewModel.activeTab.isIncognito
        )
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                TopToolbarView(
                    viewModel: viewModel,
                    downloadManager: viewModel.downloadManager,
                    palette: palette,
                    viewportWidth: geo.size.width,
                    isAddressFocused: $isAddressFocused
                )

                // Discrete 2pt loading progress bar
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(palette.border.opacity(0.4))
                        .frame(height: 2)

                    if viewModel.activeTab.isLoading {
                        Rectangle()
                            .fill(palette.accent)
                            .frame(
                                width: max(24, geo.size.width * CGFloat(viewModel.activeTab.estimatedProgress)),
                                height: 2
                            )
                    }
                }

                // Main Viewport
                ZStack(alignment: .top) {
                    if viewModel.activeTab.isStartPage {
                        StartPageView(
                            viewModel: viewModel,
                            palette: palette,
                            isIncognito: viewModel.activeTab.isIncognito
                        )
                    } else {
                        WebViewRepresentable(viewModel: viewModel, tab: viewModel.activeTab)
                            .background(palette.canvasBackground)
                    }

                    if let errorMsg = viewModel.activeTab.errorMessage, !viewModel.activeTab.isStartPage {
                        ConnectionErrorView(
                            errorMessage: errorMsg,
                            failedURL: viewModel.activeTab.failedURLString,
                            palette: palette,
                            canGoBack: viewModel.activeTab.canGoBack,
                            onRetry: { viewModel.reloadOrStop() },
                            onBack: { viewModel.goBack() },
                            onHome: { viewModel.goHome() }
                        )
                    } else if let httpCandidate = viewModel.activeTab.httpFallbackCandidateURLString, !viewModel.activeTab.isStartPage {
                        httpFallbackWarningOverlay(candidateURLString: httpCandidate)
                    }

                    // Non-intrusive Blank Page Recovery Banner
                    if viewModel.activeTab.blankPageSuspected && !viewModel.activeTab.isStartPage && viewModel.activeTab.errorMessage == nil {
                        blankPageBanner
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                    }

                    // Active Translation Status Pill
                    if (viewModel.activeTab.isTranslating || viewModel.activeTab.isPageTranslated) && !viewModel.activeTab.isStartPage {
                        translationBanner
                            .padding(.top, viewModel.activeTab.blankPageSuspected ? 64 : 8)
                    }

                    // Save Password Prompt Card
                    if let pending = viewModel.activeTab.pendingCredentialSave, !viewModel.activeTab.isStartPage {
                        saveCredentialBanner(pending)
                            .padding(.horizontal, 16)
                            .padding(.top, (viewModel.activeTab.isPageTranslated || viewModel.activeTab.isTranslating) ? 54 : 10)
                    }

                    if isAddressFocused {
                        Color.black.opacity(0.18)
                            .ignoresSafeArea()
                            .onTapGesture {
                                isAddressFocused = false
                            }

                        AddressSuggestionsView(viewModel: viewModel, palette: palette)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                    }

                    if let toast = viewModel.toastMessage {
                        VStack {
                            Spacer()
                            Text(toast)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(Color.black.opacity(0.84))
                                .clipShape(Capsule())
                                .padding(.bottom, 24)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.canvasBackground)
        }
        .preferredColorScheme(viewModel.resolvedColorScheme)
        .background(keyboardShortcutsLayer)
        .onChange(of: viewModel.focusAddressBarTrigger) { _ in
            isAddressFocused = true
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .background:
                viewModel.handleAppDidEnterBackground()
            case .inactive:
                viewModel.handleAppWillResignActive()
            case .active:
                viewModel.handleAppDidBecomeActive()
            @unknown default:
                break
            }
        }
        .sheet(isPresented: $viewModel.showTabSwitcher) {
            TabSwitcherView(viewModel: viewModel, palette: palette)
                .preferredColorScheme(viewModel.resolvedColorScheme)
        }
        .sheet(isPresented: $viewModel.showLibrary) {
            LibrarySheetView(viewModel: viewModel)
                .preferredColorScheme(viewModel.resolvedColorScheme)
        }
        .sheet(isPresented: $viewModel.showPasswords) {
            PasswordsSheetView(viewModel: viewModel, passwordStore: viewModel.passwordStore)
                .preferredColorScheme(viewModel.resolvedColorScheme)
        }
        .sheet(isPresented: $viewModel.showDownloads) {
            DownloadsSheetView(viewModel: viewModel, downloadManager: viewModel.downloadManager)
                .preferredColorScheme(viewModel.resolvedColorScheme)
        }
        .sheet(isPresented: $viewModel.showSettings) {
            SettingsView(viewModel: viewModel)
                .preferredColorScheme(viewModel.resolvedColorScheme)
        }
        .sheet(isPresented: $viewModel.showShortcutEditor) {
            ShortcutEditorSheet(shortcut: viewModel.editingShortcut) { id, title, urlString, colorHex in
                viewModel.saveShortcut(id: id, title: title, urlString: urlString, colorHex: colorHex)
            }
            .preferredColorScheme(viewModel.resolvedColorScheme)
        }
        .sheet(isPresented: $viewModel.showShareSheet) {
            if let fileURL = viewModel.shareFileURL {
                ShareSheetView(activityItems: [fileURL])
            } else if let url = viewModel.activeTab.currentURL {
                ShareSheetView(activityItems: [url])
            }
        }
        .sheet(item: $viewModel.activePopupSession, onDismiss: {
            viewModel.handlePopupSheetDismissed()
        }) { session in
            WebPopupSheetView(session: session, onClose: {
                viewModel.closePopupSession()
            })
            .preferredColorScheme(viewModel.resolvedColorScheme)
        }
        .alert(item: activeBrowserAlertBinding) { alertType in
            switch alertType {
            case .translationPrivacy:
                return Alert(
                    title: Text("Traducir con Google Translate"),
                    message: Text("El texto visible de esta página se enviará al servicio externo de Google Translate para mostrarlo en el idioma seleccionado."),
                    primaryButton: .default(Text("Traducir página")) {
                        viewModel.confirmTranslationPrivacyAndTranslate()
                    },
                    secondaryButton: .cancel(Text("Cancelar")) {
                        viewModel.pendingTranslationLanguage = nil
                    }
                )
            case .systemBrowserSignIn:
                return Alert(
                    title: Text("Inicio de sesión restringido en WebView"),
                    message: Text(viewModel.systemBrowserSignInAlertMessage),
                    primaryButton: .default(Text("Abrir en Safari")) {
                        viewModel.openPendingSignInInSafari()
                    },
                    secondaryButton: .cancel(Text("Cancelar")) {
                        viewModel.pendingSystemBrowserSignInURL = nil
                    }
                )
            }
        }
    }

    private enum BrowserAlertType: Identifiable {
        case translationPrivacy
        case systemBrowserSignIn

        var id: Int {
            switch self {
            case .translationPrivacy: return 1
            case .systemBrowserSignIn: return 2
            }
        }
    }

    private var activeBrowserAlertBinding: Binding<BrowserAlertType?> {
        Binding(
            get: {
                if viewModel.pendingSystemBrowserSignInURL != nil {
                    return .systemBrowserSignIn
                }
                if viewModel.pendingTranslationLanguage != nil {
                    return .translationPrivacy
                }
                return nil
            },
            set: { newValue in
                if newValue == nil {
                    viewModel.pendingSystemBrowserSignInURL = nil
                    viewModel.pendingTranslationLanguage = nil
                }
            }
        )
    }

    private func httpFallbackWarningOverlay(candidateURLString: String) -> some View {
        VStack(spacing: 18) {
            Spacer()

            ZStack {
                Circle()
                    .fill(palette.shieldPaused.opacity(0.16))
                    .frame(width: 68, height: 68)

                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(palette.shieldPaused)
            }

            VStack(spacing: 6) {
                Text("Este sitio no admite HTTPS")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(palette.primaryText)

                Text(candidateURLString)
                    .font(.system(size: 12))
                    .foregroundColor(palette.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Text("NOVA intentó abrir este sitio mediante una conexión cifrada (HTTPS), pero el servidor no respondió. Continuar mediante HTTP enviará los datos sin cifrado.")
                    .font(.system(size: 13.5))
                    .foregroundColor(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
            }
            .frame(maxWidth: 460)

            HStack(spacing: 12) {
                if viewModel.activeTab.canGoBack {
                    Button {
                        viewModel.goBack()
                    } label: {
                        Label("Volver atrás", systemImage: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(palette.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: NovaMetrics.smallCornerRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    viewModel.goHome()
                } label: {
                    Label("Inicio", systemImage: "house")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(palette.subtleFill)
                        .foregroundColor(palette.primaryText)
                        .clipShape(RoundedRectangle(cornerRadius: NovaMetrics.smallCornerRadius, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.proceedWithoutHTTPSEncryption()
                } label: {
                    Text("Continuar sin cifrar")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(palette.shieldPaused.opacity(0.18))
                        .foregroundColor(palette.shieldPaused)
                        .clipShape(RoundedRectangle(cornerRadius: NovaMetrics.smallCornerRadius, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvasBackground)
    }

    private var blankPageBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 16))
                .foregroundColor(palette.shieldPaused)

            Text("Esta página parece estar en blanco.")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(palette.primaryText)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button("Recargar") {
                viewModel.retryBlankPage(withoutBlocker: false)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(palette.accent)
            .buttonStyle(.plain)

            if viewModel.settings.adBlockerEnabled && !viewModel.isCurrentSiteWhitelisted {
                Button("Sin bloqueador") {
                    viewModel.retryBlankPage(withoutBlocker: true)
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.accent)
                .foregroundColor(.white)
                .clipShape(Capsule())
                .buttonStyle(.plain)
            }

            Button {
                viewModel.handleBlankPageWatchdog(tabID: viewModel.activeTabID, isSuspectedBlank: false)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(palette.secondaryText)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cerrar aviso")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 620)
        .background(palette.chromeBackground)
        .overlay(
            RoundedRectangle(cornerRadius: NovaMetrics.cardCornerRadius, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: NovaMetrics.cardCornerRadius, style: .continuous))
        .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 3)
    }

    private var translationBanner: some View {
        HStack(spacing: 10) {
            if viewModel.activeTab.isTranslating {
                ProgressView()
                    .scaleEffect(0.75)
                Text("Traduciendo página...")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(palette.primaryText)
            } else if let langName = viewModel.activeTab.translatedLanguageName {
                Image(systemName: "character.bubble.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.accent)
                Text("Traducido a \(langName)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(palette.primaryText)
                Button("Ver original") {
                    viewModel.restoreOriginalPage()
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(palette.accent)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(palette.chromeBackground)
        .overlay(
            Capsule()
                .stroke(palette.border, lineWidth: 0.8)
        )
        .clipShape(Capsule())
        .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 3)
    }

    private func saveCredentialBanner(_ pending: PendingCredentialSave) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(palette.accent.opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: "key.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(palette.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("¿Guardar contraseña para \(pending.domain)?")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.primaryText)
                    .lineLimit(1)
                Text(pending.username)
                    .font(.system(size: 12))
                    .foregroundColor(palette.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("Ahora no") {
                viewModel.dismissPendingCredential()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(palette.secondaryText)
            .buttonStyle(.plain)

            Button("Guardar") {
                viewModel.savePendingCredential()
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.accent)
            .foregroundColor(.white)
            .clipShape(Capsule())
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: 520)
        .background(palette.chromeBackground)
        .overlay(
            RoundedRectangle(cornerRadius: NovaMetrics.cardCornerRadius, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: NovaMetrics.cardCornerRadius, style: .continuous))
        .shadow(color: Color.black.opacity(0.22), radius: 10, x: 0, y: 4)
    }

    private var keyboardShortcutsLayer: some View {
        Group {
            Button("") { isAddressFocused = true }
                .keyboardShortcut("l", modifiers: .command)
            Button("") { viewModel.createNewTab(isIncognito: viewModel.activeTab.isIncognito) }
                .keyboardShortcut("t", modifiers: .command)
            Button("") { viewModel.closeTab(viewModel.activeTabID) }
                .keyboardShortcut("w", modifiers: .command)
            Button("") { viewModel.reopenLastClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
    }
}

private struct WebPopupSheetView: View {
    @ObservedObject var session: WebPopupSession
    let onClose: () -> Void

    var body: some View {
        NavigationView {
            PopupWebViewRepresentable(webView: session.webView)
                .navigationTitle(session.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        if session.isLoading {
                            ProgressView()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Cerrar") {
                            onClose()
                        }
                    }
                }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}
