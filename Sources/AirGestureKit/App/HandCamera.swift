import AppKit
import AVFoundation
import Vision
import CoreGraphics

// MARK: - Câmera + Vision + escolha da mão + sessão do cursor (tudo numa fila serial, fora da MainActor)
//
// Adaptado do `GestureCameraFeed`: `AVCaptureSession` → `VNDetectHumanHandPoseRequest` (até 2 mãos) → `HandLock`
// (mão principal; a outra só assume com a principal fora da imagem) → `AirGestureSession` → `EventPoster`.

/// Configuração que o menu muda ao vivo.
public struct AirSettings: Sendable, Equatable {
    /// 1 = direita, -1 = esquerda, 0 = a primeira que aparecer.
    public var mainHand: Int = 1
    public var scrollEnabled = true
    public var minimizeEnabled = true
    /// Cursor mais devagar perto de botões, campos, abas, botões da janela e dentro de caixas de diálogo.
    public var targetBrake = true
    /// "Modo econômico (MacBook Air)" (Fase 6, 07/12/2026; padrão LIGADO): fps adaptativo 60/30/15 com histerese,
    /// recorte em volta da mão travada, 1 mão por quadro (varredura de 2 mãos 1×/s) e teto pelo calor / Pouca Energia.
    public var economyMode = true
    public init() {}
}

/// O que o menu mostra (vem da fila da câmera, ~4×/s).
public struct AirStatus: Sendable, Equatable {
    public var running = false
    public var activity: AirActivity = .noHand
    public var fps: Double = 0
    public var hand: Int?   // 1 direita, -1 esquerda, 0 desconhecida, nil ninguém
    /// Taxa que o Vision está lendo agora (modo econômico; 0 = não informado).
    public var visionFPS: Int = 0
    /// Calor / Pouca Energia estão segurando a taxa.
    public var throttled = false
}

