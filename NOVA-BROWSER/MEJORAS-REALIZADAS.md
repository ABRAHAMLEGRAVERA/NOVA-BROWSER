# MEJORAS REALIZADAS — NOVA Browser (Plan P0 / P1 / P2 para iPad Air 2 / iPadOS 15.8.9)

Este documento resume la refactorización técnica completa aplicada al proyecto Xcode **NOVA Browser** siguiendo los criterios de compatibilidad estricta con **iPad Air 2 (arm64 / A8X / 2 GB RAM)**, **iPadOS 15.8.9 (`IPHONEOS_DEPLOYMENT_TARGET = 15.0`)**, **Swift 5.0** y **CodeMagic (`xcode: latest`)**.

---

## 1. Archivos añadidos, eliminados y modificados

- **Añadidos** (registrados en `NOVABrowser.xcodeproj/project.pbxproj`):
  - `NOVABrowser/Core/BrowserIdentity.swift`
  - `NOVABrowser/WebKit/TabSnapshotStore.swift`
- **Eliminados** (retirado de disco y de `project.pbxproj`):
  - `NOVABrowser/Views/Browser/TabStripView.swift`
- **Modificados**:
  - `NOVABrowser/Info.plist`
  - `NOVABrowser/App/AppDelegate.swift`
  - `NOVABrowser/Models/BrowserModels.swift`
  - `NOVABrowser/Core/BrowserIdentity.swift`
  - `NOVABrowser/Core/FilterListParser.swift`
  - `NOVABrowser/Core/AdBlockerEngine.swift`
  - `NOVABrowser/Core/PageTranslatorService.swift`
  - `NOVABrowser/Storage/PrivacyDataManager.swift`
  - `NOVABrowser/Storage/DownloadManager.swift`
  - `NOVABrowser/WebKit/TabSnapshotStore.swift`
  - `NOVABrowser/WebKit/WebViewPool.swift`
  - `NOVABrowser/WebKit/WebViewRepresentable.swift`
  - `NOVABrowser/ViewModels/BrowserViewModel.swift`
  - `NOVABrowser/Views/Theme/NovaTheme.swift`
  - `NOVABrowser/Views/Tabs/TabSwitcherView.swift`
  - `NOVABrowser/Views/Browser/MainBrowserView.swift`
  - `NOVABrowser/Views/Browser/TopToolbarView.swift`
  - `NOVABrowser/Views/Browser/ConnectionErrorView.swift`
  - `NOVABrowser/Views/Downloads/DownloadsSheetView.swift`
  - `NOVABrowser/Views/Settings/SettingsView.swift`
  - `NOVABrowserTests/NOVABrowserTests.swift`
  - `README.md` y `MEJORAS-REALIZADAS.md`

---

## 2. Prioridad P0 — Autenticación Google/OAuth, Identidad WebKit, ATS y HTTPS

- **User-Agent honesto medido en runtime (`BrowserIdentity.swift`, `AppDelegate.swift`)**:
  - Eliminada cualquier suplantación `CriOS` o versión falsa; al iniciar se mide `navigator.userAgent` en WebKit mediante `probeSystemUserAgentIfNeeded()` y se conserva `Version/<osVersion> Safari/605.1.15` (omitiendo `Mobile/` para preservar controles tablet/escritorio en YouTube).
- **Popups OAuth síncronos y alerta diferida (`WebViewRepresentable.swift`, `BrowserViewModel.swift`, `MainBrowserView.swift`)**:
  - `createWebViewWith` crea `PopupWebViewDelegate` y asigna `navigationDelegate`/`uiDelegate` de forma síncrona antes de devolver el `WKWebView`, preservando `window.opener`, `postMessage()` y `window.close()`.
  - `PopupWebViewDelegate` maneja `didCommit`, descargas sin cerrar popups interactivos, `webViewWebContentProcessDidTerminate` y alertas JS nativas. Si Google/OAuth rechaza el WebView embebido dentro del popup, se difiere el aviso (`queueSystemBrowserSignInAfterPopupDismiss`) hasta que SwiftUI cierra el modal (`onDismiss`) para mostrar **"Abrir en Safari"** sin conflictos de presentación.
- **Separación estricta de hosts y reglas ATS (`BrowserIdentity.swift`, `AdBlockerEngine.swift`, `FilterListParser.swift`, `Info.plist`)**:
  - Separados `loginHosts` (estrictos de autenticación) de `essentialServiceHosts` (`drive.google.com`, `docs.google.com`, `gstatic.com`, etc.), eliminando exenciones amplias (`facebook.com`, `paypal.com`, `github.com`, `gstatic.com`) del filtro rápido de rastreadores.
  - `Info.plist` añade permisos en español (`NSCameraUsageDescription`, `NSMicrophoneUsageDescription`, `NSLocationWhenInUseUsageDescription`, `NSPhotoLibraryAddUsageDescription`) y documenta `NSAllowsArbitraryLoadsInWebContent = true` solo para navegación web abierta.
