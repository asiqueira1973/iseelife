// CameraCapture.swift
// Recepção de frames de preview e captura silenciosa (épicos 8.1 e 8.4 / regra 11.3).
//
// Preview: cada frame vira CIImage, é guardado cru (para a captura) e recebe a receita ativa
// via RecipePipeline. No Modo Rua respeita o preview P&B; no Modo Pro aplica zebra/peaking
// quando ligados. O resultado é entregue ao renderer Metal em tempo real (< 200ms — 17.1).
//
// Captura: usa o último frame cru em full-frame, aplica a MESMA receita e codifica JPEG —
// sem tocar som de obturador (obturador silencioso, critério 8.1). O app NÃO guarda cópia
// sem filtro (regra 11.3): só o JPEG final é produzido.

import AVFoundation
import ImageIO
import CoreImage
import UIKit

extension CameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {

    // Callback de frame de vídeo (roda na videoQueue).
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Recorte da focal do Rua (a câmera fica em 1x; ver fatorCropFocal).
        let raw = Self.cortarCentro(CIImage(cvPixelBuffer: pixelBuffer), fator: fatorCropFocal)

        // Guarda o frame cru em RESOLUÇÃO CHEIA para a captura silenciosa (agora vários MP graças
        // ao formato de alta resolução — antes vinha ~1MP com o preset .photo).
        frameLock.lock()
        ultimoFrameCru = raw
        frameLock.unlock()

        // Para o PREVIEW, reduz o frame antes do pipeline: a tela não precisa da resolução cheia,
        // e processar a receita em vários MP a 30fps esquentaria/travaria. A captura continua cheia.
        let paraPreview = downscaleParaPreview(raw)

        // Aplica a receita ativa (regra 11.2/11.3). No preview do Modo Rua, respeita o P&B.
        var imagem = pipeline.apply(receitaAtivaValores, to: paraPreview, forceMonochrome: previewPB && !modoProAtivo)

        // Sobreposições de assistência só no Modo Pro e só com o toggle ligado (épico 8.2).
        if modoProAtivo {
            if zebraAtivada { imagem = ZebraPeakingFilters.applyZebra(to: imagem) }
            if peakingAtivado { imagem = ZebraPeakingFilters.applyPeaking(to: imagem) }
        }