final class HandCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    // Tudo abaixo de `frameQueue` só é tocado NELA (por isso @unchecked Sendable).
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let controlQueue = DispatchQueue(label: "airgesture.camera.control")
    private let frameQueue = DispatchQueue(label: "airgesture.vision", qos: .userInteractive)
    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()
    // MARK: Motor leve (Fase 6) — só na `frameQueue`. Ver `LightEngine.swift`.
    private var light = LightEngine()
    private var thermalCap = 60
    private var thermalCheckedAt: TimeInterval = -.infinity
    private var deviceFPS = 0
    private let mouse = VirtualMouseConfig()
    private var handLock = HandLock()
    private let probe = TargetProbe()
    private let snapProbe = SnapProbe()
    /// Pinça no canto da janela + arrastar = redimensionar pelo AX (fila própria; 03/12/2026).
    private let resizer = WindowResizeDriver()
    private var air: AirGestureSession?
    private var settings = AirSettings()
    private var lastEmittedTime: TimeInterval = -.infinity
    private var lastFrame: TimeInterval = 0
    private var fps: Double = 0
    private var lastStatusAt: TimeInterval = 0
    private var lastStatus = AirStatus()
    private var layoutAt: TimeInterval = -.infinity
    private var doubleClickInterval: TimeInterval = 0.5
    private var savedFormat: (device: AVCaptureDevice, format: AVCaptureDevice.Format, minD: CMTime, maxD: CMTime)?

    private let onStatus: @Sendable (AirStatus) -> Void

    // MARK: Detector de presença (vindo do N.O.A.H., 02/12/2026) — estado só na `frameQueue`.
    // Ninguém na frente 30 s = o Vision das mãos para (só rosto + tronco 1×/s); +120 s, tela dormindo ou Mac bloqueado
    // = a câmera fecha e abre 1,5 s a cada 8 s para conferir; 2 conferências vendo alguém = a mão volta.
    private var presence = PresenceGate()
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let humanRequest: VNDetectHumanRectanglesRequest = {
        let r = VNDetectHumanRectanglesRequest()
        r.upperBodyOnly = true
        return r
    }()
    private var lastPresenceCheck: TimeInterval = 0
    private var lastHandAt: TimeInterval = 0
    private var feedOn = false
    private var screenAsleep = false
    private var probeGen = 0
    private var screenObservers: [(NotificationCenter, NSObjectProtocol)] = []

    /// Tela dormiu/bloqueou (true) ou acordou (false).
    func setScreenAsleep(_ asleep: Bool) {
        frameQueue.async { [self] in
            screenAsleep = asleep
            guard feedOn else { return }
            if let l = presence.screen(asleep: asleep, at: ProcessInfo.processInfo.systemUptime) { presenceChanged(l) }
            else if !asleep, presence.level != .deep { setSessionRunning(true) }
        }
    }

    private func presenceChanged(_ l: PresenceGate.Level) {
        switch l {
        case .present, .absent:
            probeGen &+= 1
            setSessionRunning(!screenAsleep)
        case .deep:
            setSessionRunning(false)
            scheduleProbe()
        }
        var st = lastStatus
        st.activity = l == .present ? .noHand : .away
        lastStatus = st
        onStatus(st)
    }

    private func setSessionRunning(_ on: Bool) {
        controlQueue.async { [self] in
            if on, !session.isRunning, !session.inputs.isEmpty { session.startRunning() }
            if !on, session.isRunning { session.stopRunning() }
        }
    }

    private func scheduleProbe() {
        probeGen &+= 1
        let gen = probeGen
        frameQueue.asyncAfter(deadline: .now() + presence.probeEvery) { [self] in
            guard gen == probeGen, feedOn, !screenAsleep, presence.level == .deep else { return }
            lastPresenceCheck = 0
            lastCameraCheck = 0
            cameraTick(ProcessInfo.processInfo.systemUptime)
            setSessionRunning(true)
            frameQueue.asyncAfter(deadline: .now() + presence.probeFor + 0.6) { [self] in
                guard gen == probeGen, feedOn, presence.level == .deep else { return }
                setSessionRunning(false)
                scheduleProbe()
            }
        }
    }

    /// Rosto ou tronco no quadro?
    private func personSeen(_ handler: VNImageRequestHandler) -> Bool {
        try? handler.perform([faceRequest, humanRequest])
        return !(faceRequest.results ?? []).isEmpty || (humanRequest.results ?? []).contains { $0.confidence > 0.5 }
    }

    private func watchScreen() {
        guard screenObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter, dist = DistributedNotificationCenter.default()
        func watch(_ c: NotificationCenter, _ name: Notification.Name, asleep: Bool) {
            let o = c.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.setScreenAsleep(asleep) }
            screenObservers.append((c, o))
        }
        watch(ws, NSWorkspace.screensDidSleepNotification, asleep: true)
        watch(ws, NSWorkspace.screensDidWakeNotification, asleep: false)
        watch(ws, NSWorkspace.sessionDidResignActiveNotification, asleep: true)
        watch(ws, NSWorkspace.sessionDidBecomeActiveNotification, asleep: false)
        watch(dist, Notification.Name("com.apple.screenIsLocked"), asleep: true)
        watch(dist, Notification.Name("com.apple.screenIsUnlocked"), asleep: false)
    }

    init(onStatus: @escaping @Sendable (AirStatus) -> Void) {
        self.onStatus = onStatus
        super.init()
        // iPhone desconectado (cabo puxado): sem quadros não há conferência — confere na hora.
        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil,
                                               queue: nil) { [weak self] _ in self?.checkCameraNow() }
    }

    func apply(_ s: AirSettings) {
        frameQueue.async { [self] in
            settings = s
            if light.enabled != s.economyMode { light.reset(); light.enabled = s.economyMode; request.regionOfInterest = HandRegion.full }
            air?.scrollEnabled = s.scrollEnabled
            air?.minimizeEnabled = s.minimizeEnabled
            air?.brakeEnabled = s.targetBrake
            air?.mainHand = s.mainHand
            if !s.targetBrake { air?.brake.reset() }
        }
    }

    /// Câmera embutida do Mac primeiro; senão uma externa; por último a padrão. Com `iPhone`: a câmera de Continuidade
    /// do iPhone (só usada com o iPhone no cabo USB — `GestureCameraChooser`).
    private static func pickDevice(iPhone: Bool = false) -> AVCaptureDevice? {
        if iPhone { return continuityDevice() }
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external],
                                                     mediaType: .video, position: .unspecified).devices
        if let d = found.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? found.first { return d }
        // iPhone só pelo cabo (`cameraTick`): nunca uma câmera de Continuidade por aqui.
        let d = AVCaptureDevice.default(for: .video)
        return d?.deviceType == .continuityCamera ? nil : d
    }

    /// Preferências locais (defaults write app.airgesture.AirGesture …): `AirGestureIPhoneUDID` = só ESSE iPhone no cabo
    /// conta; `AirGestureIPhoneModel` = só a câmera desse modelo (ex.: "iPhone14,5" = iPhone 13). Vazio = qualquer iPhone.
    private static var iPhoneUDID: String { UserDefaults.standard.string(forKey: "AirGestureIPhoneUDID") ?? "" }
    private static var iPhoneModel: String { UserDefaults.standard.string(forKey: "AirGestureIPhoneModel") ?? "" }

    private static func continuityDevice() -> AVCaptureDevice? {
        let model = iPhoneModel
        return AVCaptureDevice.DiscoverySession(deviceTypes: [.continuityCamera], mediaType: .video, position: .unspecified)
            .devices.first { $0.isConnected && (model.isEmpty || $0.modelID == model) }
    }

    private static func visionSettings(_ device: AVCaptureDevice, maxWidth: Int) -> [String: Any] {
        var vs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        if dims.width > Int32(maxWidth), dims.width > 0, dims.height > 0 {
            vs[kCVPixelBufferWidthKey as String] = maxWidth
            vs[kCVPixelBufferHeightKey as String] = Int((Double(maxWidth) * Double(dims.height) / Double(dims.width) / 2).rounded()) * 2
        }
        return vs
    }

    // MARK: Câmera do iPhone pelo cabo (vindo do N.O.A.H., 02/12/2026): iPhone só no USB; 30 s sem mão nele = está na
    // mesa → câmera do Mac, até o cabo sair e voltar. Decisão na fila do Vision; troca na fila de controle.
    private var chooser = GestureCameraChooser()
    private var lastCameraCheck: TimeInterval = 0
    private var cameraSwitching = false

    private func cameraTick(_ now: TimeInterval) {
        guard !cameraSwitching, now - lastCameraCheck >= 3 else { return }
        lastCameraCheck = now
        let usb = IPhoneUSB.connected(serial: Self.iPhoneUDID)
        let available = usb && Self.continuityDevice() != nil
        guard let to = chooser.update(usb: usb, iPhoneAvailable: available, lastHand: lastHandAt, at: now) else { return }
        cameraSwitching = true
        let run = feedOn && !screenAsleep && presence.level != .deep
        controlQueue.async { [self] in
            let ok = replaceInput(iPhone: to == .iPhone)
            if run, !session.isRunning, !session.inputs.isEmpty { session.startRunning() }
            frameQueue.async { [self] in
                cameraSwitching = false
                deviceFPS = mouse.cameraFPS   // `replaceInput` pôs a câmera nova na taxa cheia
                if !ok, to == .iPhone { chooser.iPhoneFailed(at: ProcessInfo.processInfo.systemUptime) }
                let t = ProcessInfo.processInfo.systemUptime
                presence = PresenceGate(now: t)
                lastHandAt = max(lastHandAt, t - 5)
            }
        }
    }

    private func replaceInput(iPhone: Bool) -> Bool {
        guard let device = Self.pickDevice(iPhone: iPhone) else { return false }
        if (session.inputs.first as? AVCaptureDeviceInput)?.device == device { return true }
        guard let input = try? AVCaptureDeviceInput(device: device) else { return false }
        restoreFormat()
        session.beginConfiguration()
        let old = session.inputs
        for i in old { session.removeInput(i) }
        guard session.canAddInput(input) else {
            for i in old where session.canAddInput(i) { session.addInput(i) }
            session.commitConfiguration()
            return false
        }
        session.addInput(input)
        output.videoSettings = Self.visionSettings(device, maxWidth: mouse.visionMaxWidth)
        session.commitConfiguration()
        if !device.isInUseByAnotherApplication { applyFrameRate(device, want: Double(mouse.cameraFPS)) }   // chamada: formato intocado
        return true
    }

    private func checkCameraNow() {
        frameQueue.async { [self] in
            guard feedOn else { return }
            lastCameraCheck = 0
            cameraTick(ProcessInfo.processInfo.systemUptime)
        }
    }

    /// Liga a câmera. `completion` recebe false se não deu (sem câmera / sem permissão).
    func start(doubleClickInterval: TimeInterval, completion: @escaping @Sendable (Bool) -> Void) {
        frameQueue.async { [self] in
            self.doubleClickInterval = doubleClickInterval
            air = nil; handLock.reset(); lastEmittedTime = -.infinity; lastFrame = 0; fps = 0
            light.reset(); light.enabled = settings.economyMode; thermalCheckedAt = -.infinity
            deviceFPS = mouse.cameraFPS; request.regionOfInterest = HandRegion.full
            let now = ProcessInfo.processInfo.systemUptime
            presence = PresenceGate(now: now); lastHandAt = now; feedOn = true; probeGen &+= 1
            watchScreen()
        }
        controlQueue.async { [self] in
            let wantIPhone = IPhoneUSB.connected(serial: Self.iPhoneUDID)
            guard let device = (wantIPhone ? Self.pickDevice(iPhone: true) : nil) ?? Self.pickDevice(),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                completion(false); return
            }
            let onIPhone = device.deviceType == .continuityCamera
            frameQueue.async { [self] in
                let t = ProcessInfo.processInfo.systemUptime
                chooser = GestureCameraChooser(); chooser.begin(onIPhone ? .iPhone : .mac, at: t); lastCameraCheck = t
            }
            session.beginConfiguration()
            for i in session.inputs { session.removeInput(i) }
            for o in session.outputs { session.removeOutput(o) }
            guard session.canAddInput(input) else { session.commitConfiguration(); completion(false); return }
            session.addInput(input)
            if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
            output.alwaysDiscardsLateVideoFrames = true
            // O Vision recebe no máximo 960 px de largura (mesma proporção): menos atraso.
            output.videoSettings = Self.visionSettings(device, maxWidth: mouse.visionMaxWidth)
            output.setSampleBufferDelegate(self, queue: frameQueue)
            guard session.canAddOutput(output) else { session.commitConfiguration(); completion(false); return }
            session.addOutput(output)
            session.commitConfiguration()
            if !device.isInUseByAnotherApplication { applyFrameRate(device, want: Double(mouse.cameraFPS)) }   // chamada: formato intocado
            session.startRunning()
            completion(session.isRunning)
        }
    }

    func stop(completion: (@Sendable () -> Void)? = nil) {
        frameQueue.async { [self] in feedOn = false; probeGen &+= 1 }
        controlQueue.async { [self] in
            output.setSampleBufferDelegate(nil, queue: nil)
            if session.isRunning { session.stopRunning() }
            restoreFormat()
            session.beginConfiguration()
            for i in session.inputs { session.removeInput(i) }
            for o in session.outputs { session.removeOutput(o) }
            session.commitConfiguration()
            frameQueue.async { [self] in
                // Pinça/arrasto em andamento: solta o botão (nada fica "preso" apertado).
                if let a = air, a.engine.phase == .pressed || a.engine.phase == .dragging {
                    EventPoster.post(.leftUp(a.engine.cursor, clicks: 1))
                }
                air = nil
                lastStatus = AirStatus()
                onStatus(lastStatus)
                completion?()
            }
        }
    }

    /// Até 60 quadros/s, se a câmera tiver um formato assim (≥ 640 px). Sem formato = fica no padrão (30).
    /// O núcleo mede tudo em tempo, então vale nas duas taxas. O formato de antes volta no `stop()`.
    private func applyFrameRate(_ device: AVCaptureDevice, want: Double) {
        guard want > 30 else { return }
        let candidates = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width >= 640 && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= want - 0.5 }
        }
        guard let best = candidates.min(by: {
            let a = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            let b = CMVideoFormatDescriptionGetDimensions($1.formatDescription)
            return Int(a.width) * Int(a.height) < Int(b.width) * Int(b.height)
        }), (try? device.lockForConfiguration()) != nil else { return }
        if savedFormat == nil {
            savedFormat = (device, device.activeFormat, device.activeVideoMinFrameDuration, device.activeVideoMaxFrameDuration)
        }
        device.activeFormat = best
        let d = CMTime(value: 1, timescale: CMTimeScale(want.rounded()))
        device.activeVideoMinFrameDuration = d
        device.activeVideoMaxFrameDuration = d
        device.unlockForConfiguration()
    }

    private func restoreFormat() {
        guard let s = savedFormat else { return }
        savedFormat = nil
        guard (try? s.device.lockForConfiguration()) != nil else { return }
        s.device.activeFormat = s.format
        s.device.activeVideoMinFrameDuration = s.minD
        s.device.activeVideoMaxFrameDuration = s.maxD
        s.device.unlockForConfiguration()
    }

    // MARK: Quadros (fila do Vision)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        if lastFrame > 0 { fps += (1 / max(now - lastFrame, 0.004) - fps) * 0.05 }
        lastFrame = now
        cameraTick(now)
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Tempo da captura (relógio monotônico); quadro velho/fora de ordem é descartado.
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let captured = pts.isValid ? pts.seconds : now
        let time = abs(captured - now) < 0.5 ? captured : now
        guard time > lastEmittedTime else { return }
        lastEmittedTime = time

        if air == nil || now - layoutAt > 2 {
            layoutAt = now
            if air == nil {
                var a = AirGestureSession(layout: .active(), cursor: Self.systemCursor() ?? CGPoint(x: 400, y: 300),
                                          doubleClickInterval: doubleClickInterval)
                a.scrollEnabled = settings.scrollEnabled
                a.minimizeEnabled = settings.minimizeEnabled
                a.cornerResizeEnabled = VirtualMouseConfig.fromDefaults().windowCornerResizeEnabled
                a.brakeEnabled = settings.targetBrake
                a.mainHand = settings.mainHand
                air = a
            } else {
                air?.engine.layout = .active()   // monitor ligado/desligado no meio do uso
            }
        }

        // Motor leve (modo econômico): teto pelo calor/Pouca Energia (lido a cada 2 s), taxa adaptativa e recorte.
        if now - thermalCheckedAt >= 2 {
            thermalCheckedAt = now
            let pi = ProcessInfo.processInfo
            thermalCap = ThermalGovernor.cap(thermal: ThermalLevel(pi.thermalState), lowPower: pi.isLowPowerModeEnabled,
                                            economy: light.enabled)
        }
        let demand: FrameDemand = (air?.engine.engaged ?? false) || (air?.busy ?? false) ? .active
            : (now - lastHandAt < 1 ? .watching : .idle)
        let plan = light.plan(at: now, demand: demand, cap: thermalCap)
        // Câmera a 30 quando o Vision lê ≤ 30 (menos trabalho no sensor/ISP); volta a 60 na hora.
        let wantDevice = plan.fps >= 60 ? mouse.cameraFPS : min(30, mouse.cameraFPS)
        if wantDevice != deviceFPS { deviceFPS = wantDevice; setDeviceRate(wantDevice) }
        guard plan.process else { emitStatus(now, plan: plan); return }
        request.maximumHandCount = plan.maxHands
        request.regionOfInterest = plan.region
        let toImage: (CGPoint) -> CGPoint = { [unowned self] p in light.toImage(p, plan: plan) }

        var frame = AirHandFrame(time: time, sample: nil, confidence: 0)
        var controlled: [CGPoint]?
        var handsSeen = 0
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up, options: [:])
        // Presença: ninguém na frente = o Vision das mãos não roda (só rosto + tronco 1×/s).
        if !presence.tracksHands {
            if now - lastPresenceCheck >= presence.absentCheckEvery {
                lastPresenceCheck = now
                if let l = presence.observe(person: personSeen(handler), at: now) { presenceChanged(l) }
            }
            if !presence.tracksHands { return }
        } else if let l = presence.tick(at: now) {
            presenceChanged(l); return
        }
        if (try? handler.perform([request])) != nil {
            let hands = (request.results ?? []).filter { $0.confidence > mouse.observationMinConfidence }
            handsSeen = hands.count
            if !hands.isEmpty { lastHandAt = now; _ = presence.observe(person: true, at: now) }
            else if now - lastHandAt > 5, now - lastPresenceCheck >= presence.presentCheckEvery {
                lastPresenceCheck = now
                if let l = presence.observe(person: personSeen(handler), at: now) { presenceChanged(l) }
            }
            let candidates: [HandLock.Candidate] = hands.map { o in
                let side = o.chirality == .right ? 1 : (o.chirality == .left ? -1 : 0)
                let w = try? o.recognizedPoint(.wrist), m = try? o.recognizedPoint(.middleMCP)
                let both = (w.map { $0.confidence > 0.15 } ?? false) && (m.map { $0.confidence > 0.15 } ?? false)
                // Pulso primeiro: é ele que decide se os pontos do recorte vêm relativos à região (`RegionCoordinateProbe`).
                let wl = both ? toImage(w?.location ?? .zero) : .zero, ml = both ? toImage(m?.location ?? .zero) : .zero
                let c: CGPoint? = both ? CGPoint(x: (wl.x + ml.x) / 2, y: (wl.y + ml.y) / 2) : nil
                return HandLock.Candidate(chirality: side, palmY: c?.y, palm: c)
            }
            handLock.primary = settings.mainHand
            if let pick = handLock.choose(candidates, at: time, busy: air?.busy ?? false),
               let raw = try? hands[pick].recognizedPoints(.all) {
                var pts: [HandJoint: CGPoint] = [:]
                for (name, joint) in Self.jointMap {
                    if let p = raw[name], p.confidence > mouse.jointMinConfidence { pts[joint] = toImage(p.location) }
                }
                controlled = Array(pts.values)
                var s = HandSample(points: pts, time: time)
                s.confidence = hands[pick].confidence
                s.hand = handLock.controlID ?? 0
                s.side = handLock.locked ?? 0   // palma virada: qual mão é
                // A outra mão (zoom com as duas mãos): a de maior confiança que não é a escolhida.
                if let o = hands.indices.filter({ $0 != pick }).max(by: { hands[$0].confidence < hands[$1].confidence }),
                   let rawO = try? hands[o].recognizedPoints(.all) {
                    var op: [HandJoint: CGPoint] = [:]
                    for (name, joint) in Self.jointMap {
                        if let p = rawO[name], p.confidence > mouse.jointMinConfidence { op[joint] = toImage(p.location) }
                    }
                    if op.count >= 15 { s.support = op }
                }
                frame = AirHandFrame(time: time, sample: s, confidence: s.confidence)
            }
        }
        light.observed(plan, hands: handsSeen, controlled: controlled, wrist: frame.sample?.points[.wrist], at: now)

        let cursorNow = Self.systemCursor()
        air?.step(frame, systemCursor: cursorNow) { o in
            switch o {
            case .resizeWindow, .resizeEnded:
                resizer.onMinSize = { [weak self] size in self?.air?.setResizeMinSize(size) }
                resizer.handle(o, replyQueue: frameQueue)
            case .scroll:
                snapProbe.invalidate()   // a fileira debaixo do cursor andou: a leitura guardada não vale mais
                EventPoster.post(o)
            default:
                EventPoster.post(o)
            }
        }

        // Freio perto de alvo: o que há debaixo (e um pouco à frente) do cursor, lido pela Acessibilidade.
        if settings.targetBrake, let a = air, a.engine.engaged, frame.sample != nil {
            probe.maybeProbe(cursor: a.engine.cursor, velocity: a.cursorVelocity, at: time, replyQueue: frameQueue) { [weak self] hit in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.air?.brake.found(frame: hit.frame, inDialog: hit.inDialog, at: now)
                for b in hit.windowButtons {
                    self.air?.brake.found(frame: CGRect(x: b.x - 7, y: b.y - 7, width: 14, height: 14), inDialog: false, at: now)
                }
                if hit.windowButtons.count == 3 { self.air?.setWindowButtons(hit.windowButtons) }
            }
        }
        // Ímãs: Dock e a fileira debaixo do cursor (lista, abas, barra de ícones, barra de rolagem).
        // A janela também serve à zona do canto (redimensionar pela pinça), mesmo com os ímãs desligados.
        if let a = air, a.snapEnabled || a.cornerResizeEnabled, a.engine.engaged, frame.sample != nil {
            snapProbe.maybeRead(cursor: a.engine.cursor, wantRow: a.wantsRow, wantWindow: a.wantsWindow || a.wantsCornerWindow,
                                at: time, replyQueue: frameQueue,
                                dock: { [weak self] d in
                                    guard let self else { return }
                                    if let d { self.air?.setDock(d.items, vertical: d.vertical) } else { self.air?.setDock([], vertical: true) }
                                },
                                row: { [weak self] r in
                                    guard let self else { return }
                                    self.air?.setRow(r?.items ?? [], vertical: r?.vertical ?? true, track: r?.track ?? false, grid: r?.grid ?? false)
                                },
                                window: { [weak self] w in self?.air?.setWindow(w) },
                                windowHit: { [weak self] h in self?.resizer.lastHit = h })
        }

        emitStatus(now, plan: plan)
    }

    private func emitStatus(_ now: TimeInterval, plan: LightPlan) {
        guard now - lastStatusAt >= 0.25 else { return }
        lastStatusAt = now
        var st = AirStatus(running: true, activity: air?.activity ?? .noHand, fps: fps,
                           hand: handLock.controlID == nil ? nil : handLock.locked)
        if light.enabled { st.visionFPS = plan.fps; st.throttled = thermalCap < AdaptiveFrameRate.tiers.last! }
        lastStatus = st
        onStatus(st)
    }

    /// Modo econômico: muda só a taxa da câmera (o formato escolhido por `applyFrameRate` fica), se ele aceitar.
    private func setDeviceRate(_ want: Int) {
        controlQueue.async { [self] in
            guard savedFormat != nil, let device = (session.inputs.first as? AVCaptureDeviceInput)?.device,
                  !device.isInUseByAnotherApplication,
                  device.activeFormat.videoSupportedFrameRateRanges.contains(where: {
                      $0.minFrameRate <= Double(want) + 0.5 && $0.maxFrameRate >= Double(want) - 0.5
                  }),
                  (try? device.lockForConfiguration()) != nil else { return }
            let d = CMTime(value: 1, timescale: CMTimeScale(want))
            device.activeVideoMinFrameDuration = d
            device.activeVideoMaxFrameDuration = d
            device.unlockForConfiguration()
        }
    }

    /// Posição do cursor do sistema em coordenadas globais do Quartz (qualquer thread).
    static func systemCursor() -> CGPoint? { CGEvent(source: nil)?.location }

    private static let jointMap: [(VNHumanHandPoseObservation.JointName, HandJoint)] = [
        (.wrist, .wrist),
        (.thumbCMC, .thumbCMC), (.thumbMP, .thumbMP), (.thumbIP, .thumbIP), (.thumbTip, .thumbTip),
        (.indexMCP, .indexMCP), (.indexPIP, .indexPIP), (.indexDIP, .indexDIP), (.indexTip, .indexTip),
        (.middleMCP, .middleMCP), (.middlePIP, .middlePIP), (.middleDIP, .middleDIP), (.middleTip, .middleTip),
        (.ringMCP, .ringMCP), (.ringPIP, .ringPIP), (.ringDIP, .ringDIP), (.ringTip, .ringTip),
        (.littleMCP, .littleMCP), (.littlePIP, .littlePIP), (.littleDIP, .littleDIP), (.littleTip, .littleTip),
    ]
}

