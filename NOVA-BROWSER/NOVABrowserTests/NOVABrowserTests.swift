import WebKit
import XCTest
@testable import NOVABrowser

final class NOVABrowserTests: XCTestCase {
    func testURLResolverParsesDirectDomainsAndSearchQueries() {
        let domainURL = URLResolver.resolveInput("youtube.com", searchEngine: .google)
        XCTAssertEqual(domainURL?.absoluteString, "https://youtube.com")

        let explicitURL = URLResolver.resolveInput("http://192.168.1.1:8080/status", searchEngine: .google)
        XCTAssertEqual(explicitURL?.absoluteString, "http://192.168.1.1:8080/status")

        let googleSearchURL = URLResolver.resolveInput("swift wkwebview ipad", searchEngine: .google)
        XCTAssertEqual(googleSearchURL?.host, "www.google.com")
        XCTAssertTrue(googleSearchURL?.query?.contains("swift%20wkwebview%20ipad") == true)
    }

    func testBrowserIdentityIsHonestAndOmitsMobileTokenAndSpoofing() {
        let appUA = BrowserIdentity.applicationNameForUserAgent
        XCTAssertTrue(appUA.contains("Safari/605.1.15"))
        XCTAssertTrue(appUA.contains("Version/"))
        XCTAssertFalse(appUA.contains("CriOS"))
        XCTAssertFalse(appUA.contains("Mobile/"))
        XCTAssertFalse(appUA.contains("17.4"))

        XCTAssertFalse(BrowserIdentity.desktopUserAgent.contains("CriOS"))
        XCTAssertFalse(BrowserIdentity.downloadUserAgent.contains("CriOS"))
        XCTAssertTrue(BrowserIdentity.isLoginHost("accounts.google.com"))
        XCTAssertTrue(BrowserIdentity.isAuthenticationHost("accounts.youtube.com"))
        XCTAssertFalse(BrowserIdentity.isLoginHost("drive.google.com"))
        XCTAssertTrue(BrowserIdentity.essentialServiceHosts.contains("drive.google.com"))
        XCTAssertFalse(BrowserIdentity.isAuthenticationHost("doubleclick.net"))

        let rejected = URL(string: "https://accounts.google.com/v3/signin/rejected?error=disallowed_useragent")
        XCTAssertTrue(BrowserIdentity.looksLikeEmbeddedSignInRejection(rejected))
        XCTAssertEqual(BrowserIdentity.signInRejectionReasonToken(in: rejected), "disallowed_useragent")
        XCTAssertFalse(BrowserIdentity.looksLikeEmbeddedSignInRejection(URL(string: "https://www.google.com/search?q=swift")))

        XCTAssertTrue(BrowserIdentity.isLoginHost("auth.openai.com"))
        XCTAssertTrue(BrowserIdentity.isLoginHost("auth0.openai.com"))
        XCTAssertTrue(BrowserIdentity.essentialServiceHosts.contains("chatgpt.com"))
        XCTAssertTrue(BrowserIdentity.essentialServiceHosts.contains("oaistatic.com"))
        XCTAssertTrue(BrowserIdentity.essentialServiceHosts.contains("challenges.cloudflare.com"))
        let openAIRejected = URL(string: "https://auth.openai.com/authorize?error=unsupported_webview")
        XCTAssertTrue(BrowserIdentity.looksLikeEmbeddedSignInRejection(openAIRejected))
        XCTAssertEqual(BrowserIdentity.signInRejectionReasonToken(in: openAIRejected), "unsupported_webview")

        XCTAssertEqual(BrowserIdentity.registrableDomain(of: "news.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(BrowserIdentity.registrableDomain(of: "sub.tienda.com.mx"), "tienda.com.mx")
        XCTAssertEqual(BrowserIdentity.registrableDomain(of: "ads.example.com"), "example.com")
    }

    func testHTTPSUpgradePolicyNeverDowngradesTLSErrors() {
        let tlsErrors = [
            NSURLErrorSecureConnectionFailed,
            NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateNotYetValid,
            NSURLErrorClientCertificateRejected,
            NSURLErrorClientCertificateRequired
        ]
        for code in tlsErrors {
            let err = NSError(domain: NSURLErrorDomain, code: code, userInfo: nil)
            XCTAssertEqual(HTTPSUpgradePolicy.disposition(for: err), .rejectDoNotDowngrade)
        }

        let cannotConnect = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, userInfo: nil)
        let timedOut = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil)
        XCTAssertEqual(HTTPSUpgradePolicy.disposition(for: cannotConnect), .offerUnencryptedFallback)
        XCTAssertEqual(HTTPSUpgradePolicy.disposition(for: timedOut), .offerUnencryptedFallback)
    }

