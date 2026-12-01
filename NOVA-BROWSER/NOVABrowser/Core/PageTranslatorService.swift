import Foundation

struct TranslationTextNode: Codable {
    let id: Int
    let text: String
}

enum TranslationOutcome: Equatable {
    case translated([Int: String])
    case noTranslatableText
    case cancelled
    case failed(String)
}

enum PageTranslatorService {
    static let maxNodesPerTranslation = 600
    static let defaultMaxCharsPerBatch = 1000
    static let defaultMaxItemsPerBatch = 20

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 24
        config.httpMaximumConnectionsPerHost = 4
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        return URLSession(configuration: config)
    }()

    /// Built-in high-frequency English -> Spanish catalog for e-commerce (Amazon), web navigation,
    /// forms, buttons, and modal dialogs so common UI labels translate instantaneously and reliably.
    static let englishToSpanishCatalog: [String: String] = [
        // Navigation & Header
        "all": "Todo",
        "search": "Buscar",
        "search amazon": "Buscar en Amazon",
        "deliver to": "Enviar a",
        "hello, sign in": "Hola, identifícate",
        "sign in": "Iniciar sesión",
        "sign out": "Cerrar sesión",
        "log in": "Iniciar sesión",
        "log out": "Cerrar sesión",
        "create account": "Crear cuenta",
        "account & lists": "Cuenta y listas",
        "your account": "Tu cuenta",
        "returns & orders": "Devoluciones y pedidos",
        "orders": "Pedidos",
        "cart": "Carrito",
        "shopping cart": "Carrito de compras",
        "today's deals": "Ofertas del día",
        "best sellers": "Más vendidos",
        "new releases": "Novedades",
        "customer service": "Servicio al cliente",
        "registry": "Listas de regalos",
        "gift cards": "Tarjetas de regalo",
        "sell": "Vender",
        "home": "Inicio",
        "menu": "Menú",
        "back to top": "Volver arriba",
        "back to results": "Volver a los resultados",
        // Product Page & Buying Actions
        "add to cart": "Agregar al carrito",
        "added to cart": "Agregado al carrito",
        "buy now": "Comprar ahora",
        "proceed to checkout": "Proceder al pago",
        "go to cart": "Ir al carrito",
        "see all buying options": "Ver todas las opciones de compra",
        "add to list": "Agregar a la lista",
        "add to wish list": "Agregar a la lista de deseos",
        "in stock": "Disponible",
        "out of stock": "Agotado",
        "currently unavailable": "No disponible por el momento",
        "temporarily out of stock": "Temporalmente agotado",
        "only 1 left in stock": "Solo queda 1 disponible",
        "free delivery": "Envío GRATIS",
        "free shipping": "Envío gratis",
        "free returns": "Devoluciones GRATIS",
        "returns": "Devoluciones",
        "ships from": "Enviado desde",
        "sold by": "Vendido por",
        "payment": "Pago",
        "secure transaction": "Transacción segura",
        "quantity": "Cantidad",
        "quantity:": "Cantidad:",
        "qty": "Cant.",
        "qty:": "Cant.:",
        "price": "Precio",
        "price:": "Precio:",
        "list price": "Precio de lista",
        "list price:": "Precio de lista:",
        "save": "Guardar",
        "color": "Color",
        "color:": "Color:",
        "size": "Tamaño",
        "size:": "Tamaño:",
        "style": "Estilo",
        "style:": "Estilo:",
        "brand": "Marca",
        "brand:": "Marca:",
        "sponsored": "Patrocinado",
        "prime": "Prime",
        "new": "Nuevo",
        "used": "Usado",
        // Product Details & Reviews
        "about this item": "Acerca de este artículo",
        "product details": "Detalles del producto",
        "product information": "Información del producto",
        "product description": "Descripción del producto",
        "technical details": "Detalles técnicos",
        "additional information": "Información adicional",
        "frequently bought together": "Comprados juntos con frecuencia",
        "customers who bought this item also bought": "Clientes que compraron este artículo también compraron",
        "compare with similar items": "Comparar con artículos similares",
        "customer reviews": "Opiniones de clientes",
        "customer questions & answers": "Preguntas y respuestas de clientes",
        "top reviews": "Mejores opiniones",
        "verified purchase": "Compra verificada",
        "helpful": "Útil",
        "report": "Reportar",
        "global ratings": "calificaciones globales",
        "write a customer review": "Escribir una opinión",
        "see more reviews": "Ver más opiniones",
        // Filters & Sorting
        "filter": "Filtrar",
        "filters": "Filtros",
        "sort by": "Ordenar por",
        "sort by:": "Ordenar por:",
        "featured": "Destacados",
        "price: low to high": "Precio: de menor a mayor",
        "price: high to low": "Precio: de mayor a menor",
        "avg. customer review": "Opinión media de los clientes",
        "newest arrivals": "Lo más nuevo",
        "clear": "Limpiar",
        "apply": "Aplicar",
        "reset": "Restablecer",
        "results": "Resultados",
        "departments": "Departamentos",
        "climate pledge friendly": "Compromiso Climático",
        // Dialogs, Popups, Cookies & General Controls
        "accept": "Aceptar",
        "accept all": "Aceptar todo",
        "accept cookies": "Aceptar cookies",
        "reject all": "Rechazar todo",
        "decline": "Rechazar",
        "customize": "Personalizar",
        "cookie preferences": "Preferencias de cookies",
        "privacy": "Privacidad",
        "terms": "Términos",
        "terms of use": "Condiciones de uso",
        "privacy notice": "Aviso de privacidad",
        "continue": "Continuar",
        "cancel": "Cancelar",
        "close": "Cerrar",
        "confirm": "Confirmar",
        "done": "Listo",
        "ok": "Aceptar",
        "yes": "Sí",
        "no": "No",
        "submit": "Enviar",
        "send": "Enviar",
        "next": "Siguiente",
        "previous": "Anterior",
        "back": "Atrás",
        "skip": "Omitir",
        "learn more": "Más información",
        "read more": "Leer más",
        "show more": "Mostrar más",
        "show less": "Mostrar menos",
        "see more": "Ver más",
        "see less": "Ver menos",
        "see details": "Ver detalles",
        "view all": "Ver todo",
        "view more": "Ver más",
        "select": "Seleccionar",
        "choose": "Elegir",
        "change": "Cambiar",
        "edit": "Editar",
        "delete": "Eliminar",
        "remove": "Quitar",
        "update": "Actualizar",
        "refresh": "Recargar",
        "loading": "Cargando",
        "loading...": "Cargando...",
        "please wait": "Por favor espera",
        "error": "Error",
        "retry": "Reintentar",
        "try again": "Intentar de nuevo",
        "something went wrong": "Algo salió mal",
        "not found": "No encontrado",
        "share": "Compartir",
        "copy": "Copiar",
        "download": "Descargar",
        "play": "Reproducir",
        "pause": "Pausar",
        "settings": "Ajustes",
        "help": "Ayuda"
    ]

    static func lookupLocalCatalog(_ text: String, targetLanguageCode: String) -> String? {
        guard targetLanguageCode == "es" else { return nil }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return englishToSpanishCatalog[normalized]
    }

    static func buildTranslateRequestURL(for joinedText: String, targetLanguageCode: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "translate.googleapis.com"
        components.path = "/translate_a/single"
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLanguageCode),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: joinedText)
        ]
        return components.url
    }

    static func translateNodes(
        _ nodes: [TranslationTextNode],
        targetLanguageCode: String
    ) async -> [Int: String] {
        switch await translateNodesOutcome(nodes, targetLanguageCode: targetLanguageCode) {
        case .translated(let map):
            return map
        case .noTranslatableText, .cancelled, .failed:
            return [:]
        }
    }

    static func translateNodesOutcome(
        _ nodes: [TranslationTextNode],
        targetLanguageCode: String
    ) async -> TranslationOutcome {
        guard !nodes.isEmpty else { return .noTranslatableText }
        if Task.isCancelled { return .cancelled }

        let boundedNodes = Array(nodes.prefix(maxNodesPerTranslation))
        var results: [Int: String] = [:]
        var uniqueTexts: [String] = []
        var textToNodeIDs: [String: [Int]] = [:]

        for node in boundedNodes {
            let trimmed = String(node.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800))
            guard !trimmed.isEmpty else { continue }

            if let instant = lookupLocalCatalog(trimmed, targetLanguageCode: targetLanguageCode) {
                results[node.id] = instant
                continue
            }

            if textToNodeIDs[trimmed] == nil {
                uniqueTexts.append(trimmed)
                textToNodeIDs[trimmed] = [node.id]
            } else {
                textToNodeIDs[trimmed]?.append(node.id)
            }
        }

        if uniqueTexts.isEmpty {
            return results.isEmpty ? .noTranslatableText : .translated(results)
        }

        let uniqueNodes = uniqueTexts.enumerated().map { TranslationTextNode(id: $0.offset, text: $0.element) }
        let chunks = makeBatches(
            from: uniqueNodes,
            maxCharsPerBatch: defaultMaxCharsPerBatch,
            maxItemsPerBatch: defaultMaxItemsPerBatch
        )
        var uniqueTranslations: [Int: String] = [:]
        var sawNetworkFailure = false

        // Process batches with bounded concurrency (max 3 in flight for 2 GB RAM stability)
        var index = 0
        while index < chunks.count {
            if Task.isCancelled { return .cancelled }
            let end = min(index + 3, chunks.count)
            let slice = Array(chunks[index..<end])
            await withTaskGroup(of: (map: [Int: String], failed: Bool).self) { group in
                for batch in slice {
                    group.addTask {
                        if Task.isCancelled { return ([:], false) }
                        var attempt = await translateBatch(batch, targetLanguageCode: targetLanguageCode)
                        if attempt.map.isEmpty && !Task.isCancelled {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            if !Task.isCancelled {
                                attempt = await translateBatch(batch, targetLanguageCode: targetLanguageCode)
                            }
                        }
                        return attempt
                    }
                }
                for await partial in group {
                    if partial.failed { sawNetworkFailure = true }
                    for (k, v) in partial.map {
                        uniqueTranslations[k] = v
                    }
                }
            }
            index = end
        }

        if Task.isCancelled { return .cancelled }

        for (uniqueIndex, originalText) in uniqueTexts.enumerated() {
            guard let translatedText = uniqueTranslations[uniqueIndex],
                  let targetIDs = textToNodeIDs[originalText] else { continue }
            for nodeID in targetIDs {
                results[nodeID] = translatedText
            }
        }

        if results.isEmpty {
            return .failed(sawNetworkFailure ? "No se pudo conectar con el traductor" : "Sin respuesta válida del traductor")
        }
        return .translated(results)
    }

    static func makeBatches(
        from nodes: [TranslationTextNode],
        maxCharsPerBatch: Int,
        maxItemsPerBatch: Int
    ) -> [[TranslationTextNode]] {
        var batches: [[TranslationTextNode]] = []
        var current: [TranslationTextNode] = []
        var currentChars = 0

        for node in nodes {
            let len = node.text.count
            if !current.isEmpty && (current.count >= maxItemsPerBatch || currentChars + len > maxCharsPerBatch) {
                batches.append(current)
                current = []
                currentChars = 0
            }
            current.append(node)
            currentChars += len
        }
        if !current.isEmpty {
            batches.append(current)
        }
        return batches
    }

    private static func translateBatch(
        _ batch: [TranslationTextNode],
        targetLanguageCode: String
    ) async -> (map: [Int: String], failed: Bool) {
        if Task.isCancelled { return ([:], false) }

        let markerPrefix = "NVX_"
        let taggedLines = batch.map { item -> String in
            let safeText = item.text
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "[\(markerPrefix)\(item.id)] \(safeText)"
        }
        let joined = taggedLines.joined(separator: "\n")

        guard let url = buildTranslateRequestURL(for: joined, targetLanguageCode: targetLanguageCode) else {
            return ([:], true)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(BrowserIdentity.downloadUserAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            if Task.isCancelled { return ([:], false) }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let translatedFull = parseGoogleTranslateResponse(data) else {
                return ([:], true)
            }
            let parsed = parseTaggedTranslations(translatedFull, expectedIDs: batch.map { $0.id })
            return (parsed, parsed.isEmpty)
        } catch {
            if (error as? CancellationError) != nil || (error as NSError).code == NSURLErrorCancelled {
                return ([:], false)
            }
            return ([:], true)
        }
    }

    static func parseGoogleTranslateResponse(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = root.first as? [Any] else {
            return nil
        }
        var combined = ""
        for segment in segments {
            if let pair = segment as? [Any], let chunk = pair.first as? String {
                combined.append(chunk)
            }
        }
        return combined.isEmpty ? nil : combined
    }

    static func parseTaggedTranslations(_ text: String, expectedIDs: [Int]) -> [Int: String] {
        var map: [Int: String] = [:]
        let lines = text.components(separatedBy: .newlines)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let range = trimmed.range(of: #"\[\s*NVX_(\d+)\s*\]\s*"#, options: .regularExpression) {
                let tag = String(trimmed[range])
                let digits = tag.filter { $0.isNumber }
                if let id = Int(digits) {
                    let translated = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !translated.isEmpty {
                        map[id] = translated
                    }
                }
            }
        }

        if map.isEmpty && lines.count == expectedIDs.count {
            for (idx, id) in expectedIDs.enumerated() {
                let t = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty {
                    map[id] = t
                }
            }
        }
        return map
    }
}