- **Actualización HTTPS sin degradación TLS (`BrowserIdentity.swift`, `WebViewRepresentable.swift`, `MainBrowserView.swift`, `TopToolbarView.swift`)**:
  - `HTTPSUpgradePolicy` nunca degrada errores TLS o de certificado (`-1200 ... -1206`) a HTTP. Solo ante fallo de conexión o timeout se ofrece pantalla intermedia explícita (**"Este sitio no admite HTTPS"** / **"Continuar sin cifrar"**) y `TopToolbarView` muestra siempre el indicador **"No seguro"** en páginas HTTP incluso en Split View estrecho.
- **Eliminación de respaldo inseguro de cookies en `UserDefaults` (`PrivacyDataManager.swift`)**:
  - Eliminados respaldos manuales; se purgan restos previos al iniciar (`purgeLegacyCookieBackup()`) y se confía exclusivamente en `WKHTTPCookieStore` nativo.

---

## 3. Prioridad P1 — Layout WebKit, Descargas en Segundo Plano, YouTube y Recuperación

- **Diagnóstico real para desplazamiento horizontal (`BrowserViewModel.swift`, `WebViewPool.swift`)**:
  - Enriquecido `copyPageDiagnostics()` con `effectiveUserAgent`, `wkWebViewFrame`, `contentOffset`, `adjustedContentInset`, `safeAreaInsets`, `scrollX` y `scrollY`. **Pendiente de datos en iPad** para cualquier ajuste específico sobre Google Search tras capturar un JSON real en el iPad Air 2.
- **Descargas en segundo plano y `blob:` (`DownloadManager.swift`, `WebViewPool.swift`, `AppDelegate.swift`, `DownloadsSheetView.swift`)**:
  - `URLSessionDownloadTask` persiste `taskDescription = id.uuidString` y `DownloadManager` ejecuta `reconnectBackgroundTasks()` al arrancar, rescatando archivos completados en segundo plano (`completeRecoveredBackgroundFile`) aunque el mapa en memoria se haya reiniciado.
  - `AppDelegate` protege `backgroundSessionCompletionHandlers` con `NSLock`. En `prepareForBackgroundExecution()`, solo los trabajos multihilo segmentados se pausan limpiamente al vencer los ~30 s para preservar sus segmentos, mientras la descarga `URLSession` de flujo único continúa en segundo plano (aclarado explícitamente en `DownloadsSheetView.swift`).
  - Soporta `URL.createObjectURL`, `URL.revokeObjectURL` diferido y `HTMLAnchorElement.prototype.click` para streaming `blob:` por bloques de `512 KB` (hasta `150 MB`) + confirmación acotada en `drive.google.com` / `drive.usercontent.google.com`.
- **Vídeo, Shorts y recuperación tras segundo plano (`WebViewPool.swift`, `BrowserViewModel.swift`)**:
  - Captura los vídeos que estaban reproduciéndose antes de pasar a inactivo (`__novaCapturePlayingVideos`) para reanudar únicamente esos al volver, llamando `load()` solo cuando `readyState === 0 && error`.
  - Eliminados polyfills redundantes de iOS 15.4+; en Shorts un `MutationObserver` vigila `ytp-autohide` manteniendo visibles los controles y botón `×`.

---

## 4. Prioridad P2 — Gestor de Pestañas, Configuración y Pruebas

- **Gestor `TabSwitcherView` y reordenamiento (`TabSwitcherView.swift`, `BrowserViewModel.swift`)**:
  - Corregido `moveTab(_:before:)` para permitir avanzar 1 posición (`min(targetIndex, tabs.count)`). Eliminado `.contextMenu` en tarjetas arrastrables en favor de un botón `Menu` en cabecera con áreas táctiles >= 44 pt.
  - `TabSnapshotStore.swift` incluye `import Combine` requerido para `ObservableObject`/`@Published`, y eliminado el código muerto `BrowserTab.isPopupWindow` y `adoptPopupRuntime`.

---

## 5. Qué se verificó aquí vs qué requiere macOS / iPad físico