    func testBrowserSettingsDecodesLegacySearchEngineSafely() throws {
        let legacyJSON = """
        {
          "searchEngine": "brave",
          "appearanceMode": "dark"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BrowserSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.searchEngine, .google)
        XCTAssertEqual(decoded.appearanceMode, .dark)
        XCTAssertTrue(decoded.videoPerformanceMode)
        XCTAssertTrue(decoded.autoSavePasswords)
        XCTAssertEqual(decoded.defaultTranslationLanguage, .spanish)
        XCTAssertFalse(decoded.hasSeenTranslationPrivacyNotice)
        XCTAssertTrue(decoded.siteTranslationLanguages.isEmpty)
        XCTAssertTrue(decoded.enableYouTubeScripts)
        XCTAssertTrue(decoded.enableDynamicTranslator)
        XCTAssertTrue(decoded.enableBlobDownloadCapture)
        XCTAssertTrue(decoded.enablePasswordAutofill)
        XCTAssertTrue(decoded.enableBlankPageDetection)
    }

    func testFilterListParserProtectsYouTubeAndEssentialServices() throws {
        let sampleEasyList = """
        ! Comment line
        [Adblock Plus 2.0]
        ||doubleclick.net^$third-party
        ||googlevideo.com^
        ||popads.net^
        ##.ad-banner
        example.com##div:has(.ad)
        """

        let parsed = FilterListParser.parseEasyListToWebKitRules(sampleEasyList)
        XCTAssertTrue(parsed.adDomains.contains("doubleclick.net"))
        XCTAssertTrue(parsed.adDomains.contains("popads.net"))
        XCTAssertFalse(parsed.adDomains.contains("googlevideo.com"))
        XCTAssertFalse(parsed.rules.contains { $0.action.selector?.contains(":has(") == true })
        XCTAssertTrue(parsed.rules.allSatisfy { !$0.trigger.urlFilter.contains("|") })
        XCTAssertTrue(FilterListParser.isProtectedVideoDomain("cdn.cloudflarestream.com"))
        XCTAssertTrue(FilterListParser.isProtectedVideoDomain("dailymotion.com"))
        XCTAssertTrue(FilterListParser.isProtectedVideoDomain("jwpcdn.com"))
        XCTAssertTrue(FilterListParser.isProtectedVideoDomain("edge.jwpsrv.com"))
        XCTAssertTrue(FilterListParser.isProtectedVideoDomain("voe.sx"))
        XCTAssertTrue(FilterListParser.isProtectedVideoDomain("mp4upload.com"))
        XCTAssertTrue(FilterListParser.isProtectedVideoDomain("vz-123.b-cdn.net"))

        let safeguards = FilterListParser.essentialServiceSafeguards()
        XCTAssertFalse(safeguards.isEmpty)
        for rule in safeguards {
            XCTAssertEqual(rule.action.type, "ignore-previous-rules")
            XCTAssertFalse(rule.trigger.urlFilter.contains("|"))
        }
        let filters = safeguards.map(\.trigger.urlFilter)
        XCTAssertTrue(filters.contains { $0.contains("drive\\.google\\.com") })
        XCTAssertTrue(filters.contains { $0.contains("accounts\\.google\\.com") })
        XCTAssertTrue(filters.contains { $0.contains("gstatic\\.com") })
        XCTAssertTrue(filters.contains { $0.contains("chatgpt\\.com") })
        XCTAssertTrue(filters.contains { $0.contains("api\\.openai\\.com") })
        XCTAssertTrue(filters.contains { $0.contains("auth\\.openai\\.com") })
        XCTAssertTrue(filters.contains { $0.contains("oaistatic\\.com") })
        XCTAssertTrue(filters.contains { $0.contains("challenges\\.cloudflare\\.com") })
        XCTAssertTrue(filters.contains { $0.contains("turnstile\\.cloudflare\\.com") })
    }

    func testAdBlockQuickFilterProtectsAuthAndMatchesRegistrableSuffix() {
        let quick = AdBlockQuickFilter()
        quick.update(
            enabled: true,
            upgradeHTTPToHTTPS: true,
            whitelistedDomains: [],
            blockedDomains: ["doubleclick.net", "badtracker.co.uk", "facebook.com", "paypal.com", "github.com"]
        )

        XCTAssertTrue(quick.shouldBlockNavigationURL(URL(string: "https://stats.doubleclick.net/beacon")!, currentHost: "example.com", isMainFrame: false))
        XCTAssertTrue(quick.shouldBlockNavigationURL(URL(string: "https://cdn.badtracker.co.uk/pixel")!, currentHost: "example.com", isMainFrame: false))
        XCTAssertTrue(quick.shouldBlockNavigationURL(URL(string: "https://connect.facebook.com/pixel")!, currentHost: "example.com", isMainFrame: false))
        XCTAssertTrue(quick.shouldBlockNavigationURL(URL(string: "https://www.paypal.com/pixel")!, currentHost: "example.com", isMainFrame: false))
        XCTAssertFalse(quick.shouldBlockNavigationURL(URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!, currentHost: "example.com", isMainFrame: false))
        XCTAssertFalse(quick.shouldBlockNavigationURL(URL(string: "https://challenges.cloudflare.com/cdn-cgi/challenge")!, currentHost: "chatgpt.com", isMainFrame: false))
        XCTAssertFalse(quick.shouldBlockNavigationURL(URL(string: "https://drive.google.com/file/d/123")!, currentHost: nil, isMainFrame: true))
    }

    func testWhitelistAppendsIgnorePreviousRulesAtEnd() throws {
        let baseRule = ContentBlockerRule(
            trigger: .init(urlFilter: "^https?://doubleclick\\.net/", urlFilterIsCaseSensitive: nil, loadType: ["third-party"], resourceType: nil, ifDomain: nil, unlessDomain: nil),
            action: .init(type: "block", selector: nil)
        )
        let safeguard = ContentBlockerRule(
            trigger: .init(urlFilter: "^https?://googlevideo\\.com/", urlFilterIsCaseSensitive: nil, loadType: nil, resourceType: nil, ifDomain: nil, unlessDomain: nil),
            action: .init(type: "ignore-previous-rules", selector: nil)
        )

        let built = try FilterListParser.buildFinalEncodedJSON(
            baseRules: [safeguard, baseRule],
            extraRules: [],
            whitelistedDomains: ["https://www.ejemplo.com/ruta"]
        )

        let decoded = try JSONDecoder().decode([ContentBlockerRule].self, from: built.data)
        XCTAssertEqual(decoded.first?.action.type, "block")
        XCTAssertEqual(decoded.last?.action.type, "ignore-previous-rules")
        XCTAssertEqual(decoded.last?.trigger.ifDomain, ["*ejemplo.com"])
    }

    func testWebKitCompilesBundledBlocklistAndSafeguards() throws {
        guard let url = Bundle.main.url(forResource: "default_blocklist", withExtension: "json")
                ?? Bundle(for: NOVABrowserTests.self).url(forResource: "default_blocklist", withExtension: "json") else {
            XCTFail("Missing default_blocklist.json in host app bundle")
            return
        }
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode([ContentBlockerRule].self, from: data)
        XCTAssertFalse(decoded.isEmpty)
        XCTAssertTrue(decoded.allSatisfy { !$0.trigger.urlFilter.contains("|") })

        let built = try FilterListParser.buildFinalEncodedJSON(
            baseRules: decoded,
            extraRules: [],
            whitelistedDomains: ["example.com"]
        )
        guard let encoded = String(data: built.data, encoding: .utf8) else {
            XCTFail("Failed to encode final rule list JSON")
            return
        }

        let expectation = expectation(description: "WKContentRuleList compiles default_blocklist without disjunction errors")
        let identifier = "nova-test-\(UUID().uuidString)"
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: identifier,
            encodedContentRuleList: encoded
        ) { list, error in
            XCTAssertNil(error, "WebKit compilation failed: \(error?.localizedDescription ?? "unknown")")
            XCTAssertNotNil(list)
            WKContentRuleListStore.default().removeContentRuleList(forIdentifier: identifier) { _ in
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 10.0)
    }

    func testPersistenceStoreNeverSavesIncognitoTabs() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("nova_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersistenceStore(directory: tempDir)
        let normalTab = BrowserTab(title: "Wikipedia", urlString: "https://es.wikipedia.org", isIncognito: false)
        let incognitoTab = BrowserTab(title: "Privada", urlString: "https://example.com", isIncognito: true)

        store.saveTabsSnapshot(PersistedTabsSnapshot(tabs: [normalTab, incognitoTab], activeTabID: incognitoTab.id))
        let loaded = store.loadTabsSnapshot()

        XCTAssertEqual(loaded?.tabs.count, 1)
        XCTAssertEqual(loaded?.tabs.first?.id, normalTab.id)
        XCTAssertEqual(loaded?.activeTabID, normalTab.id)
    }

    @MainActor
    func testViewModelSnapshotExcludesIncognitoAndSupportsTabsWorkflowAndReordering() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("nova_vm_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersistenceStore(directory: tempDir)
        let diagLogger = NovaDiagnosticsLogger(directory: tempDir, registerMetricKit: false)
        let vm = BrowserViewModel(store: store, prepareAdBlocker: false, diagnosticsLogger: diagLogger)

        let rootID = vm.activeTabID
        vm.navigate(to: URL(string: "https://example.com")!, in: rootID)

        vm.createNewTab(url: URL(string: "https://es.wikipedia.org"), isIncognito: false, select: true, openerTabID: rootID)
        let secondNormalID = vm.activeTabID

        vm.createNewTab(url: URL(string: "https://duckduckgo.com"), isIncognito: true, select: true)

        vm.persistTabsSnapshot()
        let saved = store.loadTabsSnapshot()
        XCTAssertEqual(saved?.tabs.count, 2)
        XCTAssertFalse(saved?.tabs.contains(where: { $0.isIncognito }) == true)

        // Closing normal child tab returns focus to openerTabID
        vm.selectTab(secondNormalID)
        vm.closeTab(secondNormalID)
        XCTAssertEqual(vm.activeTabID, rootID)
        XCTAssertEqual(vm.recentlyClosedTabs.count, 1)

        // Reopen last closed normal tab
        vm.reopenLastClosedTab()
        XCTAssertEqual(vm.activeTab.urlString, "https://es.wikipedia.org")
        XCTAssertTrue(vm.recentlyClosedTabs.isEmpty)

        // Add third normal tab and verify both backward and 1-slot forward moveTab
        let tabB = vm.activeTabID
        vm.createNewTab(url: URL(string: "https://www.apple.com"), isIncognito: false, select: true)
        let tabC = vm.activeTabID
        // Normal order: [rootID, tabB, tabC]
        vm.moveTab(rootID, before: tabB)
        let normalOrderAfterForward = vm.tabs.filter { !$0.isIncognito }.map(\.id)
        XCTAssertEqual(normalOrderAfterForward, [tabB, rootID, tabC])

        vm.moveTab(tabC, before: tabB)
        let normalOrderAfterBackward = vm.tabs.filter { !$0.isIncognito }.map(\.id)
        XCTAssertEqual(normalOrderAfterBackward, [tabC, tabB, rootID])

        // goBack / goForward when !canGoBack / !canGoForward preserves current URL instead of destroying view
        let currentURLBeforeBack = vm.activeTab.urlString
        vm.goBack()
        vm.goForward()
        XCTAssertEqual(vm.activeTab.urlString, currentURLBeforeBack)
        XCTAssertFalse(vm.activeTab.isLoading)

        // Toolbar '+' workflow creates a new normal tab directly without affecting existing tabs
        let beforePlusCount = vm.tabs.count
        vm.createNewTab(isIncognito: false)
        XCTAssertEqual(vm.tabs.count, beforePlusCount + 1)
        XCTAssertFalse(vm.activeTab.isIncognito)
        XCTAssertTrue(vm.activeTab.isStartPage)

        // Closing a non-active tab deletes ONLY that tab and keeps the active tab selected
        let activeAfterPlus = vm.activeTabID
        vm.closeTab(tabB)
        XCTAssertFalse(vm.tabs.contains(where: { $0.id == tabB }))
        XCTAssertEqual(vm.activeTabID, activeAfterPlus)

        // SPA URL change resets stale translation/error flags and syncs history flags
        vm.navigate(to: URL(string: "https://www.youtube.com/watch?v=1")!, in: activeAfterPlus)
        vm.handleWebViewURLChange(
            tabID: activeAfterPlus,
            url: URL(string: "https://www.youtube.com/watch?v=2")!,
            canGoBack: true,
            canGoForward: false
        )
        XCTAssertEqual(vm.activeTab.urlString, "https://www.youtube.com/watch?v=2")
        XCTAssertTrue(vm.activeTab.canGoBack)
        XCTAssertFalse(vm.activeTab.canGoForward)
        XCTAssertFalse(vm.activeTab.isPageTranslated)
        XCTAssertFalse(vm.activeTab.isTranslating)
    }

    func testDownloadItemSegmentsPersistAcrossPause() throws {
        let segs = [
            DownloadSegment(index: 0, startByte: 0, endByte: 999, downloadedBytes: 500, isCompleted: false),
            DownloadSegment(index: 1, startByte: 1000, endByte: 1999, downloadedBytes: 1000, isCompleted: true)
        ]
        let item = DownloadItem(
            filename: "video.mp4",
            sourceURLString: "https://example.com/video.mp4",
            totalBytes: 2000,
            receivedBytes: 1500,
            progress: 0.75,
            state: .paused,
            supportsResume: true,
            activeConnections: 2,
            segments: segs
        )
        let data = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(DownloadItem.self, from: data)
        XCTAssertEqual(decoded.state, .paused)
        XCTAssertEqual(decoded.segments?.count, 2)
        XCTAssertTrue(decoded.canResume)
        XCTAssertTrue(decoded.isVideo)
    }

    @MainActor
    func testDownloadManagerCleanupOrphanPartsAndBackgroundRecovery() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("nova_dl_test_\(UUID().uuidString)")
        let partsDir = tempDir.appendingPathComponent(".parts", isDirectory: true)
        try fm.createDirectory(at: partsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let activeID = UUID()
        let orphanID = UUID()
        let pausedItem = DownloadItem(
            id: activeID,
            filename: "manual.pdf",
            sourceURLString: "https://example.com/manual.pdf",
            totalBytes: 100,
            receivedBytes: 50,
            progress: 0.5,
            state: .paused,
            supportsResume: true,
            resumeDataFilename: "\(activeID.uuidString).resume"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let indexData = try encoder.encode([pausedItem])
        try indexData.write(to: tempDir.appendingPathComponent(".downloads_index.json"))

        try Data("keep".utf8).write(to: partsDir.appendingPathComponent("\(activeID.uuidString).resume"))
        try Data("orphan".utf8).write(to: partsDir.appendingPathComponent("\(orphanID.uuidString).resume"))
        try fm.createDirectory(at: partsDir.appendingPathComponent(orphanID.uuidString, isDirectory: true), withIntermediateDirectories: true)

        let manager = DownloadManager(downloadsDirectory: tempDir, enableBackgroundSession: false)
        XCTAssertEqual(manager.items.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: partsDir.appendingPathComponent("\(activeID.uuidString).resume").path))
        XCTAssertFalse(fm.fileExists(atPath: partsDir.appendingPathComponent("\(orphanID.uuidString).resume").path))
        XCTAssertFalse(fm.fileExists(atPath: partsDir.appendingPathComponent(orphanID.uuidString).path))

        let stagedFile = fm.temporaryDirectory.appendingPathComponent("nova_staged_\(UUID().uuidString).pdf")
        try Data("PDF-BYTES".utf8).write(to: stagedFile)
        manager.completeRecoveredBackgroundFile(
            forDownloadID: activeID,
            stagedTempFile: stagedFile,
            suggestedFilename: "manual.pdf"
        )
        guard let recovered = manager.items.first else {
            XCTFail("Expected recovered download item in manager.items")
            return
        }
        XCTAssertEqual(recovered.state, .completed)
        XCTAssertNotNil(manager.localFileURL(for: recovered))
        XCTAssertFalse(fm.fileExists(atPath: partsDir.appendingPathComponent("\(activeID.uuidString).resume").path))
    }

    func testPasswordCredentialNormalizesDomain() {
        let cred = PasswordCredential(
            domain: "https://www.github.com/login",
            username: "abraham",
            password: "secret"
        )
        XCTAssertEqual(cred.domain, "github.com")
        XCTAssertEqual(cred.username, "abraham")
    }

    func testPageTranslatorBatchingTaggedParsingAndLocalCatalog() {
        let nodes = [
            TranslationTextNode(id: 0, text: "Welcome to NOVA"),
            TranslationTextNode(id: 1, text: "Fast browsing for iPad")
        ]
        let batches = PageTranslatorService.makeBatches(from: nodes, maxCharsPerBatch: 1800, maxItemsPerBatch: 30)
        XCTAssertEqual(batches.count, 1)

        let simulatedResponse = "[NVX_0] Bienvenido a NOVA\n[ NVX_1 ] Navegación rápida para iPad"
        let parsed = PageTranslatorService.parseTaggedTranslations(simulatedResponse, expectedIDs: [0, 1])
        XCTAssertEqual(parsed[0], "Bienvenido a NOVA")
        XCTAssertEqual(parsed[1], "Navegación rápida para iPad")

        XCTAssertEqual(PageTranslatorService.lookupLocalCatalog("Add to Cart", targetLanguageCode: "es"), "Agregar al carrito")
        XCTAssertEqual(PageTranslatorService.lookupLocalCatalog("  Buy Now ", targetLanguageCode: "es"), "Comprar ahora")
        XCTAssertEqual(PageTranslatorService.lookupLocalCatalog("Accept All", targetLanguageCode: "es"), "Aceptar todo")
        XCTAssertNil(PageTranslatorService.lookupLocalCatalog("Add to Cart", targetLanguageCode: "en"))

        let builtURL = PageTranslatorService.buildTranslateRequestURL(
            for: "[NVX_0] A & B = C + 100%",
            targetLanguageCode: "es"
        )
        XCTAssertNotNil(builtURL)
        let query = builtURL?.query ?? ""
        XCTAssertFalse(query.contains("& B"))
        XCTAssertTrue(query.contains("tl=es"))
    }

    func testPageTranslatorOutcomeHandlesEmptyAndLocalCatalogAndCancellation() async {
        let emptyOutcome = await PageTranslatorService.translateNodesOutcome([], targetLanguageCode: "es")
        XCTAssertEqual(emptyOutcome, .noTranslatableText)

        let localOnlyNodes = [
            TranslationTextNode(id: 0, text: "Buy Now"),
            TranslationTextNode(id: 1, text: "Add to Cart")
        ]
        let localOutcome = await PageTranslatorService.translateNodesOutcome(localOnlyNodes, targetLanguageCode: "es")
        XCTAssertEqual(localOutcome, .translated([0: "Comprar ahora", 1: "Agregar al carrito"]))

        let cancelledTask = Task {
            try? await Task.sleep(nanoseconds: 50_000_000)
            return await PageTranslatorService.translateNodesOutcome(
                [TranslationTextNode(id: 0, text: "Hello unique string")],
                targetLanguageCode: "es"
            )
        }
        cancelledTask.cancel()
        let cancelledOutcome = await cancelledTask.value
        XCTAssertEqual(cancelledOutcome, .cancelled)
    }

    func testDiagnosticsLoggerBreadcrumbsUncleanExitRedactionAndLogFile() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("nova_diag_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        XCTAssertEqual(
            NovaDiagnosticsLogger.redactURL("https://example.com/watch?token=secret#frag", isIncognito: false),
            "https://example.com/watch"
        )
        XCTAssertEqual(
            NovaDiagnosticsLogger.redactURL("https://secret-private-site.example/doc", isIncognito: true),
            "(privada)"
        )

        // Session 1 starts without clean exit -> marks running (cleanExit = false)
        let session1 = NovaDiagnosticsLogger(directory: tempDir, registerMetricKit: false)
        session1.start()
        XCTAssertFalse(session1.didDetectUncleanPreviousExit)

        for i in 0..<215 {
            session1.recordBreadcrumb(
                action: "evento_\(i)",
                rawURL: "https://example.com/page/\(i)?secret=123",
                isIncognito: false,
                liveWebViewCount: 1,
                synchronousDiskWrite: (i == 214)
            )
        }
        XCTAssertEqual(session1.recentBreadcrumbs(limit: 300).count, NovaDiagnosticsLogger.maxBreadcrumbs)

        // Session 2 detects unclean previous exit
        let session2 = NovaDiagnosticsLogger(directory: tempDir, registerMetricKit: false)
        session2.start()
        XCTAssertTrue(session2.didDetectUncleanPreviousExit)

        let fakeTabID = UUID()
        session2.recordJSError(
            tabID: fakeTabID,
            host: "chatgpt.com",
            isIncognito: false,
            type: "SyntaxError",
            message: "Invalid regular expression: lookbehind",
            source: "https://cdn.oaistatic.com/app.js?v=999",
            line: 42,
            liveWebViewCount: 1
        )
        session2.recordJSError(
            tabID: fakeTabID,
            host: "private.example",
            isIncognito: true,
            type: "Error",
            message: "Private tab failure",
            source: "https://private.example/secret?q=1",
            line: 7,
            liveWebViewCount: 1
        )
        session2.recordWebProcessTermination(
            rawURL: "https://example.com/heavy?session=xyz",
            isIncognito: false,
            isPopup: false,
            liveWebViewCount: 2,
            recoveryAction: "auto_reload"
        )

        let exportURL = session2.writeExportLogFile(
            liveWebViewCount: 2,
            normalTabsCount: 3,
            incognitoTabsCount: 1,
            settings: BrowserSettings()
        )
        XCTAssertNotNil(exportURL)
        if let exportURL = exportURL {
            let content = try String(contentsOf: exportURL, encoding: .utf8)
            XCTAssertTrue(content.contains(AppIdentity.displayName.uppercased()))
            XCTAssertTrue(content.contains(AppIdentity.formattedVersion))
            XCTAssertTrue(content.contains("SyntaxError"))
            XCTAssertTrue(content.contains("auto_reload"))
            XCTAssertFalse(content.contains("secret=123"))
            XCTAssertFalse(content.contains("session=xyz"))
            XCTAssertFalse(content.contains("private.example"))
        }

        session2.markCleanExit(reason: "unit_test", liveWebViewCount: 0)
        let session3 = NovaDiagnosticsLogger(directory: tempDir, registerMetricKit: false)
        session3.start()
        XCTAssertFalse(session3.didDetectUncleanPreviousExit)
    }

    func testPopupScopingAndUnsupportedModernJSDetection() {
        XCTAssertTrue(BrowserIdentity.shouldAllowScriptPopup(targetURL: nil, sourceHost: "youtube.com"))
        XCTAssertTrue(BrowserIdentity.shouldAllowScriptPopup(targetURL: URL(string: "about:blank"), sourceHost: "youtube.com"))
        XCTAssertTrue(BrowserIdentity.shouldAllowScriptPopup(targetURL: URL(string: "https://accounts.google.com/o/oauth2/auth"), sourceHost: "chatgpt.com"))
        XCTAssertTrue(BrowserIdentity.shouldAllowScriptPopup(targetURL: URL(string: "https://m.youtube.com/watch?v=1"), sourceHost: "www.youtube.com"))
        XCTAssertFalse(BrowserIdentity.shouldAllowScriptPopup(targetURL: URL(string: "https://ads-tracker.example/offer"), sourceHost: "youtube.com"))

        XCTAssertTrue(BrowserIdentity.looksLikeUnsupportedModernJS("SyntaxError: Invalid regular expression: invalid group specifier name"))
        XCTAssertTrue(BrowserIdentity.looksLikeUnsupportedModernJS("TypeError: Object.hasOwn is not a function"))
        XCTAssertTrue(BrowserIdentity.looksLikeUnsupportedModernJS("ReferenceError: Can't find variable: globalThis"))
        XCTAssertFalse(BrowserIdentity.looksLikeUnsupportedModernJS("The request timed out."))
        XCTAssertTrue(BrowserIdentity.isSensitiveAuthOrAIHost("challenges.cloudflare.com"))
        XCTAssertTrue(BrowserIdentity.isSensitiveAuthOrAIHost("chatgpt.com"))
        XCTAssertFalse(BrowserIdentity.isSensitiveAuthOrAIHost("doubleclick.net"))
    }

    @MainActor
    func testCloseTabUsesMRUFallbackUndoToastAndTranslationPrivacyKeepsSelectedLanguage() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("nova_mru_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersistenceStore(directory: tempDir)
        let logger = NovaDiagnosticsLogger(directory: tempDir, registerMetricKit: false)
        logger.start()

        let vm = BrowserViewModel(store: store, prepareAdBlocker: false, diagnosticsLogger: logger)
        let tab1 = vm.activeTabID
        vm.createNewTab(url: URL(string: "https://example.com/2"), isIncognito: false, select: true)
        let tab2 = vm.activeTabID
        vm.createNewTab(url: URL(string: "https://example.com/3"), isIncognito: false, select: true)
        let tab3 = vm.activeTabID

        // Access tab1 right before tab3 so MRU order among remaining [tab1, tab2] puts tab1 ahead of index neighbor tab2
        vm.selectTab(tab1)
        Thread.sleep(forTimeInterval: 0.01)
        vm.selectTab(tab3)
        vm.closeTab(tab3)
        XCTAssertEqual(vm.activeTabID, tab1)
        XCTAssertEqual(vm.toastActionTitle, "Deshacer")

        // Triggering Undo restores tab3
        vm.triggerToastAction()
        XCTAssertEqual(vm.activeTab.urlString, "https://example.com/3")

        // Closing the final remaining tab creates a clean Start Page
        for tab in vm.tabs {
            vm.closeTab(tab.id)
        }
        XCTAssertEqual(vm.tabs.count, 1)
        XCTAssertTrue(vm.activeTab.isStartPage)

        // Translation privacy confirmation keeps explicit language parameter (e.g. .french) even if default is .spanish
        vm.pendingTranslationLanguage = .french
        vm.confirmTranslationPrivacyAndTranslate(language: .french)
        XCTAssertTrue(vm.settings.hasSeenTranslationPrivacyNotice)
        XCTAssertNil(vm.pendingTranslationLanguage)

        // Unclean exit alert acknowledgement resets banner state
        vm.showUncleanExitAlert = true
        vm.acknowledgeUncleanExitAlert()
        XCTAssertFalse(vm.showUncleanExitAlert)
    }

    @MainActor
    func testAppIdentityDiskSpaceAndAtomicBatchCloseTabs() {
        XCTAssertFalse(AppIdentity.displayName.isEmpty)
        XCTAssertFalse(AppIdentity.formattedVersion.isEmpty)
        XCTAssertTrue(AppIdentity.filesFolderDisplayPath.contains(AppIdentity.displayName))

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("brisavio_batch_test_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempDir) }

        let dl = DownloadManager(downloadsDirectory: tempDir, enableBackgroundSession: false)
        XCTAssertTrue(dl.hasSufficientDiskSpace(forExpectedBytes: 1024))
        XCTAssertFalse(dl.hasSufficientDiskSpace(forExpectedBytes: Int64.max / 2))

        let store = PersistenceStore(directory: tempDir)
        let logger = NovaDiagnosticsLogger(directory: tempDir, registerMetricKit: false)
        let vm = BrowserViewModel(store: store, prepareAdBlocker: false, diagnosticsLogger: logger)

        let t1 = vm.activeTabID
        vm.navigate(to: URL(string: "https://example.com/1")!, in: t1)
        vm.createNewTab(url: URL(string: "https://example.com/2"), isIncognito: false, select: true)
        let t2 = vm.activeTabID
        vm.createNewTab(url: URL(string: "https://example.com/3"), isIncognito: false, select: true)
        let t3 = vm.activeTabID

        vm.closeTabs(Set([t1, t2]))
        XCTAssertEqual(vm.tabs.count, 1)
        XCTAssertEqual(vm.activeTabID, t3)
        XCTAssertEqual(vm.recentlyClosedTabs.count, 2)
        XCTAssertEqual(vm.toastMessage, "2 pestañas cerradas")

        vm.closeTabs(Set([t3]))
        XCTAssertEqual(vm.tabs.count, 1)
        XCTAssertTrue(vm.activeTab.isStartPage)
    }
}
