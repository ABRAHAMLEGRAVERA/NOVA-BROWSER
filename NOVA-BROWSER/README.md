# Brisavio (iPadOS 15.0+ / iPad Air 2)

Navegador web nativo para iPad desarrollado en **Swift** y **SwiftUI** sobre **WKWebView**, optimizado específicamente para el hardware del **iPad Air 2 (iPadOS 15.8.9, chip A8X arm64, 2 GB de RAM, pantalla de 9,7")**.

> **Nota sobre compatibilidad de firma y actualización:** la app visible se llama **Brisavio** (versión **1.4.0**, build **14**), manteniendo el identificador interno histórico `com.novabrowser.ipad` y el esquema `NOVABrowser` para conservar contraseñas del Llavero, pestañas, marcadores y perfiles existentes de CodeMagic.

## Características principales

- **Identidad unificada y versionado real (`AppIdentity.swift` + `scripts/bump_build.sh`)**: `CFBundleDisplayName` = `Brisavio`, versión `1.4.0` (`14`) enlazada con `$(MARKETING_VERSION)` y `$(CURRENT_PROJECT_VERSION)` en `Info.plist`, logotipo 3D en todas las resoluciones de `AppIcon.appiconset` (PNG RGB opacos sin canal alfa) y `BrisavioEmblemView` en la página de inicio y pantalla de arranque (`LaunchScreen.storyboard`).
- **Diseño adaptable para iPad y Split View (`TopToolbarView.swift`)**: barra superior con indicador de seguridad (`No seguro` siempre visible en HTTP), botones de navegación y pestañas (`[ N ]`, `+`, `...`) con `layoutPriority(2)` y soporte para Split View ultraestrecho (`< 430 pt`) moviendo PiP y pantalla completa de vídeo al menú `...` cuando falta espacio.
- **Compatibilidad WebKit 15, OAuth/ChatGPT y alineación en Google Search (`WebViewPool.swift`, `WebViewRepresentable.swift`, `BrowserIdentity.swift`)**:
  - Aislamiento estricto de prototipos (`URL.createObjectURL`, `URL.revokeObjectURL`, `HTMLAnchorElement.prototype.click`, `Document.prototype.fullscreenEnabled` y `Element.prototype.requestFullscreen`) en flujos OAuth/popups (incluyendo contextos con `COOP: same-origin`), Turnstile/reCAPTCHA, ChatGPT/OpenAI y Google Drive/Docs.
  - Cierre de popups protegido frente a carreras asíncronas (`PopupWebViewDelegate.isClosed`) y detección ampliada de errores JS modernos incompatibles con WebKit 15 (`globalThis`, `replaceAll`, `AbortSignal.timeout`, `Promise.withResolvers`, lookbehind) con acceso directo **"Abrir en Safari"**.
  - Regla CSS acotada exclusivamente a **Google Search** bajo `@media (max-width: 920px)` para centrar y contener los resultados en vertical/Split View sin alterar Google Drive, Docs, Accounts ni el modo horizontal.
- **Traductor seguro, limpieza de memoria y cierre por lotes (`BrowserViewModel.swift`, `WebViewPool.swift`)**:
  - Traductor que excluye iconos tipográficos (`.material-icons`, `.material-symbols-*`, `.fa*`, `[aria-hidden="true"]`, `svg`) y cancela tareas al cambiar o cerrar pestañas.
  - Limpieza automática de `setInterval`, `setTimeout` y `MutationObserver` en `pagehide`.
  - `closeTabs(_:)` atómico en una sola pasada para selección múltiple en `TabSwitcherView`.
- **Descargas seguras y diagnósticos (`DownloadManager.swift`, `NovaDiagnosticsLogger.swift`)**:
  - Comprobación previa de espacio libre en disco antes de descargar blobs o archivos multihilo.
  - Exportación de `log.txt` con identidad y compilación reales de **Brisavio**, redacción de consultas/fragmentos/pestañas privadas, breadcrumbs y métricas MetricKit.

## Cómo compilar en CodeMagic o Xcode

1. Sube el contenido de la carpeta `NOVA-BROWSER` a la raíz de tu repositorio en GitHub (donde queden `codemagic.yaml`, `NOVABrowser.xcodeproj`, `scripts/` y `NOVABrowser/`).
2. Para incrementar compilación/versión antes de subir una nueva entrega, ejecuta `./scripts/bump_build.sh`.
3. En Xcode o CodeMagic selecciona el proyecto `NOVABrowser.xcodeproj` y el esquema `NOVABrowser`.
4. **Pendiente de compilación y prueba en macOS / iPad físico**: al desarrollarse y empaquetarse desde Linux, la compilación con `xcodebuild`, la suite `NOVABrowserTests` y las pruebas reales sobre iPad Air 2 (iPadOS 15.8.9) requieren ejecutarse en Xcode / CodeMagic y dispositivo físico.
