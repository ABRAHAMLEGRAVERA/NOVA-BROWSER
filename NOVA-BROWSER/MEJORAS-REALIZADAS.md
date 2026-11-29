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
  - `NOVABrowser/App/AppDelegate.swift`
  - `NOVABrowser/Models/BrowserModels.swift`
  - `NOVABrowser/Core/FilterListParser.swift`
  - `NOVABrowser/Core/AdBlockerEngine.swift`
  - `NOVABrowser/Core/PageTranslatorService.swift`
  - `NOVABrowser/Storage/PrivacyDataManager.swift`
  - `NOVABrowser/Storage/DownloadManager.swift`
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

## 2. Prioridad P0 — Autenticación Google/OAuth, Identidad WebKit y Seguridad

- **User-Agent honesto (`BrowserIdentity.swift`)**:
  - Eliminada la suplantación `CriOS/131...` y `Version/17.4` falsa; `applicationNameForUserAgent` usa `Version/<osVersion> Safari/605.1.15` (omitiendo `Mobile/` para mantener controles tablet/escritorio en YouTube) y `desktopUserAgent` usa cadena Safari macOS coherente.
- **Popups OAuth reales + detección de bloqueo (`WebViewRepresentable.swift`, `MainBrowserView.swift`)**:
  - `createWebViewWith` con `targetFrame == nil` crea una hoja modal `WebPopupSheetView` con `WKWebView` enlazado mediante `navigationAction.request`, conservando `window.opener`, `postMessage()` y `window.close()` para flujos **Google Sign-In**, además de `PopupWebViewDelegate` con KVO `[.initial, .new]`.
  - Si Google responde con rechazo embebido (`disallowed_useragent`, `/signin/rejected`, `/signin/oauth/error` o HTTP 403 en host Google), se ofrece respaldo explícito **"Abrir en Safari"** del sistema.
- **Eliminación de respaldo inseguro de cookies en `UserDefaults` (`PrivacyDataManager.swift`)**:
  - Eliminados `syncCookiesToPersistentBackup`, `restoreCookiesIntoWebKitStore` y `flushCookiesToDisk`. Al iniciar se ejecuta `PrivacyDataManager.purgeLegacyCookieBackup()` para limpiar restos previos y confiar exclusivamente en `WKHTTPCookieStore` nativo sin tocar su almacenamiento en cada cierre.
- **Salvaguardas específicas para Google Drive, Auth y CDNs (`FilterListParser.swift`, `AdBlockerEngine.swift`)**:
  - `essentialServiceSafeguards()` genera reglas `ignore-previous-rules` por host individual (sin alternancias `|` problemáticas) para `accounts.google.com`, `drive.google.com`, `docs.google.com`, `gstatic.com`, `googleusercontent.com`, `recaptcha.net`, etc.
  - Excluidos hosts de autenticación de la captura automática de contraseñas (`BrowserIdentity.isAuthenticationHost`) y corregida la extracción de dominio registrable (incluyendo sufijos `.co.uk`, `.com.mx`, etc.).

---

## 3. Prioridad P1 — Layout WebKit, Memoria A8X (2 GB RAM), Descargas y Recuperación

- **Encuadre estable en Google Search y reproductores (`WebViewRepresentable.swift`)**:
  - `WebViewHostContainer` vuelve al manejo nativo por `frame` + `autoresizingMask = [.flexibleWidth, .flexibleHeight]`, eliminando restricciones Auto Layout rígidas que desplazaban páginas tras rotaciones o cambio de ventana.
  - `decidePolicyFor(_:preferences:decisionHandler:)` aplica `preferredContentMode` sin `unsafeBitCast` ni suposiciones inseguras de concurrencia, usando `desktopLock` (`NSLock`) en `WebViewCoordinator`.
  - Eliminada cualquier inyección CSS global: las reglas visuales de YouTube quedan estrictamente restringidas a hosts de YouTube.
- **Memoria 2 GB RAM, `interactionState` y audio bajo demanda (`AppDelegate.swift`, `WebViewPool.swift`, `TabSnapshotStore.swift`)**:
  - `URLCache.shared` ajustada a **8 MB RAM / 64 MB disco** (`nova_url_cache`).
  - `AVAudioSession` activada de forma perezosa solo cuando la pestaña activa reproduce vídeo o entra en PiP (`AudioSessionController`).
  - Al cambiar de pestaña o pasar a segundo plano (`scenePhase`), se conserva `WKWebView.interactionState` (historial + scroll) en `Caches/NOVABrowser/TabStates/<uuid>.state` para pestañas normales (nunca a disco en privado) y se mantienen vivas pestaña activa + última reciente (MRU).
  - Miniaturas 4:3 gestionadas en `TabSnapshotStore` (`NSCache` + JPEG en caché).
