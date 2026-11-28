// DiagnosticoResolucao.swift
// DIAGNÓSTICO TEMPORÁRIO (build 21) — remover quando a resolução no 17e estiver resolvida.
// Bissecção numa ida só ao TestFlight: monta sessões de câmera isoladas, da mínima à configuração
// completa do app, tira 1 foto em cada (sem salvar) e mostra a resolução que o iOS resolveu.
// A primeira variante que cair para 12MP aponta a peça culpada.

import AVFoundation

final class DiagnosticoResolucao: NSObject {

    struct Variante {
        let nome: String
        var presetPhoto = true          // false = .inputPriority + formato do app (4:3 de maior FOV/área a >=30fps)
        var visorCheio = false          // AVCaptureVideoDataOutput em resolução cheia (como o app)
        var visorPequeno = false        // AVCaptureVideoDataOutput em tamanho de tela
        var zslLigado = true            // isZeroShutterLagEnabled
        var prioridade: AVCapturePhotoOutput.QualityPrioritization = .quality
        var pedir48 = false             // pede a MAIOR resolução (48MP) em vez da ~24MP
        var adiado = false              // isAutoDeferredPhotoDeliveryEnabled (processamento adiado, como a câmera nativa)
    }

    static let variantes: [Variante] = [
        Variante(nome: "1 mínima (preset foto, só foto)"),
        Variante(nome: "2 mínima, prioridade equilibrada", prioridade: .balanced),
        Variante(nome: "3 mínima, sem ZSL", zslLigado: false),
        Variante(nome: "4 + visor tamanho de tela", visorPequeno: true),
        Variante(nome: "5 + visor resolução cheia", visorCheio: true),
        Variante(nome: "6 formato do app, só foto", presetPhoto: false),
        Variante(nome: "7 formato do app + visor cheio (= app)", presetPhoto: false, visorCheio: true),
        Variante(nome: "8 mínima pedindo 48MP", pedir48: true),
        Variante(nome: "9 mínima 24MP + processamento adiado", adiado: true),
        Variante(nome: "10 mínima 48MP + processamento adiado", pedir48: true, adiado: true),
    ]

    private var continuacao: ((String) -> Void)?

    // Roda todas as variantes em sequência (bloqueante — chamar fora da main).
    func rodar(device: AVCaptureDevice) -> String {
        var linhas: [String] = []
        for v in Self.variantes {
            linhas.append("\(v.nome): \(testar(v, device: device))")
        }
        return linhas.joined(separator: "\n")
    }

    private func testar(_ v: Variante, device: AVCaptureDevice) -> String {
        let session = AVCaptureSession()
        session.beginConfiguration()
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            session.commitConfiguration(); return "sem input"
        }
        session.addInput(input)
        if v.presetPhoto {
            session.sessionPreset = .photo
        } else {
            session.sessionPreset = .inputPriority
            if let fmt = Self.formatoDoApp(device) {
                try? device.lockForConfiguration()
                device.activeFormat = fmt
                device.unlockForConfiguration()
            }
        }
        if v.visorCheio || v.visorPequeno {
            let vdo = AVCaptureVideoDataOutput()
            vdo.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            if v.visorPequeno {
                vdo.automaticallyConfiguresOutputBufferDimensions = false
                vdo.deliversPreviewSizedOutputBuffers = true
            }
            vdo.setSampleBufferDelegate(self, queue: DispatchQueue(label: "diag.vdo"))
            if session.canAddOutput(vdo) { session.addOutput(vdo) }
        }
        let out = AVCapturePhotoOutput()
        guard session.canAddOutput(out) else { session.commitConfiguration(); return "sem photoOutput" }
        session.addOutput(out)
        out.maxPhotoQualityPrioritization = .quality
        session.commitConfiguration()

        func area(_ d: CMVideoDimensions) -> Int { Int(d.width) * Int(d.height) }
        let dims = device.activeFormat.supportedMaxPhotoDimensions.sorted { area($0) < area($1) }
        // Alvo: ~24MP se houver (o caso investigado), senão a maior.
        let alvo = v.pedir48 ? dims.last : (dims.first { area($0) > 20_000_000 && area($0) < 30_000_000 } ?? dims.last)
        if let alvo { out.maxPhotoDimensions = alvo }
        if out.isZeroShutterLagSupported { out.isZeroShutterLagEnabled = v.zslLigado }
        var adiadoTxt = ""
        if v.adiado {
            if out.isAutoDeferredPhotoDeliverySupported { out.isAutoDeferredPhotoDeliveryEnabled = true }
            else { adiadoTxt = " (adiado NÃO suportado)" }
        }

        session.startRunning()
        Thread.sleep(forTimeInterval: 1.5)   // AE/AF assentarem

        let settings = AVCapturePhotoSettings()
        settings.photoQualityPrioritization = v.prioridade
        if let alvo { settings.maxPhotoDimensions = alvo }
        let sem = DispatchSemaphore(value: 0)
        var resultado = "timeout"
        let delegado = Delegado { r in resultado = r; sem.signal() }
        out.capturePhoto(with: settings, delegate: delegado)
        _ = sem.wait(timeout: .now() + 10)
        session.stopRunning()
        let pedido = alvo.map { "\($0.width)x\($0.height)" } ?? "?"
        return "pedido \(pedido) → \(resultado)\(adiadoTxt)"
    }

    // Mesma regra de CameraSession.melhorFormatoDeVideo.
    static func formatoDoApp(_ device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
        func area(_ f: AVCaptureDevice.Format) -> Int { let d = dims(f); return Int(d.width) * Int(d.height) }
        let candidatos = device.formats.filter { $0.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 } }
        let quatroTres = candidatos.filter { let d = dims($0); return abs(Double(d.width) / Double(d.height) - 4.0 / 3.0) < 0.02 }
        let pool = quatroTres.isEmpty ? candidatos : quatroTres
        func fov(_ f: AVCaptureDevice.Format) -> Int { Int((f.videoFieldOfView * 2).rounded()) }
        return pool.max(by: { (fov($0), area($0)) < (fov($1), area($1)) })
    }

    private final class Delegado: NSObject, AVCapturePhotoCaptureDelegate {
        let fim: (String) -> Void
        init(_ fim: @escaping (String) -> Void) { self.fim = fim }
        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            if let error { fim("erro \((error as NSError).code)"); return }
            let r = photo.resolvedSettings.photoDimensions
            fim("\(r.width)x\(r.height)")
        }
        func photoOutput(_ output: AVCapturePhotoOutput, didFinishCapturingDeferredPhotoProxy proxy: AVCaptureDeferredPhotoProxy?, error: Error?) {
            if let error { fim("erro \((error as NSError).code) (adiado)"); return }
            guard let proxy else { fim("proxy nil"); return }
            let r = proxy.resolvedSettings.photoDimensions, p = proxy.resolvedSettings.deferredPhotoProxyDimensions
            fim("final \(r.width)x\(r.height) · proxy \(p.width)x\(p.height) (ADIADO)")
        }
    }
}

extension DiagnosticoResolucao: AVCaptureVideoDataOutputSampleBufferDelegate {}
