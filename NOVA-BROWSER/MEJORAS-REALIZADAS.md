# MEJORAS REALIZADAS — Brisavio v1.4.0 (build 14) para iPad Air 2 / iPadOS 15.8.9

Este documento registra todas las mejoras, correcciones y unificaciones aplicadas sobre el proyecto Xcode (esquema interno `NOVABrowser`, identificador `com.novabrowser.ipad`) para consolidar el rebranding y la auditoría integral hacia **Brisavio** en **iPad Air 2 (arm64 / A8X / 2 GB RAM, iPadOS 15.8.9, Swift 5.0)**.

---

## 1. Archivos añadidos y actualizados en esta versión (v1.4.0 / build 14)

- **Añadidos**:
  - `NOVABrowser/Core/AppIdentity.swift` (registrado en `NOVABrowser.xcodeproj/project.pbxproj`).
  - `scripts/bump_build.sh` (script de incremento automático de `CURRENT_PROJECT_VERSION` y `MARKETING_VERSION`).
  - Conjunto completo de iconos 3D en `NOVABrowser/Assets.xcassets/AppIcon.appiconset/*.png` (15 tamaños PNG RGB opacos sin canal alfa).
- **Actualizados**:
  - `NOVABrowser.xcodeproj/project.pbxproj` (`MARKETING_VERSION = 1.4.0`, `CURRENT_PROJECT_VERSION = 14`, registro de `AppIdentity.swift`).
  - `NOVABrowser/Info.plist` (`CFBundleDisplayName = Brisavio`, `$(MARKETING_VERSION)`, `$(CURRENT_PROJECT_VERSION)`, descripciones de permisos con marca Brisavio).
  - `NOVABrowser/Base.lproj/LaunchScreen.storyboard` (etiqueta de lanzamiento `Brisavio`).
  - `NOVABrowser/Core/BrowserIdentity.swift`, `NOVABrowser/Core/FilterListParser.swift`, `NOVABrowser/Core/AdBlockerEngine.swift`.
  - `NOVABrowser/WebKit/WebViewPool.swift`, `NOVABrowser/WebKit/WebViewRepresentable.swift`.
  - `NOVABrowser/Storage/DownloadManager.swift`, `NOVABrowser/Storage/NovaDiagnosticsLogger.swift`.
  - `NOVABrowser/Models/BrowserModels.swift`, `NOVABrowser/Models/AdBlockModels.swift`.
  - `NOVABrowser/ViewModels/BrowserViewModel.swift`.
  - `NOVABrowser/Views/Theme/NovaTheme.swift`, `NOVABrowser/Views/Browser/TopToolbarView.swift`, `NOVABrowser/Views/Browser/MainBrowserView.swift`, `NOVABrowser/Views/Browser/AdBlockerPopoverView.swift`, `NOVABrowser/Views/StartPage/StartPageView.swift`, `NOVABrowser/Views/Tabs/TabSwitcherView.swift`, `NOVABrowser/Views/Downloads/DownloadsSheetView.swift`, `NOVABrowser/Views/Library/PasswordsSheetView.swift`, `NOVABrowser/Views/Settings/SettingsView.swift`.
  - `NOVABrowserTests/NOVABrowserTests.swift`, `codemagic.yaml`, `README.md`.

---

## 2. Resumen técnico de la auditoría aplicada

1. **Identidad unificada y versionado real (`AppIdentity.swift`, `Info.plist`, `project.pbxproj`, `scripts/bump_build.sh`)**:
   - Eliminada la desincronización entre `1.0.0 (1)` y cadenas literales `NOVA Browser` en Ajustes, Descargas, Portada, Alertas, Diagnósticos (`log.txt`), `User-Agent` del actualizador de filtros y `LaunchScreen.storyboard`.
   - Conservados `PRODUCT_BUNDLE_IDENTIFIER = com.novabrowser.ipad`, el esquema `NOVABrowser` y las rutas internas de almacenamiento (`NOVABrowser` en `Application Support`/`Caches` y Keychain `com.novabrowser.ipad.credentials`) para evitar pérdida de datos en actualizaciones y mantener compatibilidad con CodeMagic.
2. **Aislamiento de OAuth, ChatGPT/OpenAI, Turnstile y Google Drive (`BrowserIdentity.swift`, `FilterListParser.swift`, `AdBlockerEngine.swift`, `WebViewPool.swift`, `WebViewRepresentable.swift`)**:
   - Añadido `BrowserIdentity.isSensitiveAuthOrAIHost(_:)` y acotadas las reglas `ignore-previous-rules` a dominios/subdominios específicos (`challenges.cloudflare.com`, `turnstile.cloudflare.com`, `api.openai.com`, `chat.openai.com`, `chatgpt.com`, `oaistatic.com`, `oaiusercontent.com`, `drive.google.com`, `docs.google.com`, etc.) sin abrir dominios raíz amplios.
   - Evitada la sobreescritura de prototipos (`URL.createObjectURL`, `URL.revokeObjectURL`, `HTMLAnchorElement.prototype.click`, `Document.prototype.fullscreenEnabled`, `Element.prototype.requestFullscreen`) en hosts sensibles o contextos de popup/auth (incluyendo popups donde `COOP: same-origin` limpia `window.opener`).
   - Corregida la carrera de cierre prematuro en popups mediante `PopupWebViewDelegate.isClosed` y evitado recargar solicitudes `POST` en fallbacks de `createWebViewWith`.
3. **Alineación en Google Search vertical y barra superior en Split View (`WebViewPool.swift`, `TopToolbarView.swift`)**:
   - Inyectada hoja CSS scoped exclusivamente a Google Search bajo `@media (max-width: 920px)` (excluyendo Drive, Docs, Accounts y vistas horizontales).
   - Añadido breakpoint `isUltraNarrowSplit` (`< 430 pt`), `layoutPriority(2)` en el grupo `[ N ]` / `+` / `...` y traslado automático de controles PiP / pantalla completa al menú `...` cuando el ancho es reducido.
4. **Cierre atómico por lotes, exclusión de iconos al traducir y limpieza en `pagehide` (`BrowserViewModel.swift`, `WebViewPool.swift`, `DownloadManager.swift`)**:
   - `closeTabs(_:)` procesa todas las pestañas en una sola pasada atómica (archivo único de undo, limpieza de traducciones/errores/runtimes y una sola persistencia/toast).
   - El traductor excluye `[aria-hidden="true"]`, `.material-icons`, `.material-symbols-outlined`, `.material-symbols-rounded`, `.fa`, `.fas`, `.far`, `.fab` y `svg`.
   - Añadido listener `pagehide` para desconectar observadores y temporizadores activos al abandonar la página.
   - `DownloadManager` verifica espacio libre en disco (`availableDiskSpaceBytes` / `hasSufficientDiskSpace`) antes de iniciar descargas `blob:` o multihilo.

---

## 3. Estado de verificación

- **Comprobado en entorno Linux**: sintaxis JS (`node --check`), paridad 1:1 entre archivos Swift/recursos en disco y `project.pbxproj`, ausencia de APIs iOS 16+, validez XML de `Info.plist` / `LaunchScreen.storyboard`, validez JSON y ausencia de disyunciones `|` en `default_blocklist.json`, y formato RGB opaco de los 15 PNG de `AppIcon.appiconset`.
- **No verificable sin macOS / iPad físico**: compilación con `xcodebuild`, ejecución de `NOVABrowserTests` y pruebas reales en iPad Air 2 (iPadOS 15.8.9).
