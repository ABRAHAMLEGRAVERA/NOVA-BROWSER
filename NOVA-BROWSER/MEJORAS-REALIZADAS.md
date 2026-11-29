# MEJORAS REALIZADAS — NOVA Browser (Auditoría y Optimización iPad Air 2 / iPadOS 15.8.9)

Este documento resume todas las mejoras técnicas implementadas en el proyecto Xcode **NOVA Browser**, manteniendo compatibilidad estricta con **iPad Air 2 (arm64 / A8X / 2 GB RAM)**, **iPadOS 15.8.9 (`IPHONEOS_DEPLOYMENT_TARGET = 15.0`)** y compilación en **CodeMagic (`xcode: latest`)**.

---

## 1. Archivos modificados

- `NOVABrowser/App/AppDelegate.swift`
- `NOVABrowser/Storage/PersistenceStore.swift`
- `NOVABrowser/Storage/PrivacyDataManager.swift`
- `NOVABrowser/Storage/DownloadManager.swift`
- `NOVABrowser/WebKit/WebViewPool.swift`
- `NOVABrowser/WebKit/WebViewRepresentable.swift`
- `NOVABrowser/Core/FilterListParser.swift`
- `NOVABrowser/Core/PageTranslatorService.swift`
- `NOVABrowser/Resources/ad_domains.txt`
- `NOVABrowser/Resources/default_blocklist.json`
- `NOVABrowser/ViewModels/BrowserViewModel.swift`
- `NOVABrowser/Views/Browser/MainBrowserView.swift`
- `NOVABrowser/Views/Browser/TopToolbarView.swift`
- `NOVABrowser/Views/Library/PasswordsSheetView.swift`
- `NOVABrowser/Views/Settings/SettingsView.swift`
- `NOVABrowserTests/NOVABrowserTests.swift`
- `MEJORAS-REALIZADAS.md`

---

## 2. Interfaz de pestañas estilo Chrome (sin barra de pestañas visible)

- Se eliminó `TabStripView` de `MainBrowserView.swift` para ganar espacio vertical en pantalla y evitar la fila de pestañas visibles una tras otra.
- La navegación entre pestañas se realiza desde el cuadro contador estilo Chrome (`[ N ]`) en `TopToolbarView.swift`, que abre `TabSwitcherView` con cuadrícula de pestañas abiertas, creación de pestaña normal (`+ Nueva`) o privada (`Privada`) y cierre individual o masivo.
- También se añadieron accesos rápidos `"Nueva pestaña"` y `"Nueva pestaña privada"` en el menú `⋯` y atajo `Cmd + T`.

---

## 3. Carga rápida en primer plano (Amazon, imágenes y vídeo) + gestión inteligente de segundo plano

- **Sin recortar recursos en primer plano**:
  - `URLCache.shared` ampliado en `AppDelegate.swift` a **48 MB en RAM y 256 MB en disco** (`nova_url_cache`), acelerando carga de miniaturas en Amazon y el búfer al adelantar/retroceder vídeo.
  - En `WebViewPool.swift`, `makeShieldAndVideoEndScript` sale de inmediato en `<iframe>` secundarios sin `<video>` (widgets y scripts de páginas como Amazon), evitando trabajo innecesario durante la carga.
  - Se activó `allowsExpensiveNetworkAccess = true` y `allowsConstrainedNetworkAccess = true` en `DownloadManager`, `SegmentedDownloadEngine` y `PageTranslatorService`.
  - Se añadió `ProcessInfo.processInfo.beginActivity(options: [.userInitiated], ...)` en `BrowserViewModel` mientras hay reproducción de vídeo o descargas activas, reduciendo la restricción agresiva cuando el iPad está en **Modo de bajo consumo** *(nota: iPadOS no permite a ninguna app desactivar el Modo de bajo consumo del sistema, pero `beginActivity` + `AVAudioSession(.playback)` le indican al sistema prioridad de vídeo/descargas)*.
