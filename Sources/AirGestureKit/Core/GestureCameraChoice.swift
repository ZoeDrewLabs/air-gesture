import Foundation
import IOKit

// MARK: - Câmera do Air Gesture: iPhone 13 pelo cabo, senão a do MacBook (02/12/2026, pedido dela)
//
// "Mudar câmera principal do rastreamento para a câmera de continuidade do iPhone 13, só quando conectado via USB, não
// deve usar quando apenas próximo ou na mesa; e se estiver no cabo, verificar se está na mesa: câmera sem detecção de
// mãos por 30 s → mudar para a câmera do MacBook Air."
// Peça pura (`GestureCameraChooser`, testada em Tests/GestureDriveTests.swift) + leitura do USB (`IPhoneUSB`).
// Quem troca a câmera de verdade é `GestureCameraFeed`.
//
// Regras:
//  - iPhone só com um iPhone no USB E a câmera de Continuidade do modelo certo disponível (perto/sem fio = MacBook);
//  - no iPhone, 30 s sem nenhuma mão = está na mesa → MacBook, e fica no MacBook até o cabo sair e voltar
//    (ou o Air Gesture ser ligado de novo);
//  - cabo saiu = MacBook na hora.

struct GestureCameraChooser: Sendable {
    enum Source: String, Sendable { case iPhone = "iPhone", mac = "MacBook" }

    var noHandsFallback: TimeInterval = 30
    private(set) var source: Source = .mac
    /// Caiu para o MacBook por falta de mão: só volta ao iPhone depois de o cabo sair e voltar.
    private(set) var benched = false
    private var since: TimeInterval = 0

    init() {}

    /// Começo (câmera ligada): onde ficou.
    mutating func begin(_ s: Source, at t: TimeInterval) { source = s; since = t; benched = false }

    /// Conferência periódica. `lastHand` = último quadro com mão vista. Devolve a câmera nova quando muda.
    mutating func update(usb: Bool, iPhoneAvailable: Bool, lastHand: TimeInterval, at t: TimeInterval) -> Source? {
        if !usb { benched = false }
        switch source {
        case .iPhone:
            if !usb || !iPhoneAvailable { source = .mac; since = t; return .mac }
            if t - max(lastHand, since) > noHandsFallback { benched = true; source = .mac; since = t; return .mac }
            return nil
        case .mac:
            guard usb, iPhoneAvailable, !benched else { return nil }
            source = .iPhone; since = t; return .iPhone
        }
    }

    /// A troca para o iPhone não deu (a câmera não abriu): fica no MacBook até o cabo sair e voltar.
    mutating func iPhoneFailed(at t: TimeInterval) { source = .mac; benched = true; since = t }
}

/// Há um iPhone ligado por cabo USB? (Só o registro do USB: perto/sem fio não conta.) Com `serial` (o UDID do aparelho,
/// com ou sem traço): só ESSE iPhone conta — "não use em hipótese alguma a câmera do iPhone 14, só a do iPhone 13".
enum IPhoneUSB {
    static func normalized(_ serial: String) -> String { serial.replacingOccurrences(of: "-", with: "").uppercased() }

    static func connected(serial: String = "") -> Bool {
        let want = normalized(serial)
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS
        else { return false }
        defer { IOObjectRelease(it) }
        var found = false
        var s = IOIteratorNext(it)
        while s != 0 {
            let vendor = IORegistryEntryCreateCFProperty(s, "idVendor" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int
            let name = IORegistryEntryCreateCFProperty(s, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            let sn = IORegistryEntryCreateCFProperty(s, "USB Serial Number" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            if vendor == 0x05AC, name?.localizedCaseInsensitiveContains("iPhone") == true,
               want.isEmpty || sn.map(normalized) == want { found = true }
            IOObjectRelease(s)
            s = IOIteratorNext(it)
        }
        return found
    }
}