- **Watchdog de página en blanco, recuperación de cuelgues y `goBack()` seguro**:
  - `goBack()` solo retrocede si `webView.canGoBack == true` (nunca destruye la vista ni borra la pestaña al inicio).
  - Watchdog no intrusivo a 3.5 s y 9 s si `body` queda vacío (`blankPageBanner` con **Recargar**, **Abrir sin bloqueador** y **Abrir en Safari**).
  - Recuperación automática ante terminación del proceso WebKit (`webViewWebContentProcessDidTerminate`) con protección contra bucles de reinicio (máx. 2 reintentos en 15 s) + botón **"Abrir en Safari"** en `ConnectionErrorView`.
- **Descargas `blob:` en bloques y sesión `URLSession` en segundo plano (`DownloadManager.swift`, `WebViewPool.swift`)**:
  - Streaming por fragmentos de `512 KB` (límite de `150 MB`) mediante `novaBlobDownload`, cookies e inyección de `Referer`, soporte de Google Drive (`__novaSubmitDriveDownloadIfPresent`), limpieza de `.part` huérfanos y cierre automático de pestañas auxiliares creadas solo para disparar una descarga.

---

## 4. Prioridad P2 — Gestor de Pestañas, Configuración Profesional, Traductor y Diagnóstico

- **Gestor `TabSwitcherView` estilo Chrome/Safari iPad**:
  - Selector segmentado **Pestañas** / **Privadas**, favicons por origen directo sin filtro de privacidad ni peticiones en modo privado (`URL(string: "https://\(host)/favicon.ico")`), selección múltiple para cierre en lote, confirmación al cerrar todas, reordenamiento arrastrando o desde menú contextual y reapertura de pestaña cerrada (`reopenLastClosedTab()`, historial de hasta 10 cerradas).
- **Barra superior (`TopToolbarView.swift`) y menú contextual**:
  - Botón Home integrado, indicador interactivo de certificado/seguridad (`SiteInfoPopoverView` con estado TLS y acción para limpiar datos del sitio), objetivos táctiles >= 44 pt y acción **"Copiar diagnóstico de página"** en el menú `⋯`.
- **Configuración en 8 secciones (`SettingsView.swift`, `PrivacyDataManager.swift`)**:
  - Secciones claras: **Apariencia**, **Navegación**, **Privacidad y seguridad**, **Bloqueador de anuncios**, **Descargas**, **Traductor**, **Almacenamiento y caché** (cálculo real por categorías + borrado selectivo y vista `WebsiteDataRecordsView` por dominio en `WKWebsiteDataStore`) y **Avanzado**.
- **Traductor con privacidad y persistencia por dominio**:
  - Aviso de privacidad antes del primer envío de texto, almacenamiento del idioma preferido por host (`siteTranslationLanguages`) y observador `MutationObserver` acotado para contenido cargado dinámicamente.

---

## 5. Qué se verificó aquí vs qué requiere macOS / iPad físico

- **Verificado estáticamente en entorno Linux**:
  - Paridad completa de archivos `.swift` entre disco y `NOVABrowser.xcodeproj/project.pbxproj` (sin huérfanos ni referencias rotas).
  - Comprobación de imports (`UIKit` en todas las vistas/clases necesarias), ausencia de APIs iOS 16+ (`NavigationStack`, `.scrollContentBackground`, `.presentationDetents`, `ShareLink`, `.toolbarBackground`, `AnyLayout`, `assumeIsolated`, `.ultraThinMaterial`).
  - Validación sintáctica JavaScript (`node --check`) de todos los scripts embebidos en `WebViewPool.swift` y `WebViewRepresentable.swift`, y validación XML/JSON de `Info.plist` y `default_blocklist.json`.
- **Pendiente de compilación y prueba física (CodeMagic + iPad Air 2 iPadOS 15.8.9)**:
  - Compilación Xcode real (`xcodebuild`), ejecución en dispositivo/simulador de `NOVABrowserTests` y validación interactiva de OAuth Google, Google Drive, YouTube Shorts + PiP, rotación y memoria bajo múltiples pestañas en el hardware A8X.