- **Ahorro al salir / pasar a segundo plano (`scenePhase == .background`)**:
  - `BrowserViewModel.handleAppDidEnterBackground()` guarda pestañas, ajustes y cookies al instante y llama a `webViewPool.trimMemoryForBackground(keepingActiveVideoTabID:)`.
  - Libera todas las pestañas inactivas en segundo plano, pero **mantiene cargada la pestaña activa si tiene vídeo (`hasVideoOnPage == true`)** y mantiene vivas las descargas activas, evitando pantalla negra o recarga al volver a NOVA.

---

## 4. Reproductores de vídeo, aviso de compatibilidad y encuadre en rotación

- **Alineación exacta de vídeo y botones tras rotación / pantalla horizontal**:
  - `WebViewRepresentable.swift`: se añadió `layoutSubviews()` en `WebViewHostContainer` para sincronizar `webView.frame = bounds` en cada cambio de orientación, y `contentInsetAdjustmentBehavior = .never` (en `WebViewRepresentable` y `WebViewPool`) para eliminar desplazamientos horizontales hacia la izquierda con desfase de toque hacia la derecha.
  - Se eliminó el bloqueo CSS temporal `__nova-resizing` de 200 ms durante el giro y se mantuvo la notificación limpia `orientationchange -> resize` para un ajuste rápido entre vertical y horizontal (YouTube, anime y webs generales).
- **User-Agent moderno sin token `Mobile/`**:
  - `applicationNameForUserAgent` actualizado a `Version/17.4 CriOS/131.0.6778.103 Safari/605.1.15` (y `Version/17.4` en modo escritorio). Al omitir `Mobile/`, YouTube mantiene la vista tablet/escritorio (`www.youtube.com`) donde aparece el menú de calidad, y `CriOS/131...` reduce los avisos falsos de compatibilidad Chrome/Safari.
- **YouTube Shorts (menú de tres puntos `⋮` y calidad)**:
  - Se elevó a `z-index: 3000` los menús emergentes y hojas inferiores de YouTube (`tp-yt-iron-dropdown`, `ytd-menu-popup-renderer`, `ytm-bottom-sheet-renderer`, `.ytm-bottom-sheet-container`, `yt-sheet-view-model`) y se bajó `#nova-yt-bottom-bar` a `z-index: 500`, garantizando que el menú de **Calidad / Descripción** de Shorts nunca quede tapado.
- **Descarga directa y Fullscreen respetuoso**:
  - `decidePolicyFor navigationResponse` nunca captura manifiestos `.m3u8`, `.mpd` o `.vtt` como descarga.
  - `novaEnterFullscreen` intenta primero `requestFullscreen` nativo del contenedor (iOS 15.4+) para conservar controles propios y subtítulos HTML.

---

## 5. AdBlocker reforzado sin romper vídeos ni imágenes

- `ad_domains.txt` ampliado de 78 a **~106 dominios** (redes popunder, redireccionadores, rastreadores y publicidad de streaming como `popmyads`, `trafficstars`, `clickaine`, `monetag`, `tsyndicate`, `realsrv`, `magsrv`, `amazon-adsystem`, etc.).
- `default_blocklist.json` añade:
  - Bloqueo nativo para nuevas redes popunder/tracker y `/youtubei/v1/log_event`.
  - Ocultación CSS limpia de patrocinados en Amazon (`[data-component-type="sp-sponsored-result"]`, `.AdHolder`, `[id^="ape_"]`) sin tocar imágenes de productos.
  - Reglas `ignore-previous-rules` y `FilterListParser.isProtectedVideoDomain` ampliadas con `jwpsrv.com`, `jwplatform.com`, `jwplayer.com`, `voe.sx`, `mp4upload.com`, `akamaized.net`, `b-cdn.net` y `bunnycdn.com` para no bloquear reproductores ni fragmentos de vídeo.

---

## 6. Traductor completo (Amazon, botones y diálogos)

