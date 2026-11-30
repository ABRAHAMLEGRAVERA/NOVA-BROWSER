# NOVA Browser (iPadOS 15.0+ / iPad Air 2)

Navegador web nativo para iPad desarrollado en **Swift** y **SwiftUI** sobre **WKWebView**, optimizado específicamente para el hardware del **iPad Air 2 (iPadOS 15.8.9, chip A8X arm64, 2 GB de RAM, pantalla de 9,7")**.

## Características principales

- **Diseño minimalista estilo Safari / Chrome iPad**: barra superior limpia con indicador interactivo de seguridad (`https://` / `No seguro` siempre visible en HTTP), recarga inteligente, lector Picture-in-Picture, traductor y cuadro contador `[ N ]` para gestionar pestañas normales y privadas desde tarjetas visuales 4:3 (`TabSnapshotStore`) con reordenamiento (`moveTab`), menú por tarjeta, selección múltiple y reapertura (`Cmd + Shift + T`).
- **Compatibilidad real con iOS 15.0+ / iPadOS 15.8.9**: sin APIs exclusivas de iOS 16, 17 o 18; objetivos táctiles mínimos de 44 pt y adaptación automática a Portrait, Landscape y Split View. Incluye descripciones de permisos para cámara, micrófono, ubicación y guardado de fotos en `Info.plist`.
- **Identidad Safari honesta (`BrowserIdentity`) y seguridad HTTPS/TLS**: User-Agent medido en runtime sobre WebKit (`Version/<osVersion> Safari/605.1.15`, omitiendo `Mobile/` para conservar controles tablet en YouTube), popups OAuth con delegados síncronos (`window.opener`, `postMessage`, `window.close`) y respaldo diferido a Safari cuando el proveedor bloquea WebViews embebidos. Incluye `NSAllowsArbitraryLoadsInWebContent = true` en `Info.plist` exclusivamente para permitir navegación web general compatible con Safari, manteniendo ATS estricto para todas las peticiones nativas de la app, sin degradar nunca errores de certificado/TLS a HTTP y mostrando una pantalla intermedia de advertencia con confirmación explícita en sitios sin HTTPS.
- **Persistencia nativa y gestión de memoria para 2 GB RAM**: `WKWebView.interactionState` en disco para pestañas normales (solo en memoria en modo privado), expulsión selectiva en segundo plano preservando pestaña activa + MRU y `URLCache` acotada (`8 MB` RAM / `64 MB` disco) para evitar `jetsam`.
- **YouTube optimizado + PiP flotante**: controles nativos accesibles (menú `⋮`, calidad, descripción, botón `×` de comentarios) con CSS estrictamente aislado a YouTube, `MutationObserver` directo sobre `ytp-autohide` en Shorts, audio `AVAudioSession` bajo demanda y captura explícita del vídeo activo antes de pasar a segundo plano.
- **Bloqueador de anuncios inteligente (`WKContentRuleList`)**: listas EasyList compiladas de forma nativa con separación estricta entre hosts de login (`loginHosts`) y servicios esenciales en reglas `ignore-previous-rules` (`essentialServiceHosts`: Google Drive, Accounts, ReCAPTCHA, CDNs y reproductores de vídeo).
- **Gestor de descargas con reconexión en segundo plano**: `URLSession` background (identificado por `taskDescription` + `reconnectBackgroundTasks()` tras relanzamiento) para flujos únicos que continúan al salir de NOVA; descargas multihilo segmentadas en app activa (con pausa segura al expirar el tiempo en segundo plano para conservar segmentos) y streaming `blob:` (`URL.createObjectURL` + `HTMLAnchorElement.prototype.click`, límite `150 MB`) guardado en `Archivos > En mi iPad > NOVA Browser > Descargas`.
- **Traductor web integrado y seguro**: aviso de privacidad explícito antes de enviar texto externo, memoria de idioma por sitio, detección en páginas dinámicas (`MutationObserver` acotado) y catálogo local instantáneo.
- **Configuración profesional en 8 secciones**: Apariencia, Navegación, Privacidad y seguridad, Bloqueador de anuncios, Descargas, Traductor, Almacenamiento y caché (desglose real en bytes e inspección/borrado por sitio en `WKWebsiteDataStore`) y Avanzado.

## Cómo compilar en CodeMagic

1. Sube el contenido de la carpeta `NOVA-BROWSER` a la raíz de un repositorio en GitHub (de modo que `codemagic.yaml` y `NOVABrowser.xcodeproj` queden en la raíz).
2. Conecta el repositorio en **CodeMagic**.
3. Selecciona `ios-nova-browser-signed` o `ios-nova-browser-unsigned`.
4. **Pendiente de prueba en iPad físico (CodeMagic + iPad Air 2 iPadOS 15.8.9)**: compilación Xcode/XCTest en vivo y verificación interactiva de Google Login, descarga de archivo grande en Google Drive, fluidez en YouTube/Shorts, diagnóstico de desplazamiento horizontal en Google Search y uso de RAM en blobs de 100 MB.
