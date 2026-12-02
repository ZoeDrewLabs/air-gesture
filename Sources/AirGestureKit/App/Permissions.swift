import AppKit
import AVFoundation
import ApplicationServices

/// Câmera (ver a mão) e Acessibilidade (mexer o cursor e clicar). Nada aqui muda ajustes sozinho: o macOS pergunta
/// e a pessoa decide; o app só abre o painel certo dos Ajustes.
@MainActor
enum Permissions {
    static var camera: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }

    /// Acessibilidade concedida (sem mostrar nada).
    static var accessibility: Bool { AXIsProcessTrusted() }

    static var allGranted: Bool { camera == .authorized && accessibility }

    static func requestCamera() async -> Bool {
        switch camera {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    /// Mostra o pedido do macOS (uma vez) e põe o Air Gesture na lista de Acessibilidade.
    static func requestAccessibility() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openCameraSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private static func open(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }
}