- **Verificado estáticamente en entorno Linux**:
  - Paridad completa de archivos `.swift` entre disco y `NOVABrowser.xcodeproj/project.pbxproj` (sin huérfanos ni referencias rotas).
  - Comprobación de imports (`UIKit`, `Combine`), ausencia de APIs iOS 16+ (`NavigationStack`, `.scrollContentBackground`, `.presentationDetents`, `ShareLink`, `.toolbarBackground`, `AnyLayout`, `assumeIsolated`, `.ultraThinMaterial`), y ausencia de `CriOS`, `isPopupWindow`, `adoptPopupRuntime` y `TabStripView`.
  - Validación sintáctica JavaScript (`node --check`) de todos los scripts embebidos en `WebViewPool.swift` y `WebViewRepresentable.swift`, y validación XML/JSON de `Info.plist` y `default_blocklist.json`.
- **Pendiente de prueba en iPad (CodeMagic + iPad Air 2 iPadOS 15.8.9)**:
  - Compilación real en Xcode / CodeMagic y ejecución de `NOVABrowserTests`.
  - Prueba interactiva en hardware real de Google Sign-In, descarga de archivo grande en Google Drive, fluidez/parpadeo en YouTube Shorts + PiP, consumo de RAM en archivos `blob:` de ~100 MB y captura de diagnóstico en Google Search (`pendiente de datos en iPad`).

---

## 6. Ronda de Reparación y Auditoría Completa (5 Bugs + Botón `+` + Hardening iPadOS 15)

1. **Botón `X` individual en `TabSwitcherView.swift`**:
   - Eliminado `onTapGesture` y `contentShape` del contenedor padre de la tarjeta y restringido `.onDrag` únicamente a la vista previa.
   - Los botones `Menu` y `X` quedan como hermanos independientes con área táctil >= `44 × 44 pt` para cerrar exclusivamente la pestaña seleccionada.
2. **YouTube (guardar vídeo en lista/playlist sin bloqueo ni crash)**:
   - Corregido en `WebViewPool.swift` el bug de `applyForceDarkMode` donde el filtro compartía la cadena `window.__novaDarkScript` y borraba accidentalmente el script principal de escudo/vídeo.
   - Restaurada la visibilidad e interacción de menús y modales nativos de YouTube (`ytd-masthead #end`, `#avatar-btn`, `tp-yt-paper-dialog`, `ytm-bottom-sheet-renderer`, `ytd-popup-container`), sustituyendo el bucle de reevaluación agresiva por `hasOpenYouTubeDialog()` y throttling de `2500 ms`.
   - Reemplazado el array ilimitado de `MutationObserver` en Shorts por limpieza de nodos desconectados y límite de `6` observadores.
   - En `WebViewPool.swift`, el script principal evita ejecutarse dentro de ventanas emergentes (`window.opener`).
3. **ChatGPT web y flujo OAuth (`BrowserIdentity.swift`, `FilterListParser.swift`, `WebViewPool.swift`, `WebViewRepresentable.swift`)**:
   - Añadidos `auth.openai.com`, `auth0.openai.com`, `auth0.com` a `loginHosts` y `chatgpt.com`, `chat.openai.com`, `openai.com`, `oaistatic.com`, `oaiusercontent.com`, `cloudflare.com`, `challenges.cloudflare.com`, `turnstile.cloudflare.com` a `essentialServiceHosts` y reglas `ignore-previous-rules` (sin disyunciones `|`).
   - Habilitado `javaScriptCanOpenWindowsAutomatically = true` (con filtrado de anuncios en `createWebViewWith`) para popups asíncronos, retención síncrona de `PopupWebViewDelegate` y manejo de errores/popups anidados en `PopupWebViewDelegate`.
   - Limitada la recarga automática tras `webViewWebContentProcessDidTerminate` a `1` reintento en `25 s`, mostrando `ConnectionErrorView` con acción explícita **"Abrir en Safari"** ante fallos repetidos, sin falsificar User-Agent ni relajar TLS.
4. **Traductor de páginas (`PageTranslatorService.swift`, `BrowserViewModel.swift`, `TopToolbarView.swift`, `MainBrowserView.swift`)**:
   - Corregida la codificación de parámetros mediante `URLComponents` + `URLQueryItem` (evita romper textos con `&`, `+`, `=`).
   - Añadido `TranslationOutcome`, límites (`600` nodos DOM / `8000` visitados), concurrencia acotada (`3` lotes simultáneos), timeouts (`12 s` / `24 s`), cancelación por pestaña (`translationTasks` + `translationTokens`), validación por URL y `WKWebView`, aplicación JS por lotes de `60` elementos con escape de `\u2028`/`\u2029` y etiqueta estable en el `Menu` del traductor.
