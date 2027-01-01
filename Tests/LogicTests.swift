import XCTest

// Tests de la lógica pura (PureLogic.swift) en un target macOS sin firma:
// el target tvOS sin firmar no puede ejecutar tests en el simulador de
// GitHub Actions, pero esta lógica es la misma que usa la app.
final class LogicTests: XCTestCase {

    func testFoldQuitaTildesYMayusculas() {
        XCTAssertEqual(PureLogic.fold("Vídeo Ñandú"), "video nandu")
        XCTAssertTrue(PureLogic.fold("Capitán Trueno").contains(
            PureLogic.fold("capitan")))
    }

    func testNormalizedDescargas() {
        XCTAssertEqual(PureLogic.normalized("Película"), "pelicula")
    }

    func testServiceBase() {
        let fallback = "http://192.168.8.113:8090"
        XCTAssertEqual(PureLogic.serviceBase(raw: nil, fallback: fallback), fallback)
        XCTAssertEqual(PureLogic.serviceBase(raw: "", fallback: fallback), fallback)
        XCTAssertEqual(PureLogic.serviceBase(raw: "192.168.8.50:8090/", fallback: fallback),
                       "http://192.168.8.50:8090")
        XCTAssertEqual(PureLogic.serviceBase(raw: "http://casa:8090///", fallback: fallback),
                       "http://casa:8090")
    }

    func testServiceBaseAntiguoPasaAlMint() {
        XCTAssertEqual(PureLogic.defaultServiceBase, "http://192.168.8.113:8090")
        XCTAssertEqual(PureLogic.serviceBase(raw: "http://192.168.8.165:8090/",
                                             fallback: PureLogic.defaultServiceBase),
                       "http://192.168.8.113:8090")
        XCTAssertEqual(PureLogic.serviceBase(raw: nil, fallback: PureLogic.defaultServiceBase),
                       "http://192.168.8.113:8090")
    }

