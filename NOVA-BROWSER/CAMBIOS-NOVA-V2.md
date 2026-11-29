# NOVA Browser — revisión de ingeniería V2

**Importante:** este entorno es Linux, sin Swift ni Xcode. Nada de esto se ha compilado ni probado en un iPad.
Se hizo revisión estática (balance de sintaxis, coherencia de APIs iOS 15). Compila en CodeMagic y revisa los errores
que salgan: probablemente haya alguno menor de tipos/aislamiento de actores.

## Causas encontradas (páginas en blanco, Google, Drive)
1. **User-Agent falsificado** (`Version/17.4 CriOS/131` sobre WebKit de iPadOS 15): los sitios servían JS para motores
   mucho más nuevos y Google lo trataba como suplantación. Ahora el UA es el real de WebKit con la versión del sistema
   (`BrowserIdentity.swift`). Modo escritorio sigue disponible por pestaña.
2. **`window.open` descartado**: los popups se convertían en pestañas nuevas sin `window.opener`, rompiendo OAuth/
   Google Identity ("Iniciar sesión con Google"). Ahora los popups iniciados por el usuario se crean con la
   configuración que entrega WebKit (opener intacto) y se cierran con `window.close()`.
3. **Drive**: la descarga abría una pestaña auxiliar que quedaba en blanco al convertirse en descarga. Ahora esa
   pestaña se cierra sola y vuelves a la anterior.
4. **Recarga ciega al morir el proceso web**: ahora hasta 2 reintentos con la URL real y después error explícito.
5. **Copia de cookies en texto plano en UserDefaults** (incluidas las de sesión de Google) y restauración al arrancar,
   que podía pisar cookies más recientes. Eliminada y purgada; WebKit ya persiste sus cookies.
6. **Bloqueador**: reglas de seguridad finales (`ignore-previous-rules`) para accounts.google.com, Drive/Docs, gstatic,
   googleusercontent, reCAPTCHA, Apple/Microsoft login: ninguna lista descargada puede bloquearlos. Coincidencia de
   dominios corregida para sufijos como `.co.uk`. El rebind de reglas tras cada carga era redundante y se quitó; el
   botón "pausar en este sitio" ahora recarga cuando las reglas nuevas ya están aplicadas (antes recargaba con las viejas).

## Cambios por apartado
- **Pestañas**: selector estilo Chrome con miniaturas (360 px, JPEG en Caches, privadas solo en memoria), favicon
  del propio sitio, selección múltiple, reordenar arrastrando, cerrar todas con confirmación, reabrir última cerrada.
  Se eliminó `TabStripView` (código muerto). Cerrar una pestaña abierta desde otra vuelve a la de origen.
- **Navegación**: Atrás usa solo el historial real; si no hay a dónde ir, no hace nada (antes destruía el WebView).
  Modo escritorio por `preferredContentMode` además del UA.
- **Memoria/estado**: al liberar un WebView se guarda `interactionState` (historial atrás/adelante, scroll,
  formularios) y se restaura al recrearlo o tras reiniciar la app, sin recargar desde cero. En segundo plano se
  conservan la pestaña activa y la más reciente; el resto se libera con su estado guardado.
- **Segundo plano/vídeo**: nuevos `willResignActive`/`didBecomeActive`: se recuerdan los vídeos en reproducción y se
  re-adjuntan al volver (anti pantalla negra). La sesión de audio ya no se activa al abrir la app (cortaba la música
  de otras apps); se activa al detectar vídeo. No hay garantía de reproducción en segundo plano: lo decide iPadOS.
- **Shorts**: se quita `ytp-autohide` solo en /shorts para que los controles propios sigan visibles al reproducir.
- **Descargas**: las descargas directas (vídeo detectado) envían las cookies de sesión de WebKit solo en memoria
  (nunca a disco, nunca en privadas) y Referer; reanudar descargas de WebKit funciona tras reinicio.
- **Páginas en blanco**: vigilante a los 3,5 s y 9 s; si el HTML no muestra nada, aparece un aviso (no tapa la página)
  con Recargar / Sin bloqueador. Si Google rechaza el inicio de sesión embebido (403 `disallowed_useragent`), se
  ofrece abrir Safari (la sesión allí no se comparte con NOVA).
- **Diagnóstico**: menú ⋯ → "Copiar diagnóstico de página" (UA, ancho de viewport, scrollWidth, escala, content mode).
- **Caché**: `URLCache.shared` reducida (solo afecta a URLSession; la caché de WKWebView la gestiona WebKit y no es configurable).

## Pendiente / no hecho (honesto)
- **Google Search desplazado a la derecha**: no pude reproducirlo sin dispositivo. Hipótesis principal: el UA falso
  hacía que Google sirviera otro layout. Si persiste, usa "Copiar diagnóstico" en esa página y pásamelo.
- **Descargas en segundo plano reales** (`URLSessionConfiguration.background`): no implementado; requiere reescribir
  los delegates y probar en dispositivo.
- **Descargas `blob:` iniciadas por JavaScript**: no implementado.
- **Rediseño visual completo y reorganización de Ajustes**: no hecho (tu mensaje llegó cortado en el apartado 17,
  "Apariencia"). Solo se rehízo el selector de pestañas.
- **Traductor**: sin cambios; usa un endpoint público no oficial de Google y envía el texto de la página a Google.
  iPadOS 15 no tiene API de traducción en el dispositivo.
- **Sitios de anime que exigían UA Chrome**: pueden volver a fallar al quitar el CriOS falso.
