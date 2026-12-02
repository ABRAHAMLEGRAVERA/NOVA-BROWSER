# Vela 6.0 — cambios de esta versión

Base: NOVA-BROWSER-XCODE (6).zip (Google AI Studio). **No compilado ni probado en iPad** (entorno sin Xcode).
Solo se verificó: llaves/paréntesis balanceados, símbolos referenciados definidos y sintaxis de todo el JavaScript inyectado con Node.

## Identidad
- Nombre: **Vela** (Info.plist, pantalla de inicio, textos, CodeMagic). Bundle ID sin cambios (`com.novabrowser.ipad`) para poder instalar encima.
- Versión **6.0** (build 60).
- Icono nuevo: dos velas blancas sobre degradado azul-violeta, sin brillos de plástico. Todos los tamaños regenerados.
- Emblema de la app (`VelaEmblemView`) dibujado con el mismo diseño.

## Interfaz
- Barra superior estilo Chrome simplificado: Atrás, Adelante, barra de direcciones (cápsula de 40 pt sin borde), Traducir, Pestañas, +, Menú.
  Inicio, favoritos, modo oscuro y descargas pasaron al menú (descargas aparece en la barra solo mientras hay una activa).
- Línea fina inferior, iconos más ligeros, grises más suaves (claro y oscuro), pantalla de inicio con más aire.
- Sin blur ni animaciones continuas.

## Traductor
- Un solo toque: traduce **siempre al español**; si ya está traducida, vuelve al original. Sin menú de idiomas.
- Ajustes: se quitó el selector de idioma.

## YouTube
- **Guardar**: botón visible justo después de Like/Dislike en vídeos (abre el diálogo de listas de YouTube; si no hay botón nativo, abre "Más acciones" y pulsa "Guardar").
- **Pantalla completa**: si el elemento que la pide es un reproductor de vídeo, se abre el reproductor nativo de iOS; al salir se reanuda si estaba sonando.
- **Shorts**: la dirección se mantiene en el short que estás viendo y cada short se guarda en el historial (tras 1,2 s de permanencia). Recargar vuelve a ese short.
- **Anuncios**: además de lo anterior, se eliminan los campos de anuncios (`adPlacements`, `playerAds`, `adSlots`) de las respuestas del propio YouTube antes de que el reproductor las lea. Solo se activa con el bloqueador y los scripts de YouTube encendidos.

## Compatibilidad web
- Script de compatibilidad (solo añade lo que falta): `AbortSignal.timeout/any`, `Array.toSorted/toReversed/toSpliced/with`, `Promise.withResolvers`, `Object.groupBy`, `URL.canParse`, `requestIdleCallback`, `Notification` (siempre "denied"), `for await` sobre `ReadableStream`.
  Pensado para ChatGPT y sitios modernos que fallan en WebKit 15.
- Google Search en **vertical** usa el diseño móvil (`preferredContentMode = .mobile`) solo en google.* y solo con ancho < 900 pt; recarga al girar.

## Pendiente de prueba en el iPad
- Botón Guardar de YouTube y fin de la pantalla completa nativa (el HTML de YouTube cambia).
- URL de cada Short (se lee del reproductor activo; si YouTube cambia su estructura, no se actualizará).
- ChatGPT: no hay garantía; si sigue el error, copiar "diagnóstico de página" (incluye errores de JavaScript).
- Google en vertical.