    func testParseCuesSRT() {
        let srt = """
        1
        00:00:01,500 --> 00:00:03,000
        Hola

        2
        00:01:02,000 --> 00:01:04,250
        Segunda línea
        continúa
        """
        let cues = PureLogic.parseCues(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].start, 1.5, accuracy: 0.001)
        XCTAssertEqual(cues[0].end, 3.0, accuracy: 0.001)
        XCTAssertEqual(cues[0].text, "Hola")
        XCTAssertEqual(cues[1].start, 62.0, accuracy: 0.001)
        XCTAssertTrue(cues[1].text.contains("Segunda"))
    }

    func testParseTime() {
        XCTAssertEqual(PureLogic.parseTime("01:02:03,500"), 3723.5, accuracy: 0.001)
        XCTAssertEqual(PureLogic.parseTime("02:30.000"), 150, accuracy: 0.001)
    }

    func testParseM3UAgrupaSenales() {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="la1" tvg-logo="http://x/la1.png" group-title="General",La 1
        http://ejemplo/la1.m3u8
        #EXTINF:-1 tvg-id="la1" tvg-logo="" group-title="General",La 1
        http://ejemplo/la1-alt.m3u8
        #EXTINF:-1 group-title="Deporte",Teledeporte
        http://ejemplo/tdp.m3u8
        """
        let channels = PureLogic.parseM3U(m3u)
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels[0].name, "La 1")
        XCTAssertEqual(channels[0].group, "General")
        XCTAssertEqual(channels[0].streams.count, 2)
        XCTAssertEqual(channels[1].name, "Teledeporte")
    }

    func testBackupAction() {
        // Reinstalación sin ajustes locales: restaurar.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: false,
                                              localUpdatedAt: nil,
                                              remoteSavedAt: 100), .restore)
        // Sin ajustes ni copia: nada.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: false,
                                              localUpdatedAt: nil,
                                              remoteSavedAt: nil), .none)
        // Local más nuevo que la copia: subir.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: true,
                                              localUpdatedAt: 200,
                                              remoteSavedAt: 100), .upload)
        // Copia más nueva que lo local: no pisar nada.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: true,
                                              localUpdatedAt: 100,
                                              remoteSavedAt: 200), .none)
        // Con ajustes y sin copia en el servicio: subir.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: true,
                                              localUpdatedAt: nil,
                                              remoteSavedAt: nil), .upload)
    }

    func testBackupActionPanelSinRespuesta() {
        // Recién reinstalada y el panel no responde: esperar, no subir.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: false, localUpdatedAt: nil,
                                              remoteSavedAt: nil, remoteReachable: false), .wait)
        // Sigue pendiente aunque ya se haya cambiado algún ajuste.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: true, localUpdatedAt: 300,
                                              remoteSavedAt: nil, remoteReachable: false,
                                              pendingRestore: true), .wait)
        // Vuelve el panel y hay copia: restaurarla aunque lo local sea más nuevo.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: true, localUpdatedAt: 300,
                                              remoteSavedAt: 100, pendingRestore: true), .restore)
        // Vuelve el panel y no había copia: subir lo local.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: true, localUpdatedAt: 300,
                                              remoteSavedAt: nil, pendingRestore: true), .upload)
        // Uso normal con el panel apagado: no hacer nada.
        XCTAssertEqual(PureLogic.backupAction(hasLocalSettings: true, localUpdatedAt: 300,
                                              remoteSavedAt: nil, remoteReachable: false), .none)
    }

    func testSanitizeLogMessage() {
        let dirty = "fallo token=abc123 en http://casa:8090/api/x?clave=secreta&y=1"
        let clean = PureLogic.sanitizeLogMessage(dirty)
        XCTAssertFalse(clean.contains("abc123"))
        XCTAssertFalse(clean.contains("secreta"))
        XCTAssertTrue(clean.contains("http://casa:8090/api/x"))
        XCTAssertLessThanOrEqual(
            PureLogic.sanitizeLogMessage(String(repeating: "a", count: 900)).count, 500)
    }

    func testShouldSendLog() {
        XCTAssertTrue(PureLogic.shouldSendLog(now: 1000, lastSameAt: nil,
                                              sentInLastMinute: 0))
        XCTAssertFalse(PureLogic.shouldSendLog(now: 1030, lastSameAt: 1000,
                                               sentInLastMinute: 1))
        XCTAssertTrue(PureLogic.shouldSendLog(now: 1061, lastSameAt: 1000,
                                              sentInLastMinute: 1))
        XCTAssertFalse(PureLogic.shouldSendLog(now: 2000, lastSameAt: nil,
                                               sentInLastMinute: 20))
    }

    func testCacheIsStale() {
        XCTAssertFalse(PureLogic.cacheIsStale(savedAt: 100, now: 150, maxAge: 100))
        XCTAssertTrue(PureLogic.cacheIsStale(savedAt: 100, now: 250, maxAge: 100))
    }

    func testParseLRCYKaraoke() {
        let lines = PureLogic.parseLRC("[00:01.50] Hola\n[01:02,25] Segunda\n[ti:Título]")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].time, 1.5, accuracy: 0.001)
        XCTAssertEqual(lines[1].text, "Segunda")
        XCTAssertEqual(PureLogic.currentLyricIndex(lines: lines, elapsed: 0), -1)
        XCTAssertEqual(PureLogic.currentLyricIndex(lines: lines, elapsed: 2), 0)
        XCTAssertEqual(PureLogic.currentLyricIndex(lines: lines, elapsed: 70), 1)
    }

    func testCleanVideoTitle() {
        // Solo la parte relevante: fuera canal/serie y S01E001.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(
                name: "All things alphabetical - S01E001 - The genius logic.mp4",
                channel: "All things alphabetical"),
            "The genius logic")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "Canal - S01E012 - Otro título.mkv"),
            "Otro título")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "s01e1 - Título corto.mp4"),
            "Título corto")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "[S01E01] Título entre corchetes.mp4"),
            "Título entre corchetes")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "Serie S01E01 El capítulo bueno.mp4"),
            "El capítulo bueno")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "Serie - El capítulo bueno - S01E01.mp4"),
            "El capítulo bueno")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "T01E02 - En español.mp4"),
            "En español")
        // Canal repetido sin código de episodio, al principio o al final.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(
                name: "Jaime Altozano - Por qué suena así",
                channel: "Jaime Altozano"),
            "Por qué suena así")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(
                name: "Por qué suena así - Jaime Altozano",
                channel: "Jaime Altozano"),
            "Por qué suena así")
        // Sin canal ni episodio no se toca: la segunda parte es título.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "Vídeo suelto.mp4"),
            "Vídeo suelto")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "La historia - Parte 2.mp4"),
            "La historia - Parte 2")
        // Nunca vacío.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "Canal - S01E001.mp4",
                                      channel: "Canal"),
            "Canal - S01E001")
        // Fecha inicial fuera, en sus formatos habituales.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(
                name: "2026-11-18 - Feijóo Responde a las preguntas.mp4"),
            "Feijóo Responde a las preguntas")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "18/11/2026 - Título con fecha.mp4"),
            "Título con fecha")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "[2026-11-18] Título entre corchetes.mp4"),
            "Título entre corchetes")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(
                name: "Canal - 2026-11-18 - Título tras canal y fecha.mp4",
                channel: "Canal"),
            "Título tras canal y fecha")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(
                name: "2026-11-18 - Canal - S01E003 - Título completo.mp4",
                channel: "Canal"),
            "Título completo")
        // Un año suelto no es fecha: se queda.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "2026 - Lo que viene.mp4"),
            "2026 - Lo que viene")
        // Ejemplo real: fecha inicial y hashtag con número al final.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(
                name: "2026-11-18 - Feijóo Responde sobre Vox, la Dana y la Inmigración | #ESDLB 718"),
            "Feijóo Responde sobre Vox, la Dana y la Inmigración")
        // Fecha al final y hashtag pegado sin separador de tramo.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "Título bueno - 2026-11-18.mp4"),
            "Título bueno")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "Título bueno #ESDLB 718.mp4"),
            "Título bueno")
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "#ESDLB 718 - Título bueno.mp4"),
            "Título bueno")
        // Canal en tramo intermedio y separadores sobrantes.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(
                name: "2026-11-18 - Canal - Título bueno | Canal",
                channel: "Canal"),
            "Título bueno")
        // Un "#1" legítimo se conserva.
        XCTAssertEqual(
            PureLogic.cleanVideoTitle(name: "El número #1 de la lista.mp4"),
            "El número #1 de la lista")
    }

    // Descripción por trozos para leerla con ▲ ▼ en la ficha.
    func testDescriptionChunks() {
        XCTAssertEqual(PureLogic.descriptionChunks(""), [])
        XCTAssertEqual(PureLogic.descriptionChunks("Hola mundo"), ["Hola mundo"])
        let long = (1...40).map { "palabra\($0)" }.joined(separator: " ")
        let chunks = PureLogic.descriptionChunks(long, maxChars: 60)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 60 })
        XCTAssertEqual(chunks.joined(separator: " "), long)
        // Párrafos separados, sin trozos vacíos.
        XCTAssertEqual(
            PureLogic.descriptionChunks("Uno.\n\nDos.\nTres."),
            ["Uno.", "Dos.", "Tres."])
    }

    // v0.6: subtítulos con ▲ ▼ en el reproductor de vídeo.
    func testCycleSubtitle() {
        let langs = ["es", "en"]
        XCTAssertEqual(PureLogic.cycleSubtitle(current: "off", options: langs, step: 1), "es")
        XCTAssertEqual(PureLogic.cycleSubtitle(current: "es", options: langs, step: 1), "en")
        XCTAssertEqual(PureLogic.cycleSubtitle(current: "en", options: langs, step: 1), "off")
        XCTAssertEqual(PureLogic.cycleSubtitle(current: "off", options: langs, step: -1), "en")
        XCTAssertEqual(PureLogic.cycleSubtitle(current: "fr", options: langs, step: 1), "es")
        XCTAssertEqual(PureLogic.cycleSubtitle(current: "es", options: [], step: 1), "off")
    }

    func testSubtitleLabel() {
        XCTAssertEqual(PureLogic.subtitleLabel("es"), "Español")
        XCTAssertEqual(PureLogic.subtitleLabel("en"), "Inglés")
        XCTAssertEqual(PureLogic.subtitleLabel("off"), "Desactivados")
        XCTAssertEqual(PureLogic.subtitleLabel("ja"), "JA")
    }

    func testClock() {
        XCTAssertEqual(PureLogic.clock(0), "0:00")
        XCTAssertEqual(PureLogic.clock(65), "1:05")
        XCTAssertEqual(PureLogic.clock(3725), "1:02:05")
        XCTAssertEqual(PureLogic.clock(.nan), "0:00")
    }

    func testPreviousRestartsTrack() {
        XCTAssertTrue(PureLogic.previousRestartsTrack(elapsed: 10, index: 3))
        XCTAssertFalse(PureLogic.previousRestartsTrack(elapsed: 1, index: 3))
        XCTAssertTrue(PureLogic.previousRestartsTrack(elapsed: 1, index: 0))
    }

    func testAccumulateSeek() {
        XCTAssertEqual(PureLogic.accumulateSeek(previous: 0, lastAt: nil, now: 100, step: 10), 10)
        XCTAssertEqual(PureLogic.accumulateSeek(previous: 10, lastAt: 100, now: 100.5, step: 10), 20)
        XCTAssertEqual(PureLogic.accumulateSeek(previous: 20, lastAt: 100, now: 105, step: 10), 10)
        XCTAssertEqual(PureLogic.accumulateSeek(previous: 20, lastAt: 100, now: 100.5, step: -10), -10)
        XCTAssertEqual(PureLogic.seekLabel(30), "+30 s")
        XCTAssertEqual(PureLogic.seekLabel(-20), "−20 s")
    }

    // Scrubbing con el pad: recorrido, destino acotado, gesto horizontal
    // y aviso de destino más allá de lo generado (HLS progresivo).
    func testScrubbing() {
        XCTAssertEqual(PureLogic.scrubSpan(duration: 120), 60)     // mínimo 1 min
        XCTAssertEqual(PureLogic.scrubSpan(duration: 1200), 600)   // mitad
        XCTAssertEqual(PureLogic.scrubSpan(duration: 7200), 900)   // máximo 15 min
        XCTAssertEqual(PureLogic.scrubSpan(duration: 0), 60)
        // Deslizamiento completo a la derecha en un vídeo de 20 min: +10 min.
        XCTAssertEqual(PureLogic.scrubTarget(from: 60, fraction: 1, duration: 1200), 660)
        XCTAssertEqual(PureLogic.scrubTarget(from: 60, fraction: 0.5, duration: 1200), 360)
        XCTAssertEqual(PureLogic.scrubTarget(from: 60, fraction: -1, duration: 1200), 0)
        // Nunca pasa del final ni baja de cero.
        XCTAssertEqual(PureLogic.scrubTarget(from: 1100, fraction: 1, duration: 1200), 1199)
        XCTAssertEqual(PureLogic.scrubTarget(from: 30, fraction: .nan, duration: 1200), 30)
        XCTAssertTrue(PureLogic.isHorizontalScrub(width: 80, height: 10))
        XCTAssertTrue(PureLogic.isHorizontalScrub(width: -80, height: 20))
        XCTAssertFalse(PureLogic.isHorizontalScrub(width: 10, height: 80))
        XCTAssertFalse(PureLogic.isHorizontalScrub(width: 5, height: 0))
        XCTAssertEqual(PureLogic.scrubDeltaLabel(from: 60, target: 90), "+30 s")
        XCTAssertEqual(PureLogic.scrubDeltaLabel(from: 60, target: 30), "−30 s")
        XCTAssertEqual(PureLogic.scrubDeltaLabel(from: 60, target: 660), "+10:00")
        XCTAssertEqual(PureLogic.scrubDeltaLabel(from: 60, target: 60), "Sin mover")
        XCTAssertTrue(PureLogic.beyondBuffered(target: 600, bufferedEnd: 300))
        XCTAssertFalse(PureLogic.beyondBuffered(target: 302, bufferedEnd: 300))
        XCTAssertFalse(PureLogic.beyondBuffered(target: 600, bufferedEnd: 0))
    }

    // Mejora 2: cada pestaña declara sus botones con acción; sin
    // duplicados y con Ver/Descargar/Después donde tocan.
    func testCatalogoBotonesPorPestana() {
        let keys = PureLogic.tabButtons.map { $0.tab + "/" + $0.id }
        XCTAssertEqual(Set(keys).count, keys.count, "botones duplicados en el catálogo")
        for tab in ["Buscar", "YouTube"] {
            let ids = Set(PureLogic.buttons(tab: tab).map { $0.id })
            XCTAssertTrue(ids.isSuperset(of: ["ver", "descargar", "despues"]), tab)
        }
        for tab in ["Inicio", "Vídeos", "Música", "Radio", "Podcasts", "Shorts"] {
            XCTAssertFalse(PureLogic.buttons(tab: tab).isEmpty, tab)
        }
        let player = Set(PureLogic.buttons(tab: "Reproductor").map { $0.id })
        XCTAssertTrue(player.isSuperset(of: ["pausa", "parar"]))
        XCTAssertTrue(PureLogic.tabButtons.allSatisfy { !$0.label.isEmpty })
    }

    // Mejora 3: aviso de versión nueva solo si es de verdad más nueva.
    func testIsNewerVersion() {
        XCTAssertTrue(PureLogic.isNewerVersion(latest: "0.8.4", current: "0.8.3"))
        XCTAssertTrue(PureLogic.isNewerVersion(latest: "v0.9.0", current: "0.8.9"))
        XCTAssertTrue(PureLogic.isNewerVersion(latest: "0.8.10", current: "0.8.9"))
        XCTAssertFalse(PureLogic.isNewerVersion(latest: "0.8.3", current: "0.8.3"))
        XCTAssertFalse(PureLogic.isNewerVersion(latest: "0.8.2", current: "0.8.3"))
        XCTAssertFalse(PureLogic.isNewerVersion(latest: "", current: "0.8.3"))
    }

    func testSigningWarningSoloSinRenovacionY48h() {
        XCTAssertNil(PureLogic.signingWarning(
            secondsRemaining: 72 * 3600, autoRenew: nil,
            when: "23 dic 2026, 12:00"))
        XCTAssertNil(PureLogic.signingWarning(
            secondsRemaining: 12 * 3600, autoRenew: true,
            when: "21 dic 2026, 0:00"))
        let warning = PureLogic.signingWarning(
            secondsRemaining: 12 * 3600, autoRenew: nil,
            when: "21 dic 2026, 0:00")
        XCTAssertTrue(warning?.contains("21 dic 2026, 0:00") == true)
        XCTAssertTrue(warning?.contains("dockge") == true)
        XCTAssertNotNil(PureLogic.signingWarning(
            secondsRemaining: -60, autoRenew: true,
            when: "20 dic 2026, 11:00"))
    }

    func testPanelDegradedMessageEnLlano() {
        let msg = PureLogic.panelDegradedMessage(error: "HTTP 500 en /api/health")
        XCTAssertFalse(msg.contains("HTTP"))
        XCTAssertTrue(msg.contains("Radio, podcasts y TV siguen"))
    }

    func testPlainMessageQuitaTecnicismos() {
        let m = PureLogic.plainMessage("El descargador no responde en http://192.168.8.113:8090")
        XCTAssertFalse(m.contains("192.168"))
        XCTAssertFalse(m.contains("http"))
        XCTAssertTrue(m.contains("encendido"))
        XCTAssertEqual(PureLogic.plainMessage("Sin resultados"), "Sin resultados")
        XCTAssertEqual(PureLogic.plainMessage(""), "")
        XCTAssertTrue(PureLogic.plainMessage("Error: boom").contains("Inténtalo otra vez"))
    }

    func testActionConfirmationVisible() {
        XCTAssertTrue(PureLogic.actionConfirmation("descargar").hasPrefix("✓"))
        XCTAssertTrue(PureLogic.actionConfirmation("despues").contains("Ver después"))
        XCTAssertTrue(PureLogic.actionConfirmation("seguir").contains("Siguiendo"))
        XCTAssertTrue(PureLogic.actionConfirmation("favorita").contains("favoritas"))
    }

    func testOrderedHomeSectionsPorUsoYFijo() {
        let fixed = ["continue", "favorites", "albums"]
        let scores = ["continue": 1, "favorites": 9, "albums": 9]
        // Continuar viendo siempre primero; el resto aprende por uso.
        XCTAssertEqual(PureLogic.orderedHomeSections(
            fixed, scores: scores, byUsage: true),
            ["continue", "favorites", "albums"])
        XCTAssertEqual(PureLogic.orderedHomeSections(
            ["favorites", "albums", "history"],
            scores: ["favorites": 1, "albums": 9, "history": 5],
            byUsage: true),
            ["albums", "history", "favorites"])
        XCTAssertEqual(PureLogic.orderedHomeSections(
            fixed, scores: scores, byUsage: false), fixed)
        // Con muy poco uso no se mueve nada.
        XCTAssertEqual(PureLogic.orderedHomeSections(
            fixed, scores: ["albums": 2], byUsage: true), fixed)
        XCTAssertEqual(PureLogic.orderedByUsage(
            ["A", "B"], counts: ["B": 6], byUsage: true), ["B", "A"])
    }

    func testHomeSectionsSimple() {
        // Inicio reducido: como mucho tres filas, orden fijo.
        XCTAssertEqual(PureLogic.homeSections(
            hasContinue: true, hasNews: true, hasLatest: true),
            ["continue", "news", "latest"])
        XCTAssertEqual(PureLogic.homeSections(
            hasContinue: false, hasNews: true, hasLatest: false),
            ["news"])
        XCTAssertEqual(PureLogic.homeSections(
            hasContinue: false, hasNews: false, hasLatest: false), [])
        // Añadidos sin repetir lo de arriba ni duplicados.
        XCTAssertEqual(PureLogic.homeLatestIds(
            ["a", "b", "c", "b", "d"], excluding: ["b"]), ["a", "c", "d"])
        XCTAssertEqual(PureLogic.homeLatestIds(
            ["a", "b", "c"], excluding: [], limit: 2), ["a", "b"])
    }

    func testWaitingLabelHabla() {
        XCTAssertEqual(PureLogic.waitingLabel("Buscando…", elapsedSeconds: 1),
                       "Buscando…")
        XCTAssertEqual(PureLogic.waitingLabel("Buscando…", elapsedSeconds: 5),
                       "Buscando… (5 s)")
        XCTAssertTrue(PureLogic.waitingLabel("Buscando…", elapsedSeconds: 20)
            .contains("Sigue trabajando"))
    }

    func testUndoMessage() {
        XCTAssertEqual(PureLogic.undoMessage("Radio X"), "Quitado: Radio X")
        XCTAssertEqual(PureLogic.undoMessage("  "), "Quitado.")
    }

    func testScrubSensitivity() {
        XCTAssertEqual(PureLogic.scrubSensitivityFactor("slow"), 0.4)
        // Normal un poco más baja que la 1.0.6 (factor 1).
        XCTAssertEqual(PureLogic.scrubSensitivityFactor("normal"), 0.7)
        XCTAssertEqual(PureLogic.scrubSensitivityFactor("fast"), 1.25)
        XCTAssertEqual(PureLogic.scrubSensitivityFactor("otra"), 0.7)
        XCTAssertEqual(PureLogic.scrubTarget(from: 60, fraction: 1,
                                             duration: 1200,
                                             sensitivity: "slow"), 300)
        XCTAssertEqual(PureLogic.scrubTarget(from: 60, fraction: 1,
                                             duration: 1200,
                                             sensitivity: "normal"), 480)
        XCTAssertEqual(PureLogic.scrubThumbKey(target: 62), 12)
        XCTAssertEqual(PureLogic.scrubThumbKey(target: -5), 0)
    }

    func testChaptersDescriptionAndNormalize() {
        let desc = """
        Mira el vídeo
        0:00 Intro
        1:23 - El tema
        [12:34] Cierre
        59:59 Extra
        """
        let chapters = PureLogic.parseDescriptionChapters(desc)
        XCTAssertEqual(chapters.map { $0.title },
                       ["Intro", "El tema", "Cierre", "Extra"])
        XCTAssertEqual(chapters[2].start, 754)
        XCTAssertEqual(PureLogic.currentChapterIndex(
            chapters: chapters, elapsed: 100), 1)
        XCTAssertEqual(PureLogic.currentChapterIndex(
            chapters: chapters, elapsed: 0), 0)
        // Sin empezar al principio no son capítulos.
        XCTAssertTrue(PureLogic.parseDescriptionChapters(
            "5:00 Tarde\n9:00 Más").isEmpty)
        // Duplicados pegados y sin título.
        let norm = PureLogic.normalizeChapters([
            .init(start: 10, title: ""),
            .init(start: 12, title: "Pegado"),
            .init(start: 60, title: "Dos"),
        ])
        XCTAssertEqual(norm.count, 2)
        XCTAssertEqual(norm[0].title, "Capítulo 1")
        XCTAssertTrue(PureLogic.normalizeChapters(
            [.init(start: 0, title: "Solo")]).isEmpty)
    }

    func testGroupedTabs() {
        let all = ["Inicio", "Buscar", "Música", "Radio", "Vídeos",
                   "YouTube", "TV", "Podcasts", "Descargas", "Ajustes",
                   "Ayuda"]
        let counts = ["Vídeos": 30, "YouTube": 25, "Radio": 20,
                      "Música": 15, "TV": 2, "Podcasts": 1,
                      "Descargas": 3, "Ayuda": 0]
        let grouped = PureLogic.groupedTabs(all: all, counts: counts,
                                            enabled: true)
        XCTAssertEqual(grouped.grouped, ["TV", "Podcasts", "Descargas", "Ayuda"])
        XCTAssertTrue(grouped.visible.contains("Inicio"))
        XCTAssertTrue(grouped.visible.contains("Buscar"))
        XCTAssertTrue(grouped.visible.contains("Ajustes"))
        XCTAssertFalse(grouped.visible.contains("TV"))
        // Reversible y sin uso suficiente no agrupa.
        XCTAssertTrue(PureLogic.groupedTabs(
            all: all, counts: counts, enabled: false).grouped.isEmpty)
        XCTAssertTrue(PureLogic.groupedTabs(
            all: all, counts: ["Vídeos": 3], enabled: true).grouped.isEmpty)
    }

    // MARK: 1.1.0

    func testProgresoIdaYVuelta() throws {
        let local: [String: Any] = [
            "pos:Canal/La clave del éxito.mp4": 754.6, "watched:b.mp4": true,
            "watched:c.mp4": false, "podpos:https://x/ep1": 90.0, "podheard:ep2": true,
            "pos:corto.mp4": 3.0, "position": 99.0, "ytQuality": "1080"]
        let payload = PureLogic.progressPayload(local)
        XCTAssertEqual(payload.compactMap { $0["id"] as? String },
                       ["podheard:ep2", "podpos:https://x/ep1",
                        "pos:Canal/La clave del éxito.mp4", "watched:b.mp4"])
        // Pasa por JSON, como en la copia de verdad.
        let json = try JSONSerialization.jsonObject(
            with: JSONSerialization.data(withJSONObject: payload))
        let back = PureLogic.progressToRestore(json, local: [:])
        XCTAssertEqual(back.marks, ["podheard:ep2", "watched:b.mp4"])
        XCTAssertEqual(back.positions, ["podpos:https://x/ep1": 90,
                                        "pos:Canal/La clave del éxito.mp4": 754])
    }

    func testProgresoNoPisaLoDeLaTele() {
        let copy: [[String: Any]] = [["id": "pos:a", "v": 100], ["id": "pos:b", "v": 100],
                                     ["id": "watched:c", "v": 1], ["id": "ytdlBase", "v": 7],
                                     ["id": "pos:d", "v": ""]]
        let r = PureLogic.progressToRestore(
            copy, local: ["pos:a": 300.0, "watched:b": true, "watched:c": false])
        XCTAssertTrue(r.marks.isEmpty)
        XCTAssertTrue(r.positions.isEmpty)
        // Copias antiguas, sin progreso.
        XCTAssertTrue(PureLogic.progressToRestore(nil, local: [:]).marks.isEmpty)
    }

    func testDireccionesDePlexSinToken() {
        let server = "http://10.0.0.5:32400"
        let url = server + "/library/parts/1/f.flac?X-Plex-Token=ficticio"
        XCTAssertEqual(PureLogic.plexRelative(url, server: server), "/library/parts/1/f.flac")
        XCTAssertNil(PureLogic.plexRelative("https://podcast/ep.mp3", server: server))
        XCTAssertNil(PureLogic.plexRelative(url, server: ""))
        XCTAssertEqual(PureLogic.withoutPlexToken("http://a/b?x=1&X-Plex-Token=t&y=2"), "http://a/b?x=1&y=2")
        XCTAssertEqual(PureLogic.withoutPlexToken("http://a/b"), "http://a/b")
        // Al recuperar la cola valen el servidor y el token de ahora.
        XCTAssertEqual(PureLogic.plexAbsolute("/a", server: "http://nuevo", token: "t2"),
                       "http://nuevo/a?X-Plex-Token=t2")
        XCTAssertEqual(PureLogic.plexAbsolute("/a?x=1", server: "http://nuevo", token: "t2"),
                       "http://nuevo/a?x=1&X-Plex-Token=t2")
    }

    func testColaGuardada() {
        XCTAssertEqual(PureLogic.queueWindow(count: 10, index: 3), 0..<10)
        XCTAssertEqual(PureLogic.queueWindow(count: 2000, index: 0), 0..<500)
        XCTAssertEqual(PureLogic.queueWindow(count: 2000, index: 1000), 950..<1450)
        XCTAssertEqual(PureLogic.queueWindow(count: 2000, index: 1999), 1500..<2000)
        func start(_ index: Int, _ key: String?) -> [Double] {
            let r = PureLogic.queueStart(keys: ["a", "b", "a"], index: index,
                                         positionKey: key, seconds: 42)
            return [Double(r.index), r.seconds]
        }
        XCTAssertEqual(start(2, "a"), [2, 42])   // repetida: la del índice
        XCTAssertEqual(start(0, "b"), [1, 42])   // la posición es más reciente
        XCTAssertEqual(start(1, "z"), [1, 0])
        XCTAssertEqual(start(9, nil), [2, 0])
    }

    func testFallosDePlex() {
        XCTAssertNil(PlexFailure.from(status: 200))
        XCTAssertEqual(PlexFailure.from(status: 401), .unauthorized)
        XCTAssertEqual(PlexFailure.from(status: 503), .http(503))
        XCTAssertTrue(PlexFailure.unreachable.message.contains("no responde"))
    }

    func testEmisorasDelDirectorioYDelPanel() {
        func parse(_ json: String) -> [String]? {
            PureLogic.parseStations(Data(json.utf8))?.map { $0.name + "|" + $0.url }
        }
        XCTAssertEqual(parse(#"""
            [{"name":" SER ","url":"http://a","url_resolved":"http://b","country":"Spain"},
             {"name":"Sin resolver","url":"http://c","url_resolved":"","country":""},
             {"name":"Repetida","url":"http://b"}, {"name":"","url":"http://d"}, {"name":"Sin url"}]
            """#), ["SER (Spain)|http://b", "Sin resolver|http://c"])
        XCTAssertEqual(parse(#"[{"name":"SER (Spain)","url":"http://b"}]"#), ["SER (Spain)|http://b"])
        // Vacío es «no hay»; un error no lo es.
        XCTAssertEqual(parse("[]"), [])
        XCTAssertNil(parse(#"{"error":"caído"}"#))
        XCTAssertNil(parse("<html>"))
    }

    func testResumenDeEpisodioSinEtiquetas() {
        XCTAssertEqual(PureLogic.plainSummary("<p>Hola</p>"), "Hola")
        XCTAssertEqual(PureLogic.plainSummary(String(repeating: "a", count: 500)).count, 400)
    }

    func testBuscarCanalesTDT() {
        let names = ["La 1", "La 2", "La 2 Canarias", "La 2Cat", "Antena 3", "Canal 24 horas",
                     "Télé Málaga", "TV Mediterráneo"]
        let channels = names.map {
            TVChannel(name: $0, group: "", logo: "", tvgId: "", streams: [])
        }
        func find(_ q: String) -> [String] {
            PureLogic.filterChannels(channels, query: q).map { $0.name }
        }
        let la2 = ["La 2", "La 2 Canarias", "La 2Cat"]
        for q in ["la 2", "LA 2", "la2", "  La   2 ", "la\u{00A0}2", "la 2\u{200B}"] {
            XCTAssertEqual(find(q), la2, q)
        }
        XCTAssertEqual(find("antena"), ["Antena 3"])
        XCTAssertEqual(find("tena"), ["Antena 3"])
        XCTAssertEqual(find("tele malaga"), ["Télé Málaga"])
        XCTAssertEqual(find("MEDITERRÁNEO"), ["TV Mediterráneo"])
        XCTAssertEqual(find("canarias 2"), ["La 2 Canarias"])
        XCTAssertEqual(find("zzz"), [])
        XCTAssertEqual(find(""), names)
        XCTAssertEqual(find("   "), names)
    }

    func testTelemadridDesdeListaExtra() {
        func ch(_ n: String, _ g: String = "") -> TVChannel {
            TVChannel(name: n, group: g, logo: "", tvgId: "", streams: ["https://x"])
        }
        let main = [ch("La 1"), ch("LaOtra")]
        let extra = [ch("Telemadrid HD (1080p)", "General;Public"),
                     ch("Telemadrid INT (720p)"), ch("La 1"), ch("Otro canal")]
        let merged = PureLogic.mergeExtraChannels(main, extra: extra, wanted: ["telemadrid"])
        XCTAssertEqual(merged.map { $0.name },
                       ["La 1", "LaOtra", "Telemadrid HD (1080p)", "Telemadrid INT (720p)"])
        XCTAssertEqual(merged[2].group, "Autonómicas")
        XCTAssertEqual(PureLogic.filterChannels(merged, query: "telemadrid").count, 2)
    }

    func testCancionQueFallaSeReintentaAntesDeSaltarla() {
        func step(_ attempts: Int, convert: Bool = true, converted: Bool = false)
            -> PureLogic.TrackRecovery {
            PureLogic.trackRecovery(attempts: attempts, canConvert: convert, converted: converted)
        }
        XCTAssertEqual(step(0), .retry(after: 0.8))
        XCTAssertEqual(step(1), .retry(after: 2))
        XCTAssertEqual(step(2), .convert)
        XCTAssertEqual(step(2, convert: false), .skip)   // podcasts
        XCTAssertEqual(step(0, converted: true), .skip)
    }

    func testCanalEnDirectoNoSeReiniciaMientrasCarga() {
        func step(stuck: Double, noData: Double = 0, ahead: Double = 0,
                  failed: Bool = false, forced: Bool = false) -> PureLogic.LiveRecovery {
            PureLogic.liveRecovery(stuck: stuck, noData: noData, ahead: ahead,
                                   failed: failed, forced: forced)
        }
        XCTAssertEqual(step(stuck: 0), .wait)
        XCTAssertEqual(step(stuck: 15), .wait)              // lento, pero llega
        XCTAssertEqual(step(stuck: 6, ahead: 5), .force)
        XCTAssertEqual(step(stuck: 8, ahead: 5, forced: true), .wait)
        XCTAssertEqual(step(stuck: 13, ahead: 5, forced: true), .reconnect)
        XCTAssertEqual(step(stuck: 12, noData: 11), .reconnect)
        XCTAssertEqual(step(stuck: 31, ahead: 20, forced: true), .reconnect)
        XCTAssertEqual(step(stuck: 1, failed: true), .wait)
        XCTAssertEqual(step(stuck: 5, failed: true), .reconnect)
    }

    func testCanalMuertoDejaDeReintentarse() {
        func step(_ failures: Int, _ onStream: Int, played: Bool = true,
                  streams: Int = 1) -> PureLogic.LiveRetry {
            PureLogic.liveRetry(failures: failures, onStream: onStream,
                                hasPlayed: played, streams: streams)
        }
        XCTAssertEqual(step(1, 1), .retry(after: 0))
        XCTAssertEqual(step(3, 3), .retry(after: 5))
        XCTAssertEqual(step(5, 5, played: false), .retry(after: 20))
        XCTAssertEqual(step(6, 6), .giveUp)
        XCTAssertEqual(step(1, 1, played: false, streams: 2), .nextStream)
        XCTAssertEqual(step(2, 2, streams: 2), .retry(after: 2))
        XCTAssertEqual(step(3, 3, streams: 2), .nextStream)
        XCTAssertEqual(step(7, 1, played: false, streams: 4), .nextStream)
        XCTAssertEqual(step(8, 1, played: false, streams: 4), .giveUp)
    }

    func testOrdenDeFavoritosDeTV() {
        let channels = ["La 1", "La 2", "Antena 3", "Cuatro"].map {
            TVChannel(name: $0, group: "", logo: "", tvgId: "", streams: [])
        }
        func names(_ order: [String]) -> [String] {
            PureLogic.orderedFavorites(channels, favorites: ["La 1", "Antena 3", "Cuatro"],
                                       order: order).map { $0.name }
        }
        XCTAssertEqual(names([]), ["La 1", "Antena 3", "Cuatro"])
        XCTAssertEqual(names(["Cuatro"]), ["Cuatro", "La 1", "Antena 3"])
        XCTAssertEqual(names(["Ya no está", "Cuatro", "La 2", "La 1"]),
                       ["Cuatro", "La 1", "Antena 3"])
        XCTAssertEqual(PureLogic.moved(["a", "b", "c"], id: "c", to: 1), ["a", "c", "b"])
        XCTAssertEqual(PureLogic.moved(["a", "b", "c"], id: "a", to: 9), ["b", "c", "a"])
        XCTAssertEqual(PureLogic.moved(["a", "b"], id: "a", to: -1), ["a", "b"])
        XCTAssertEqual(PureLogic.moved(["a", "b"], id: "z", to: 0), ["a", "b"])
    }

    func testArtistaYReinicioDeLaCola() {
        func line(_ artist: String, _ album: String) -> String {
            PureLogic.trackLine(artist: artist, album: album, fallback: "Otro")
        }
        XCTAssertEqual(line("Vetusta Morla", "Mapas"), "Vetusta Morla · Mapas")
        XCTAssertEqual(line("Blur", "Blur"), "Blur")
        XCTAssertEqual(line("Blur", ""), "Blur")
        XCTAssertEqual(line("", "Mapas"), "Otro")
        XCTAssertEqual(PureLogic.restartIndex(index: 9, count: 10), 0)
        XCTAssertEqual(PureLogic.restartIndex(index: 0, count: 1), 0)
        XCTAssertEqual(PureLogic.restartIndex(index: 9, count: 12), 10)
    }

    func testCancionConvertidaPorPlex() throws {
        XCTAssertTrue(PureLogic.needsConversion(fileExtension: "OGG"))
        XCTAssertTrue(PureLogic.needsConversion(fileExtension: "wma"))
        for ok in ["mp3", "flac", "m4a", "wav", ""] {
            XCTAssertFalse(PureLogic.needsConversion(fileExtension: ok), ok)
        }
        let path = PureLogic.plexConversionPath(ratingKey: "42", session: "s1", clientID: "app")
        let url = PureLogic.plexAbsolute(path, server: "http://10.0.0.5:32400", token: "ficticio")
        let comps = try XCTUnwrap(URLComponents(string: url))
        XCTAssertEqual(comps.path, "/music/:/transcode/universal/start.m3u8")
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] { query[item.name] = item.value }
        XCTAssertEqual(query["path"], "/library/metadata/42")
        XCTAssertEqual(query["directPlay"], "0")
        XCTAssertEqual(query["X-Plex-Token"], "ficticio")
        // El perfil lleva «&» y «=» dentro: no pueden partir la dirección.
        XCTAssertEqual(query["X-Plex-Client-Profile-Extra"],
                       "add-transcode-target(type=musicProfile&context=streaming"
                       + "&protocol=hls&container=mpegts&audioCodec=aac)")
    }

    // MARK: 1.2.0

    func testElegirPestanas() {
        let all = ["Inicio", "Buscar", "Música", "Radio", "Vídeos", "YouTube",
                   "TV", "Podcasts", "Descargas", "Ajustes", "Ayuda"]
        let counts = ["Vídeos": 30, "YouTube": 25, "Radio": 20, "Música": 15,
                      "TV": 2, "Podcasts": 1, "Descargas": 3]
        func split(_ pinned: String = "", _ hidden: String = "", enabled: Bool = true,
                   counts used: [String: Int]? = nil) -> (visible: [String], grouped: [String]) {
            PureLogic.groupedTabs(all: all, counts: used ?? counts, enabled: enabled,
                                  pinned: pinned, hidden: hidden)
        }
        // Tres fijadas dejan un hueco, para la automática más usada.
        XCTAssertEqual(split("Podcasts,TV,Radio").visible,
                       ["Inicio", "Buscar", "Radio", "Vídeos", "TV", "Podcasts", "Ajustes"])
        // Cinco fijadas: se ven todas y ninguna automática.
        let five = split("Podcasts,TV,Radio,Música,Ayuda")
        XCTAssertEqual(five.visible, ["Inicio", "Buscar", "Música", "Radio", "TV",
                                      "Podcasts", "Ajustes", "Ayuda"])
        XCTAssertEqual(five.grouped, ["Vídeos", "YouTube", "Descargas"])
        // Oculta es oculta, con la agrupación encendida o apagada.
        for enabled in [true, false] {
            let r = split("", "YouTube", enabled: enabled)
            XCTAssertFalse((r.visible + r.grouped).contains("YouTube"))
        }
        XCTAssertTrue(split("", "YouTube", enabled: false).grouped.isEmpty)
        // El uso de una oculta no ayuda a llegar al mínimo.
        XCTAssertTrue(split("", "YouTube", counts: ["YouTube": 50, "Radio": 5]).grouped.isEmpty)
        // Fijas y nombres desconocidos: como si no se hubiera tocado nada.
        let odd = split("Karaoke", "Inicio, Buscar,Ajustes,Otra")
        XCTAssertEqual(odd.visible, split().visible)
        XCTAssertEqual(odd.grouped, split().grouped)
        // Fijada y oculta a la vez: gana fijada.
        XCTAssertTrue(split("TV", "TV").visible.contains("TV"))
    }

    func testCambiarModoDePestana() {
        var lists = PureLogic.settingTabMode("TV", to: .pinned, pinned: "Radio", hidden: "TV,Otra")
        XCTAssertEqual(lists.pinned, "Radio,TV")
        XCTAssertEqual(lists.hidden, "Otra")
        lists = PureLogic.settingTabMode("TV", to: .hidden, pinned: lists.pinned, hidden: lists.hidden)
        XCTAssertEqual(PureLogic.tabMode("TV", pinned: lists.pinned, hidden: lists.hidden), .hidden)
        lists = PureLogic.settingTabMode("TV", to: .automatic, pinned: lists.pinned, hidden: lists.hidden)
        XCTAssertEqual(PureLogic.tabMode("TV", pinned: lists.pinned, hidden: lists.hidden), .automatic)
        XCTAssertEqual(lists.pinned, "Radio")
    }

    func testPestanaAbiertaAlCambiarElReparto() {
        func open(_ tab: String, _ grouped: [String]) -> String {
            PureLogic.selectedTab(tab, visible: ["Inicio", "Radio", "Ajustes"], grouped: grouped)
        }
        XCTAssertEqual(open("Radio", ["TV"]), "Radio")
        XCTAssertEqual(open("TV", ["TV"]), "Más")
        XCTAssertEqual(open("Más", ["TV"]), "Más")
        XCTAssertEqual(open("Más", []), "Inicio")
        XCTAssertEqual(open("YouTube", ["TV"]), "Inicio")
    }
}