5. **Retroceso de navegación (`BrowserViewModel.swift`, `WebViewPool.swift`, `WebViewRepresentable.swift`)**:
   - Protegido `WebViewRepresentable.updateUIView` para no recargar `tab.currentURL` sobre un `interactionState` restaurado (`didRestoreInteractionState` validado con `url != nil || backForwardList.currentItem != nil`).
   - `goBack()` y `goForward()` usan el `WKBackForwardList` real (restaurando runtime si fue evictado y saltando entradas `about:blank`), nunca llaman `reload()`, y sincronizan `canGoBack`/`canGoForward` en cambios SPA (`urlObservation`).
6. **Botón `+` en `TopToolbarView.swift` y auditoría de seguridad/estabilidad**:
   - Añadido el botón `+` junto al contador `[ N ]` para crear una pestaña normal con un toque manteniendo compatibilidad en ancho completo y Split View.
   - Unificados los `.alert` apilados en `MainBrowserView.swift` y `SettingsView.swift` con `.alert(item:)`.
   - Protegidos los diálogos JS y permisos multimedia de WebKit (`OnceBox` + `canPresent`) para garantizar que cada completion/decision handler se invoque una única vez sin excepciones de WebKit.
   - Eliminado `fatalError` en `ensureRuntime`, sustituidos accesos sin validar a `tabs[activeTabIndex]`, acotada la caché en memoria de `interactionState` a `12` entradas, sustituidos `FileHandle.write(_:)` por escritura con manejo de errores en `DownloadManager.swift`, y redactados query/fragment en `copyPageDiagnostics()` y `__novaCollectDiagnostics()`.

---

## 7. Revisión v4 (Fases 0–3) + Exportación `log.txt`

- **Fase 1 (Observabilidad y `log.txt`)**:
  - Creado `NOVABrowser/Storage/NovaDiagnosticsLogger.swift` (registrado en `project.pbxproj` junto con `MetricKit.framework`): registro circular de 200 eventos (`Documents/nova-breadcrumbs.log`) con redacción automática de consultas, fragmentos y pestañas privadas, RAM disponible vía `os_proc_available_memory()`, detección de cierre inesperado mediante `nova-session-marker.json`, suscriptor `MXMetricManagerSubscriber` (`MXCrashDiagnostic`/`MXHangDiagnostic`), captura de errores JS (`window.error` / `unhandledrejection` en frame principal), registro de terminaciones de proceso WebKit, 6 interruptores individuales de aislamiento en Ajustes y exportación directa de `Documents/log.txt` desde el menú `...` (`Exportar log.txt`) y desde **Ajustes > Avanzado y Diagnóstico**.
- **Fase 2 (Interacciones y correcciones visibles)**:
  - Botón `X` y `Menu` en `TabSwitcherView.swift` movidos a `ZStack(alignment: .topTrailing)` fuera de la zona de arrastre/tarjeta con área >= 44 pt + toast con botón **"Deshacer"**.
  - `PendingJSPanelRegistry` en `WebViewRepresentable.swift` garantiza que cada alerta/confirmación/prompt/permiso multimedia de WebKit complete su handler al cerrar pestaña, cerrar popup o terminar WebContent.
  - Aviso explícito no fatal en `MainBrowserView.swift` (`"Este sitio necesita funciones que iPadOS 15 no ofrece"`) ante errores JS modernos en ChatGPT/OpenAI con acceso directo a Safari y diagnóstico.
  - Corregido el enlace del aviso de privacidad de traducción mediante valores asociados en `BrowserAlertType` y parámetro explícito `language:`.
  - Ajustados umbrales Split View en `TopToolbarView.swift` y añadido `.contextMenu` en `+` para abrir **"Nueva pestaña privada"**.
  - Selección tras cerrar pestaña mediante `openerTabID` o pestaña más reciente (`lastAccessedAt`).
- **Fase 3 (Estabilidad y pruebas)**:
  - Filtrado estricto de popups no solicitados en `createWebViewWith` vía `BrowserIdentity.shouldAllowScriptPopup`.
  - Cierre ordenado de `closePopupSession()` completando paneles JS antes de anular delegados.
  - Captura de `URL.createObjectURL` limitada al `mainFrame` con tope de `64 MB` y liberación en `revokeObjectURL`.
  - Timeout de `4 s` + `stopLoading()` garantizado en `BrowserIdentity.probeSystemUserAgentIfNeeded()`.
  - Límite adaptativo de WebViews vivos (baja de 4 a 2 cuando la RAM libre cae por debajo de 180 MB).
  - Ampliada la suite `NOVABrowserTests.swift` (pruebas pendientes de ejecución en Xcode / iPad).