        renderer?.enfileirar(imagem)
    }

    // Reduz o frame para ~1440px de largura só para o preview (a captura usa o frame cheio). Mantém
    // o preview leve e frio mesmo com o formato de câmera em alta resolução.
    private func downscaleParaPreview(_ img: CIImage) -> CIImage {
        let largura = img.extent.width
        let alvo: CGFloat = 1440
        guard largura > alvo else { return img }
        let escala = alvo / largura
        return img.transformed(by: CGAffineTransform(scaleX: escala, y: escala))
    }

    // Ponto único de captura (épico 8.1 / regra 11.3). Escolhe o caminho conforme o toggle
    // `obturador_silencioso`:
    //  - silencioso ON  -> frame-grab do vídeo (silencioso, porém sujeito a motion blur em
    //    pouca luz, pois usa o quadro do preview);
    //  - silencioso OFF -> AVCapturePhotoOutput (nítido, com estabilização e fotografia
    //    computacional da Apple; toca o som do obturador do sistema).
    // Em ambos, a MESMA receita ativa é aplicada antes de gerar o JPEG final.
    func capturarFotoJPEG(silencioso: Bool, completion: @escaping (Data?) -> Void) {
        // Lido no instante do disparo (main): Rua em 3:2 corta; Pro e Rua 4:3 não.
        let tresPorDois = cortar3x2
        if silencioso {
            // iOS 18+: a foto real pode sair SEM o som do obturador (onde a lei permite; no Japão,
            // p.ex., não). Aí o silencioso também ganha resolução cheia (24MP nos sensores de 48MP)
            // e a fotografia computacional da Apple. Sem suporte, cai no frame-grab (12MP).
            if #available(iOS 18.0, *), photoOutput.isShutterSoundSuppressionSupported {
                capturarPorPhotoOutput(tresPorDois: tresPorDois, semSom: true, completion: completion)
            } else {
                capturarPorFrameGrab(tresPorDois: tresPorDois, completion: completion)
            }
        } else {
            capturarPorPhotoOutput(tresPorDois: tresPorDois, semSom: false, completion: completion)
        }
    }

    // Corte central para 3:2 mantendo o LADO LONGO (a focal equivalente é calibrada nele). Vale
    // para retrato e paisagem: corta sempre o lado curto. 4032x3024 -> 4032x2688.
    static func cortarPara3x2(_ img: CIImage) -> CIImage {
        let e = img.extent
        if e.width >= e.height {
            let h = (e.width * 2 / 3).rounded()
            guard h < e.height else { return img }
            let y = e.minY + ((e.height - h) / 2).rounded()
            return img.cropped(to: CGRect(x: e.minX, y: y, width: e.width, height: h))
                .transformed(by: CGAffineTransform(translationX: -e.minX, y: -y))
        } else {
            let w = (e.height * 2 / 3).rounded()
            guard w < e.width else { return img }
            let x = e.minX + ((e.width - w) / 2).rounded()
            return img.cropped(to: CGRect(x: x, y: e.minY, width: w, height: e.height))
                .transformed(by: CGAffineTransform(translationX: -x, y: -e.minY))
        }
    }

    // Captura silenciosa a partir do último frame cru do vídeo.
    private func capturarPorFrameGrab(tresPorDois: Bool, completion: @escaping (Data?) -> Void) {
        videoQueue.async { [weak self] in
            guard let self else { completion(nil); return }
            self.frameLock.lock()
            let raw = self.ultimoFrameCru
            self.frameLock.unlock()

            let base: CIImage
            if let raw {
                base = raw
            } else {
                // No SIMULADOR não há câmera: usa um quadro neutro para o fluxo seguir (permite
                // testar/capturar o paywall). Em DEVICE real sempre há frame — se não houver,
                // não inventa imagem: aborta o disparo.
                #if targetEnvironment(simulator)
                base = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
                    .cropped(to: CGRect(x: 0, y: 0, width: 1170, height: 2532))
                #else
                DispatchQueue.main.async { completion(nil) }
                return
                #endif
            }

            // Corrige a orientação do ARQUIVO: o frame vem no ângulo de preview; aplica a diferença
            // (captura − preview) p/ salvar "nível de horizonte" (paisagem quando o telefone está
            // na horizontal), sem a rotação dupla que apareceria no preview.
            var orientada = self.rotacionarFrame(base, grausCW: self.deltaSilencioso)
            if tresPorDois { orientada = Self.cortarPara3x2(orientada) }
            let filtrada = self.pipeline.apply(self.receitaAtivaValores, to: orientada)
            let data = self.codificarJPEG(filtrada)
            DispatchQueue.main.async { completion(data) }
        }
    }

    // Captura nítida via AVCapturePhotoOutput; a receita é aplicada no delegate.
    private func capturarPorPhotoOutput(tresPorDois: Bool, semSom: Bool, completion: @escaping (Data?) -> Void) {
        let settings = AVCapturePhotoSettings()
        settings.photoQualityPrioritization = Self.experimentoPrioridade   // diagnóstico (padrão .quality)
        if semSom, #available(iOS 18.0, *) {
            settings.isShutterSoundSuppressionEnabled = true
        }
        // Casa a resolução máxima do output (senão, com .inputPriority, a foto pode sair reduzida).
        if #available(iOS 16.0, *) {
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        }
        let delegate = PhotoCaptureDelegate(pipeline: pipeline, receita: receitaAtivaValores, tresPorDois: tresPorDois,
                                            fatorCrop: fatorCropFocal,
                                            pedido: settings.maxPhotoDimensions,
                                            diagnosticar: { [weak self] t in DispatchQueue.main.async { self?.diagnosticoDisparo = t } },
                                            codificar: { [weak self] img in self?.codificarJPEG(img) }) { [weak self] data in
            self?.photoDelegate = nil
            DispatchQueue.main.async { completion(data) }
        }
        photoDelegate = delegate
        photoOutput.capturePhoto(with: settings, delegate: delegate)
    }

    // Gira uma CIImage por um múltiplo de 90° no sentido horário (mesma convenção do
    // videoRotationAngle). Usado p/ corrigir a orientação do arquivo na captura silenciosa.
    func rotacionarFrame(_ img: CIImage, grausCW: Int) -> CIImage {
        switch ((grausCW % 360) + 360) % 360 {
        case 90:  return img.oriented(.right)
        case 180: return img.oriented(.down)
        case 270: return img.oriented(.left)
        default:  return img
        }
    }

    // Codifica uma CIImage em JPEG sRGB (usado pelos dois caminhos).
    func codificarJPEG(_ imagem: CIImage) -> Data? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return ciContext.jpegRepresentation(
            of: imagem,
            colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]
        )
    }
}