- **Escaneo ampliado hasta 1.200 elementos** (`WebViewPool.swift`): antes se cortaba a 260 nodos de texto y dejaba sin traducir gran parte de Amazon, formularios y diálogos. Ahora incluye texto visible (hasta 1.050 nodos) + atributos `input[type=submit/button].value` y `placeholder` (hasta 1.200 elementos totales) con re-escaneo completo (`forceRefresh = true`) al pulsar traducir.
- **Catálogo integrado Inglés → Español (`PageTranslatorService.swift`)**: ~140+ términos frecuentes de Amazon, botones y ventanas emergentes (*"Add to Cart"*, *"Buy Now"*, *"In Stock"*, *"Free Delivery"*, *"Accept All"*, *"Continue"*, etc.) se traducen al instante sin latencia de red.
- **Deduplicación y mayor concurrencia**: textos repetidos se traducen una sola vez por lotes (1.800 caracteres / 30 ítems, hasta 4 en paralelo con reintento automático).

---

## 7. Limitaciones reales que persisten por hardware / iPadOS 15.8.9

1. **Error `404 - No encontrado` en servidores como Voe**: proviene del servidor remoto de alojamiento cuando el archivo fue borrado o expiró el enlace; ningún navegador puede reproducir un recurso que responde HTTP 404.
2. **Error `241403` (JWPlayer "protected content") y motor WebKit iOS 15.8.9**: iOS 15.8.9 impone el motor `WKWebView` del sistema en todos los navegadores (incluido Safari y Chrome iOS). No incluye soporte Widevine DRM ni ciertos códecs/MSE recientes (AV1/EME), por lo que reproductores con DRM estricto o cifrado incompatible pueden devolver `Error Code: 241403` independientemente del navegador usado en ese iPad. En teléfonos Android o iPadOS más recientes, el motor/DRM del sistema sí los decodifica.
3. **Modo de bajo consumo**: iPadOS no expone ninguna API pública ni privada permitida para desactivar el Modo de bajo consumo del sistema; NOVA compensa declarando actividad de alta prioridad (`ProcessInfo.beginActivity`) mientras hay vídeo o descargas en curso.
4. **Dependencia del traductor**: además del diccionario local instantáneo inglés→español, la traducción completa de descripciones largas usa el endpoint público `translate.googleapis.com`, sujeto a conexión a Internet y posibles límites de tasa.

---

## 8. Qué se revisó vs qué requiere Xcode / dispositivo físico

- **Verificado estáticamente en este entorno Linux**:
  - Revisión de todos los archivos Swift, `project.pbxproj`, `Info.plist`, `codemagic.yaml`, `ad_domains.txt`, `default_blocklist.json` y `NOVABrowserTests.swift`.
  - Validación de sintaxis JavaScript embebida en `WebViewPool.swift` (`node --check`), validación JSON/XML y comprobación de compatibilidad sin APIs exclusivas de iOS 16+.
- **Requiere macOS + Xcode / CodeMagic / iPad Air 2 físico (iPadOS 15.8.9)**:
  - Compilación real con `xcodebuild`, ejecución en vivo de `NOVABrowserTests` y pruebas directas de reproducción en AnimeAV1, YouTube Shorts, Amazon y rotación en hardware A8X.


---

## 9. Ajuste adicional de conservación de pestaña seleccionada (revisión del ZIP)

- La poda por aviso de memoria ahora conserva el runtime de la pestaña seleccionada en vez de eliminar indiscriminadamente todos los WebViews.
- La poda al entrar en segundo plano conserva la pestaña activa aunque no esté reproduciendo vídeo; las demás pestañas siguen siendo candidatas a liberar memoria.
- El identificador de runtime seleccionado se actualiza al obtener o crear el runtime de una pestaña.
- Esta mejora reduce recargas evitables al volver a NOVA. No garantiza que iPadOS mantenga un reproductor activo, una página o una descarga ejecutándose en segundo plano: el sistema conserva sus propias políticas de suspensión y memoria.
- Se hizo una comprobación de parseo estático de los archivos Swift en este entorno. No equivale a compilación Xcode ni a prueba en el iPad físico.