// MARK: - Eventos do sistema (fila serial: a ordem desce → arrasta → sobe é mantida)

enum EventPoster {
    /// Marca dos eventos sintéticos do Air Gesture ("AIRG").
    static let marker: Int64 = 0x4149_5247
    private static let queue = DispatchQueue(label: "airgesture.events", qos: .userInteractive)

    static func post(_ o: AirOutput) {
        // Só valores Sendable atravessam: o CGEvent nasce dentro da fila.
        queue.async {
            let src = CGEventSource(stateID: .hidSystemState)
            var events: [CGEvent?] = []
            switch o {
            case .move(let p):
                events.append(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
            case .leftDragged(let p):
                events.append(CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left))
            case .leftDown(let p, let n), .leftUp(let p, let n):
                let down: Bool = { if case .leftDown = o { return true }; return false }()
                let e = CGEvent(mouseEventSource: src, mouseType: down ? .leftMouseDown : .leftMouseUp,
                                mouseCursorPosition: p, mouseButton: .left)
                e?.setIntegerValueField(.mouseEventClickState, value: n)
                events.append(e)
            case .scroll(let px):
                events.append(CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 1, wheel1: px, wheel2: 0, wheel3: 0))
            case .showDesktop:
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: 99, keyDown: down)   // F3 = Mostrar Mesa
                    e?.flags = .maskSecondaryFn
                    events.append(e)
                }
            case .zoom(let zoomIn):
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: zoomIn ? 24 : 27, keyDown: down)   // ⌘= / ⌘−
                    e?.flags = .maskCommand
                    events.append(e)
                }
            case .rightClick(let p):
                for type in [CGEventType.rightMouseDown, .rightMouseUp] {
                    events.append(CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .right))
                }
            case .resizeWindow, .resizeEnded:
                break   // aplicado pelo `WindowResizeDriver` (Acessibilidade), não por evento
            case .minimizeWindow:
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: 46, keyDown: down)   // ⌘M
                    e?.flags = .maskCommand
                    events.append(e)
                }
            }
            for e in events.compactMap({ $0 }) {
                e.setIntegerValueField(.eventSourceUserData, value: marker)
                e.post(tap: .cghidEventTap)
            }
        }
    }
}