// Delegate da captura real (AVCapturePhotoOutput). Aplica a receita ativa (regra 11.3) sobre a
// foto processada pela Apple e devolve o JPEG final.
final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let pipeline: RecipePipeline
    private let receita: RecipeValues
    private let tresPorDois: Bool
    private let fatorCrop: CGFloat
    private let pedido: CMVideoDimensions
    private let diagnosticar: (String) -> Void
    private var resolvidoInicio = ""
    private let codificar: (CIImage) -> Data?
    private let completion: (Data?) -> Void

    init(pipeline: RecipePipeline, receita: RecipeValues, tresPorDois: Bool, fatorCrop: CGFloat,
         pedido: CMVideoDimensions, diagnosticar: @escaping (String) -> Void,
         codificar: @escaping (CIImage) -> Data?, completion: @escaping (Data?) -> Void) {
        self.pipeline = pipeline
        self.receita = receita
        self.tresPorDois = tresPorDois
        self.fatorCrop = fatorCrop
        self.pedido = pedido
        self.diagnosticar = diagnosticar
        self.codificar = codificar
        self.completion = completion
    }

    static func metadadosFinais(_ original: [String: Any], extent: CGRect) -> [String: Any] {
        var props = original
        props[kCGImagePropertyOrientation as String] = 1
        props[kCGImagePropertyPixelWidth as String] = Int(extent.width)
        props[kCGImagePropertyPixelHeight as String] = Int(extent.height)
        if var tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            props[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        if var exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = Int(extent.width)
            exif[kCGImagePropertyExifPixelYDimension as String] = Int(extent.height)
            props[kCGImagePropertyExifDictionary as String] = exif
        }
        return props
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willBeginCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        let d = resolvedSettings.photoDimensions
        resolvidoInicio = "\(d.width)x\(d.height)"
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        // Diagnóstico temporário: o que foi pedido x o que a Apple entregou.
        let r = photo.resolvedSettings.photoDimensions
        let arquivo = photo.fileDataRepresentation().flatMap { CIImage(data: $0)?.extent.size }
        let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]
        diagnosticar("""
        pedido: \(pedido.width)x\(pedido.height) · output agora: \(output.maxPhotoDimensions.width)x\(output.maxPhotoDimensions.height)
        resolvido (início): \(resolvidoInicio) · (fim): \(r.width)x\(r.height)
        arquivo da Apple: \(arquivo.map { "\(Int($0.width))x\(Int($0.height))" } ?? "?")
        prioridade: \(["", "speed", "balanced", "quality"][min(3, max(0, CameraSession.experimentoPrioridade.rawValue))]) · tempo: \(photo.resolvedSettings.photoProcessingTimeRange.duration.seconds.formatted(.number.precision(.fractionLength(2))))s · exposição: \(exif?[kCGImagePropertyExifExposureTime as String] ?? "?")
        """)
        // applyOrientationProperty baca a orientação EXIF na imagem (evita foto deitada).
        guard error == nil, let dados = photo.fileDataRepresentation(),
              var ci = CIImage(data: dados, options: [.applyOrientationProperty: true]) else {
            completion(nil); return
        }
        ci = CameraSession.cortarCentro(ci, fator: fatorCrop)   // focal do Rua sobre a foto cheia
        if tresPorDois { ci = CameraSession.cortarPara3x2(ci) }
        let filtrada = pipeline.apply(receita, to: ci)
        // Leva o EXIF/TIFF da Apple (modelo, lente, ISO, obturador) p/ o JPEG final — antes a Fotos
        // mostrava "No camera information". A orientação já está aplicada nos pixels (vira 1) e as
        // dimensões passam a ser as do arquivo final (após o corte 3:2).
        completion(codificar(filtrada.settingProperties(Self.metadadosFinais(photo.metadata, extent: filtrada.extent))))
    }
}
