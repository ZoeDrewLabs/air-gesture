import AppKit
import AVFoundation

/// Ponto de entrada (chamado por `Sources/AirGesture/main.swift`).
public enum AirGestureMain {
    @MainActor private static var delegate: AppDelegate?

    @MainActor public static func run() {
        let app = NSApplication.shared
        let d = AppDelegate()
        delegate = d
        app.delegate = d
        app.setActivationPolicy(.accessory)   // só na barra de menus (sem ícone no Dock)
        app.run()
    }
}

/// App de barra de menus: liga/desliga, mão principal, rolagem, permissões e ajuda.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let menu = NSMenu()
    private var camera: HandCamera!
    private var status = AirStatus()
    private var wantsOn = false
    private var starting = false
    private var accessibilityTimer: Timer?
    private let defaults = UserDefaults.standard

    private var settings: AirSettings {
        var s = AirSettings()
        s.mainHand = defaults.object(forKey: "mainHand") as? Int ?? 1
        s.scrollEnabled = defaults.object(forKey: "scrollEnabled") as? Bool ?? true
        s.minimizeEnabled = defaults.object(forKey: "minimizeEnabled") as? Bool ?? true
        s.targetBrake = defaults.object(forKey: "targetBrake") as? Bool ?? true
        s.economyMode = defaults.object(forKey: "economyMode") as? Bool ?? true
        return s
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Machine learning da mão (dedos, intenção, zooms): aprende no uso e retreina sozinho, sem piora.
        if let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            NodeLearner.shared.enable(at: dir.appendingPathComponent("AirGesture/aprendizado.json"))
        }
        camera = HandCamera { [weak self] st in
            Task { @MainActor in self?.statusChanged(st) }
        }
        camera.apply(settings)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        menu.delegate = self
        item.menu = menu
        refreshIcon()

        if !defaults.bool(forKey: "didOnboard") {
            showWelcome()
        } else if defaults.object(forKey: "wasOn") as? Bool ?? true {
            turnOn(interactive: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        let done = DispatchSemaphore(value: 0)
        camera.stop { done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: Ligar / desligar

    private func turnOn(interactive: Bool) {
        wantsOn = true
        defaults.set(true, forKey: "wasOn")
        guard !status.running, !starting else { return }
        Task { await startIfAllowed(interactive: interactive) }
    }

    private func turnOff() {
        wantsOn = false
        defaults.set(false, forKey: "wasOn")
        stopAccessibilityWait()
        camera.stop()
        status = AirStatus()
        refreshIcon()
    }

    private func startIfAllowed(interactive: Bool) async {
        // 1. Câmera
        if Permissions.camera == .notDetermined {
            _ = await Permissions.requestCamera()
        }
        guard Permissions.camera == .authorized else {
            wantsOn = false
            refreshIcon()
            if interactive || Permissions.camera == .denied { explainCameraDenied() }
            return
        }
        // 2. Acessibilidade (mexer o cursor e clicar)
        guard Permissions.accessibility else {
            explainAccessibility()
            Permissions.requestAccessibility()
            waitForAccessibility()
            return
        }
        // 3. Liga
        starting = true
        refreshIcon()
        camera.apply(settings)
        camera.start(doubleClickInterval: NSEvent.doubleClickInterval) { [weak self] ok in
            Task { @MainActor in
                guard let self else { return }
                self.starting = false
                if ok {
                    self.status.running = true
                } else {
                    self.wantsOn = false
                    self.alert("Não foi possível ligar a câmera",
                               "Confira se o Mac tem câmera e se outro app não está usando ela sozinho. Depois tente “Ligar” de novo.")
                }
                self.refreshIcon()
            }
        }
    }

    /// Fica olhando (1×/s, até 3 min) se a pessoa marcou o Air Gesture em Acessibilidade; marcou = liga.
    private func waitForAccessibility() {
        stopAccessibilityWait()
        let started = Date()
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in
                guard let self else { return }
                if Permissions.accessibility {
                    self.stopAccessibilityWait()
                    if self.wantsOn { Task { await self.startIfAllowed(interactive: false) } }
                } else if Date().timeIntervalSince(started) > 180 {
                    self.stopAccessibilityWait()
                }
            }
        }
    }

    private func stopAccessibilityWait() {
        accessibilityTimer?.invalidate()
        accessibilityTimer = nil
    }

    private func statusChanged(_ st: AirStatus) {
        guard wantsOn else { return }
        status = st
        refreshIcon()
    }

    // MARK: Ícone e menu

    private func refreshIcon() {
        let on = status.running || starting
        let name = on ? "hand.point.up.left.fill" : "hand.point.up.left"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Air Gesture")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.appearsDisabled = !on
        item.button?.toolTip = on ? "Air Gesture: ligado — \(status.activity.rawValue)" : "Air Gesture: desligado"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let on = status.running || starting

        let title = NSMenuItem(title: on ? "Air Gesture: ligado" : "Air Gesture: desligado", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        if status.running {
            var line = status.activity.rawValue
            if let h = status.hand { line += h == 1 ? " · mão direita" : (h == -1 ? " · mão esquerda" : "") }
            if status.fps > 1 { line += String(format: " · %.0f qps", status.fps) }
            if status.visionFPS > 0 { line += " · lendo \(status.visionFPS)/s" + (status.throttled ? " (calor/energia)" : "") }
            let st = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            st.isEnabled = false
            menu.addItem(st)
        }
        menu.addItem(.separator())
        menu.addItem(entry(on ? "Desligar" : "Ligar", #selector(toggle), key: "l"))
        menu.addItem(.separator())

        let hands = NSMenu()
        for (label, v) in [("Direita (a esquerda só sem a direita)", 1), ("Esquerda (a direita só sem a esquerda)", -1),
                           ("Qualquer uma (a primeira que aparecer)", 0)] {
            let i = entry(label, #selector(pickHand(_:)))
            i.tag = v
            i.state = settings.mainHand == v ? .on : .off
            hands.addItem(i)
        }
        let handsItem = NSMenuItem(title: "Mão principal", action: nil, keyEquivalent: "")
        handsItem.submenu = hands
        menu.addItem(handsItem)

        let scroll = entry("Rolar com 2 dedos", #selector(toggleScroll))
        scroll.state = settings.scrollEnabled ? .on : .off
        menu.addItem(scroll)
        let minimize = entry("Agarrar e jogar minimiza a janela", #selector(toggleMinimize))
        minimize.state = settings.minimizeEnabled ? .on : .off
        menu.addItem(minimize)
        let brake = entry("Frear perto de botões e caixas de diálogo", #selector(toggleBrake))
        brake.state = settings.targetBrake ? .on : .off
        menu.addItem(brake)
        let economy = entry("Modo econômico (MacBook Air)", #selector(toggleEconomy))
        economy.state = settings.economyMode ? .on : .off
        economy.toolTip = "Lê a mão a 60/30/15 quadros por segundo conforme o uso, só em volta da mão e menos quando o Mac esquenta ou está em Pouca Energia."
        menu.addItem(economy)

        menu.addItem(.separator())
        menu.addItem(entry("Como usar…", #selector(showHelp)))
        menu.addItem(entry("Permissões…", #selector(showPermissions)))
        menu.addItem(entry("Sobre o Air Gesture", #selector(showAbout)))
        menu.addItem(.separator())
        menu.addItem(entry("Sair", #selector(quit), key: "q"))
    }

    private func entry(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func toggle() { (status.running || starting) ? turnOff() : turnOn(interactive: true) }

    @objc private func pickHand(_ sender: NSMenuItem) {
        defaults.set(sender.tag, forKey: "mainHand")
        camera.apply(settings)
    }

    @objc private func toggleScroll() {
        defaults.set(!settings.scrollEnabled, forKey: "scrollEnabled")
        camera.apply(settings)
    }

    @objc private func toggleMinimize() {
        defaults.set(!settings.minimizeEnabled, forKey: "minimizeEnabled")
        camera.apply(settings)
    }

    @objc private func toggleBrake() {
        defaults.set(!settings.targetBrake, forKey: "targetBrake")
        camera.apply(settings)
    }

    @objc private func toggleEconomy() {
        defaults.set(!settings.economyMode, forKey: "economyMode")
        camera.apply(settings)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Janelas de texto

    private func showWelcome() {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Boas-vindas ao Air Gesture"
        a.informativeText = """
        O Air Gesture deixa você mexer o cursor do Mac com a mão, na frente da câmera.

        Ele vai pedir duas permissões:
        • Câmera — para ver a sua mão. As imagens ficam só no seu Mac: nada é gravado nem enviado.
        • Acessibilidade — para mover o cursor, clicar e rolar.

        O ícone da mão fica na barra de menus, lá em cima: por ele você liga, desliga e vê como usar.
        """
        a.addButton(withTitle: "Continuar")
        a.addButton(withTitle: "Agora não")
        let r = a.runModal()
        defaults.set(true, forKey: "didOnboard")
        if r == .alertFirstButtonReturn {
            turnOn(interactive: true)
            showHelp()
        }
    }

    private func explainAccessibility() {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Falta a permissão de Acessibilidade"
        a.informativeText = """
        Para mexer o cursor e clicar, o macOS pede que você autorize o Air Gesture em:
        Ajustes do Sistema › Privacidade e Segurança › Acessibilidade.

        Ligue a chave do “Air Gesture” na lista (se ele não aparecer, use o “+” e escolha o app na pasta Aplicativos). \
        Assim que a chave estiver ligada, o Air Gesture liga sozinho.
        """
        a.addButton(withTitle: "Abrir Ajustes")
        a.addButton(withTitle: "Depois")
        if a.runModal() == .alertFirstButtonReturn { Permissions.openAccessibilitySettings() }
    }

    private func explainCameraDenied() {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "O Air Gesture não tem acesso à câmera"
        a.informativeText = """
        Sem a câmera ele não vê a sua mão. Libere em:
        Ajustes do Sistema › Privacidade e Segurança › Câmera › Air Gesture.

        Depois, clique em “Ligar” no menu da mão.
        """
        a.addButton(withTitle: "Abrir Ajustes")
        a.addButton(withTitle: "Depois")
        if a.runModal() == .alertFirstButtonReturn { Permissions.openCameraSettings() }
    }

    @objc private func showPermissions() {
        NSApp.activate()
        let cam: String = {
            switch Permissions.camera {
            case .authorized: return "liberada ✓"
            case .notDetermined: return "ainda não pedida"
            default: return "negada ✗"
            }
        }()
        let ax = Permissions.accessibility ? "liberada ✓" : "não liberada ✗"
        let a = NSAlert()
        a.messageText = "Permissões"
        a.informativeText = """
        Câmera: \(cam)
        Acessibilidade: \(ax)

        As duas ficam em Ajustes do Sistema › Privacidade e Segurança. \
        Se você atualizou o Air Gesture e o cursor parou de obedecer, desligue e ligue de novo a chave dele em \
        Acessibilidade (ou remova com “−” e adicione outra vez).
        """
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Abrir Acessibilidade")
        a.addButton(withTitle: "Abrir Câmera")
        switch a.runModal() {
        case .alertSecondButtonReturn: Permissions.openAccessibilitySettings()
        case .alertThirdButtonReturn: Permissions.openCameraSettings()
        default: break
        }
    }

    @objc private func showHelp() {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Como usar"
        a.informativeText = """
        Sente a uns 40–80 cm da câmera, com a mão na frente do peito (abaixo do rosto).

        • Mover o cursor: aponte com o indicador e mova a mão. Mão parada = cursor parado.
          Perto de botões, campos e caixas de diálogo o cursor anda mais devagar (mira mais fácil).
        • Clicar: encoste o polegar no indicador (pinça) e solte.
        • Clique duplo: duas pinças rápidas no mesmo lugar.
        • Arrastar / selecionar: pince, mova com os dedos juntos e abra para soltar.
        • Rolar: indicador e médio esticados. Apontou para cima, a página sobe; para baixo, desce; voltou ao meio, para.
        • Reposicionar a mão sem mexer o cursor: feche a mão (punho), leve para onde quiser, abra de novo.
        • Minimizar a janela: mão aberta → feche o punho → empurrão rápido para a direita.

        A mão principal (direita, por padrão) manda. A outra só assume quando a principal sai da imagem por 1 segundo.
        O mouse e o trackpad continuam funcionando juntos.
        Para parar: menu da mão › Desligar (⌘L com o menu aberto).
        """
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    @objc private func showAbout() {
        NSApp.activate()
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let a = NSAlert()
        a.messageText = "Air Gesture \(v)"
        a.informativeText = "Controle do cursor do Mac pela mão, na webcam. Tudo roda no seu Mac (Vision da Apple): nenhuma imagem sai dele."
        a.addButton(withTitle: "OK")
        a.runModal()
    }
}
