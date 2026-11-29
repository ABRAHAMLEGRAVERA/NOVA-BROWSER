# NOVA Browser (iPadOS 15.0+ / iPad Air 2)

Navegador web nativo para iPad desarrollado en **Swift** y **SwiftUI** sobre **WKWebView**, optimizado específicamente para el hardware del **iPad Air 2 (iPadOS 15.8.9, chip A8X arm64, 2 GB de RAM, pantalla de 9,7")**.

## Características principales

- **Diseño minimalista estilo Safari / Chrome iPad**: barra superior limpia con indicador interactivo de seguridad (`https://` / `No seguro`), recarga inteligente, lector Picture-in-Picture, traductor y cuadro contador `[ N ]` para gestionar pestañas normales y privadas desde tarjetas visuales 4:3 (`TabSnapshotStore`) con reordenamiento, selección múltiple y reapertura (`Cmd + Shift + T`).
- **Compatibilidad real con iOS 15.0+ / iPadOS 15.8.9**: sin APIs exclusivas de iOS 16, 17 o 18; objetivos táctiles mínimos de 44 pt y adaptación automática a Portrait, Landscape y Split View.
- **Identidad Safari honesta (`BrowserIdentity`)**: User-Agent real basado en `Version/<osVersion> Safari/605.1.15` (sin `CriOS` ni versiones falsas, omitiendo `Mobile/` para conservar controles tablet en sitios como YouTube) y manejo nativo de popups OAuth (`window.opener`, `postMessage`, `window.close`) con respaldo automático a Safari del sistema cuando un proveedor bloquea WebViews embebidos.
- **Persistencia nativa y gestión de memoria para 2 GB RAM**: `WKWebView.interactionState` en disco para pestañas normales (solo en memoria en modo privado), expulsión selectiva en segundo plano preservando pestaña activa + MRU y `URLCache` acotada (`8 MB` RAM / `64 MB` disco) para evitar `jetsam`.
- **YouTube optimizado + PiP flotante**: controles nativos accesibles (menú `⋮`, calidad, descripción, botón `×` de comentarios) con CSS estrictamente aislado a YouTube, audio `AVAudioSession` bajo demanda y sincronización de decodificador en Shorts.
- **Bloqueador de anuncios inteligente (`WKContentRuleList`)**: listas EasyList compiladas de forma nativa con salvaguardas específicas por host (`ignore-previous-rules` para Google Drive, Accounts, ReCAPTCHA, CDNs y reproductores de vídeo) y filtro rápido de popups/redirecciones.
- **Gestor de descargas en segundo plano**: `URLSession` background + descargas segmentadas con cookies y `Referer`, además de streaming `blob:` por bloques de `512 KB` (hasta `150 MB`) guardado en `Archivos > En mi iPad > NOVA Browser > Descargas`.
- **Traductor web integrado y seguro**: aviso de privacidad explícito antes de enviar texto externo, memoria de idioma por sitio, detección en páginas dinámicas (`MutationObserver` acotado) y catálogo local instantáneo.
- **Configuración profesional en 8 secciones**: Apariencia, Navegación, Privacidad y seguridad, Bloqueador de anuncios, Descargas, Traductor, Almacenamiento y caché (desglose real en bytes e inspección/borrado por sitio en `WKWebsiteDataStore`) y Avanzado.

## Cómo compilar en CodeMagic

1. Sube el contenido de la carpeta `NOVA-BROWSER` a la raíz de un repositorio en GitHub (de modo que `codemagic.yaml` y `NOVABrowser.xcodeproj` queden en la raíz).
2. Conecta el repositorio en **CodeMagic**.
3. Selecciona `ios-nova-browser-signed` o `ios-nova-browser-unsigned`.
