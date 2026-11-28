// CameraSession.swift
// ViewModel de câmera (AVFoundation) — coração do visor. Gerencia a AVCaptureSession, a
// entrada de vídeo da lente ativa, a saída de frames para o preview filtrado, a captura
// silenciosa (épico 8.1) e os controles manuais do Modo Pro (épico 8.2).
//
// Preview ao vivo: cada frame de AVCaptureVideoDataOutput vira CIImage, recebe a receita
// ativa via RecipePipeline (regra 11.2/11.3) e — no Modo Pro — as sobreposições de zebra/
// peaking, sendo entregue ao renderer Metal. A MESMA receita é aplicada na captura final.
//
// Captura silenciosa: com obturador_silencioso (default true) o disparo usa o último frame
// de vídeo em full-frame, sem tocar o som de obturador do sistema (não há API pública para
// mutar o som do AVCapturePhotoOutput). Decisão registrada em DOCUMENTACAO-TECNICA.md.

import AVFoundation
import CoreImage
import UIKit

final class CameraSession: NSObject, ObservableObject {

    // Estado de permissão de câmera (épico 8.5).
    enum PermissaoCamera { case naoDeterminada, autorizada, negada }

    // MARK: - Estado publicado (lido pela UI)
    @Published var permissao: PermissaoCamera = .naoDeterminada
    @Published var lentesDisponiveis: [LenteDisponivel] = []
    @Published var lenteAtual: LenteCamera = .wide
    @Published var sessaoRodando = false

    // MARK: - Distância focal no Modo Rua (enhancement pós-spec)
    // Enquadramento por CROP do sensor na lente WIDE, ao estilo telêmetro de foco fixo: o
    // fotógrafo escolhe 28 / 35 / 40 mm (equivalentes clássicos de rua). O zoom sai do campo de
    // visão REAL do formato ativo (activeFormat.videoFieldOfView), não de uma focal nativa
    // suposta — o formato de vídeo pode ser mais fechado que os "26mm" da ficha. Equivalência
    // pelo LADO LONGO do quadro 3:2 de 35mm (36mm): o lado longo da nossa foto 4:3 cobre o mesmo
    // que o de uma Ricoh GR/Leica na mesma focal (comparado com a GR III real). O crop vale para
    // o preview E para a captura (WYSIWYG). Só no Modo Rua.
    static let focaisRuaMm = [28, 35, 40]
    @Published var focalRuaMm: Int = 28
    // Recorte central da focal do Rua (1.0 = sem recorte). A câmera fica SEMPRE no zoom 1x e a
    // focal vira um recorte na imagem (preview, frame silencioso e foto real): com zoom > 1x a
    // Apple entrega só 12MP no photoOutput, mesmo em sensores de 24/48MP. Protegido pelo frameLock.
    private var _fatorCropFocal: CGFloat = 1.0
    var fatorCropFocal: CGFloat {
        get { frameLock.lock(); defer { frameLock.unlock() }; return _fatorCropFocal }
        set { frameLock.lock(); _fatorCropFocal = newValue; frameLock.unlock() }
    }
    // Formato da foto no Rua (config proporcao_rua_3x2). O Pro é sempre 4:3 (quadro cheio).
    @Published var proporcaoRua3x2 = true
    var cortar3x2: Bool { proporcaoRua3x2 && !modoProAtivo }
    // Resolução da foto (config resolucao_maxima). Nada fixo: tudo vem do que a lente ativa
    // informa em supportedMaxPhotoDimensions. `mpPadrao`/`mpMaximo` alimentam o texto da opção, e
    // `temResolucaoMaxima` diz se há um modo de alta resolução acima do padrão (a opção só aparece aí).
    @Published var resolucaoMaxima = false
    // DIAGNÓSTICO TEMPORÁRIO (build 19): investigar o 17e entregando 12MP com 24MP pedido, sem
    // acesso ao device pelo cabo. Mostrado nas Configurações. Remover quando resolver.
    @Published var diagnosticoConfig = ""
    @Published var diagnosticoDisparo = ""
    @Published var diagnosticoBisseccao = ""
    private let diagnosticoRunner = DiagnosticoResolucao()
    func rodarBisseccaoResolucao() {
        guard let device = currentDevice else { return }
        diagnosticoBisseccao = "rodando… (≈20s, a câmera pisca)"
        pausarParaDiagnostico { [weak self] in
            guard let self else { return }
            let r = self.diagnosticoRunner.rodar(device: device)
            DispatchQueue.main.async { self.diagnosticoBisseccao = r }
        }
    }
    static let chaveExperimentoPresetPhoto = "diag_preset_photo"
    static var experimentoPresetPhoto: Bool { UserDefaults.standard.bool(forKey: chaveExperimentoPresetPhoto) }
    // Experimento: visor (video data output) em tamanho de tela em vez do formato cheio (reabrir o app).
    static let chaveExperimentoVisorPequeno = "diag_visor_pequeno"
    static var experimentoVisorPequeno: Bool { UserDefaults.standard.bool(forKey: chaveExperimentoVisorPequeno) }
    // Experimento: prioridade de qualidade da foto real (0 = quality [atual], 1 = balanced, 2 = speed).
    static let chaveExperimentoPrioridade = "diag_prioridade"
    static var experimentoPrioridade: AVCapturePhotoOutput.QualityPrioritization {
        switch UserDefaults.standard.integer(forKey: chaveExperimentoPrioridade) {
        case 1: return .balanced
        case 2: return .speed
        default: return .quality
        }
    }
    @Published private(set) var temResolucaoMaxima = false
    @Published private(set) var mpPadrao = 0
    @Published private(set) var mpMaximo = 0

    // Valores atuais dos controles manuais (Modo Pro) — refletidos em texto ao lado do slider.
    @Published var isoAtual: Float = 100
    @Published var isoRange: ClosedRange<Float> = 50...3200
    @Published var duracaoObturadorAtual: Double = 1.0 / 250.0   // segundos
    @Published var duracaoObturadorRange: ClosedRange<Double> = (1.0/2000.0)...(1.0/30.0)
    @Published var exposicaoEV: Float = 0                        // bias de exposição
    @Published var exposicaoEVRange: ClosedRange<Float> = -3...3
    @Published var focoLensPosition: Float = 0.5                 // 0..1 (não calibrado em metros)
    @Published var wbTemperatura: Float = 5200                  // Kelvin (dial do sensor)
    @Published var wbTinta: Float = 0

    // MARK: - Toggles de assistência (Modo Pro)
    @Published var zebraAtivada = false
    @Published var peakingAtivado = false

    // MARK: - Preview / pipeline
    weak var renderer: CameraPreviewRenderer?
    let ciContext = CIContext(options: [.cacheIntermediates: false])
    lazy var pipeline = RecipePipeline(context: ciContext)

    // Receita ativa como snapshot queue-safe (regra 11.3). Atualizada da main.
    var receitaAtivaValores = RecipeValues(from: RecipeSeed.receitasPadrao()[0])
    // Preview P&B do Modo Rua (config preview_pb_ativado) — só afeta o preview.
    var previewPB = false
    // Aplica overlays de zebra/peaking só no Modo Pro.
    var modoProAtivo = false

    // MARK: - Prioridade de obturador no Modo Rua (enhancement pós-spec)
    // Mantém a velocidade do obturador fixa (piso escolhido pelo usuário) e deixa o ISO
    // automático subir para compensar a luz — congela o movimento na rua. Ativo só no Rua.
    var ruaShutterAlvoSegundos: Double = 1.0 / 250.0
    var shutterPriorityAtivo = false
    private var aeTimer: DispatchSourceTimer?

    // MARK: - AVFoundation
    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    // Saída de foto REAL — usada na captura nítida (obturador silencioso OFF): estabilização
    // óptica + fotografia computacional da Apple, sem o motion blur do frame-grab em pouca luz.
    let photoOutput = AVCapturePhotoOutput()
    let videoQueue = DispatchQueue(label: "com.dablab.iseelife.video")
    var currentDevice: AVCaptureDevice?
    private var currentInput: AVCaptureDeviceInput?
    // Mantém o delegate de foto vivo durante a captura assíncrona.
    var photoDelegate: NSObject?

    // Rotação de captura/preview conforme a orientação FÍSICA do aparelho (iOS 17+). A UI segue
    // travada em retrato, mas a foto E o preview acompanham como o telefone é segurado
    // (retrato/paisagem) — via o sensor, sem depender da orientação da interface.
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    // Diferença (captura − preview), em graus CW. O preview usa o ângulo de preview na conexão; a
    // captura SILENCIOSA congela esse frame e precisa desta correção extra para salvar "nível de
    // horizonte" (gravity-up), sem a dupla rotação da UI que gira junto.
    var deltaSilencioso: Int = 0

    // Dispositivo ativo (usado pelos controles manuais em ManualCameraControls).
    var dispositivoAtivo: AVCaptureDevice? { currentDevice }

    // Último frame cru (pré-filtro), em full-frame, para a captura silenciosa (épico 8.1).
    var ultimoFrameCru: CIImage?
    let frameLock = NSLock()

    // MARK: - Permissão de câmera (épico 8.5)

    // Consulta o status atual sem disparar prompt.
    func atualizarStatusPermissao() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: permissao = .autorizada
        case .notDetermined: permissao = .naoDeterminada
        default: permissao = .negada
        }
    }

    // Pede acesso à câmera (chamado no onboarding — critério 8.5).
    func solicitarAcessoCamera() async {
        let concedido = await AVCaptureDevice.requestAccess(for: .video)
        await MainActor.run { self.permissao = concedido ? .autorizada : .negada }
    }

    // MARK: - Ciclo de vida da sessão

    // Configura e inicia a sessão na lente informada (ou na última usada / wide).
    func iniciar(lentePreferida: LenteCamera?) {
        guard permissao == .autorizada else { return }
        lentesDisponiveis = LensDiscovery.lentesDisponiveis()
        let alvo = lentePreferida ?? lentesDisponiveis.first(where: { $0.id == .wide })?.id
            ?? lentesDisponiveis.first?.id ?? .wide

        session.beginConfiguration()
        // O preset agora é definido dentro de configurarEntrada: .inputPriority + um formato de
        // ALTA resolução para o frame que a captura silenciosa congela (o .photo entregava ~1MP).
        configurarEntrada(lente: alvo)
        if session.canAddOutput(videoOutput) {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            if Self.experimentoVisorPequeno {
                videoOutput.automaticallyConfiguresOutputBufferDimensions = false
                videoOutput.deliversPreviewSizedOutputBuffers = true
            }
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            session.addOutput(videoOutput)
        }
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
        }
        session.commitConfiguration()
        // Só AGORA, com o photoOutput conectado, dá pra setar a resolução máxima da foto real.
        aplicarMaxPhotoDimensions()
        aplicarOrientacaoPreviewRetrato()
        configurarRotationCoordinator()

        videoQueue.async { [weak self] in
            guard let self else { return }
            self.session.startRunning()
            let rodando = self.session.isRunning
            DispatchQueue.main.async { self.sessaoRodando = rodando }
            // No Modo Rua, liga a prioridade de obturador assim que a sessão está rodando.
            if rodando, !self.modoProAtivo { self.iniciarShutterPriority() }
        }
    }

    // DIAGNÓSTICO TEMPORÁRIO: libera a câmera p/ um teste isolado e religa a sessão depois.
    // Tira o input da sessão principal (o device só pode estar numa sessão), roda o teste e
    // reconfigura a lente do zero (formato, resolução, zoom, orientação), como numa troca de lente.
    func pausarParaDiagnostico(_ teste: @escaping () -> Void) {
        let lente = lenteAtual
        videoQueue.async { [weak self] in
            guard let self else { return }
            self.session.stopRunning()
            self.session.beginConfiguration()
            if let i = self.currentInput { self.session.removeInput(i) }
            self.session.commitConfiguration()
            teste()
            DispatchQueue.main.async {
                self.session.beginConfiguration()
                self.configurarEntrada(lente: lente)
                self.session.commitConfiguration()
                self.aplicarMaxPhotoDimensions()
                self.aplicarOrientacaoPreviewRetrato()
                self.configurarRotationCoordinator()
                self.videoQueue.async { self.session.startRunning() }
            }
        }
    }

    // Encerra a sessão (economia de bateria — spec seção 17: não fica ativa em segundo plano).
    func parar() {
        pararShutterPriority()
        rotationObservation?.invalidate()
        rotationObservation = nil
        rotationCoordinator = nil
        videoQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async { self.sessaoRodando = false }
        }
    }

    // Troca de lente sem interromper a sessão perceptivelmente (critério 8.3, <300ms).
    func trocarLente(para lente: LenteCamera) {
        guard lente != lenteAtual, lentesDisponiveis.contains(where: { $0.id == lente }) else { return }
        session.beginConfiguration()
        if let currentInput { session.removeInput(currentInput) }
        configurarEntrada(lente: lente)
        session.commitConfiguration()
        aplicarMaxPhotoDimensions()   // o formato pode ter mudado com a lente; reaplica
        aplicarOrientacaoPreviewRetrato()
        configurarRotationCoordinator()   // recria o coordenador p/ o novo device
    }

    private func configurarEntrada(lente: LenteCamera) {
        guard let disp = lentesDisponiveis.first(where: { $0.id == lente })
            ?? lentesDisponiveis.first else { return }
        guard let input = try? AVCaptureDeviceInput(device: disp.device) else { return }
        if session.canAddInput(input) {
            session.addInput(input)
            currentInput = input
            currentDevice = disp.device
            lenteAtual = disp.id
            // Sobe a resolução do frame de vídeo (que a captura silenciosa congela) ANTES de ler
            // ranges/zoom, pois trocar o activeFormat reseta esses valores. (maxPhotoDimensions é
            // aplicado SÓ depois do commit, quando o photoOutput já está conectado — senão crasha.)
            configurarFormatoAltaResolucao(disp.device)
            lerRangesDoDispositivo(disp.device)
            // Reaplica o crop de focal do Rua ao (re)configurar a lente: wide -> focal escolhida;
            // ultra-wide -> nativo (1.0). Assim trocar de lente mantém a focal coerente.
            aplicarZoomParaLenteAtual()
        }
    }

    // MARK: - Resolução de captura (conserto do "1MP")
    // A captura silenciosa congela o último frame de VÍDEO. Com sessionPreset = .photo esse frame
    // vem em ~1MP (resolução de preview) -> foto salva minúscula. Aqui trocamos para
    // .inputPriority + o MAIOR formato 4:3 a >=30fps, elevando o frame silencioso a vários MP.
    // O preview é reduzido à parte (downscaleParaPreview), então não fica pesado.

    // Escolhe e aplica o melhor formato de vídeo. Fallback: mantém .photo (comportamento anterior).
    private func configurarFormatoAltaResolucao(_ device: AVCaptureDevice) {
        // Experimento (diagnóstico): deixa a Apple escolher o formato de foto pelo preset .photo.
        if Self.experimentoPresetPhoto {
            session.sessionPreset = .photo
            return
        }
        guard let fmt = melhorFormatoDeVideo(device) else {
            session.sessionPreset = .photo
            return
        }
        session.sessionPreset = .inputPriority
        do {
            try device.lockForConfiguration()
            device.activeFormat = fmt
            device.unlockForConfiguration()
        } catch {
            session.sessionPreset = .photo
        }
    }

    // Maior formato 4:3 (enquadramento de foto) que sustenta >= 30fps (preview fluido). Sem 4:3,
    // usa o maior disponível. nil se não houver candidato utilizável.
    private func melhorFormatoDeVideo(_ device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions {
            CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        }
        func area(_ f: AVCaptureDevice.Format) -> Int { let d = dims(f); return Int(d.width) * Int(d.height) }
        let candidatos = device.formats.filter { f in
            f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 }
        }
        guard !candidatos.isEmpty else { return nil }
        let quatroTres = candidatos.filter { f in
            let d = dims(f); return abs(Double(d.width) / Double(d.height) - 4.0 / 3.0) < 0.02
        }
        let pool = quatroTres.isEmpty ? candidatos : quatroTres
        // Campo de visão primeiro (alguns formatos de vídeo cortam o sensor e "fecham" a lente —
        // aí o 28mm do Rua não alcança), depois resolução. FOV arredondado p/ não trocar 12MP por
        // um formato menor por causa de décimos de grau.
        func fov(_ f: AVCaptureDevice.Format) -> Int { Int((f.videoFieldOfView * 2).rounded()) }
        return pool.max(by: { (fov($0), area($0)) < (fov($1), area($1)) })
    }

    // Resolução da foto real (AVCapturePhotoOutput). Necessário com .inputPriority (o .photo
    // maximizava sozinho). Regra SEM números fixos, só com o que o aparelho declara:
    //  - opções válidas = as de supportedMaxPhotoDimensions com pelo menos a resolução do formato
    //    de vídeo ativo (descarta modos reduzidos);
    //  - padrão = a MAIOR opção abaixo da máxima (o "modo normal" do sensor, como a câmera nativa
    //    faz: ex. 24MP num sensor de 48MP); se só houver uma, ela mesma;
    //  - máxima = a maior de todas, usada só se o usuário ligar `resolucaoMaxima`.
    // Assim um sensor de 12, 16, 18, 24, 48 ou qualquer outro MP usa o que ele oferece.
    func aplicarMaxPhotoDimensions() {
        guard #available(iOS 16.0, *), let device = currentDevice else { return }
        // Só toca no photoOutput se ele JÁ estiver conectado à sessão (senão lança exceção/crash).
        guard session.outputs.contains(photoOutput) else { return }
        func area(_ d: CMVideoDimensions) -> Int { Int(d.width) * Int(d.height) }
        let video = area(CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription))
        let todas = device.activeFormat.supportedMaxPhotoDimensions.sorted { area($0) < area($1) }
        let validas = todas.filter { area($0) >= video }
        let opcoes = validas.isEmpty ? todas : validas
        guard let maxima = opcoes.last else { return }
        let padrao = opcoes.count >= 2 ? opcoes[opcoes.count - 2] : maxima
        func mp(_ d: CMVideoDimensions) -> Int { Int((Double(area(d)) / 1_000_000).rounded()) }
        temResolucaoMaxima = area(maxima) > area(padrao)
        mpPadrao = mp(padrao)
        mpMaximo = mp(maxima)
        photoOutput.maxPhotoDimensions = (temResolucaoMaxima && resolucaoMaxima) ? maxima : padrao

        // Diagnóstico temporário.
        func txt(_ d: CMVideoDimensions) -> String { "\(d.width)x\(d.height)" }
        let fmt = device.activeFormat
        let fps = fmt.videoSupportedFrameRateRanges.map { Int($0.maxFrameRate) }.max() ?? 0
        let out = photoOutput.maxPhotoDimensions
        diagnosticoConfig = """
        lente: \(device.deviceType.rawValue.replacingOccurrences(of: "AVCaptureDeviceType", with: ""))
        preset: \(session.sessionPreset.rawValue.replacingOccurrences(of: "AVCaptureSessionPreset", with: ""))\(Self.experimentoPresetPhoto ? " (experimento)" : "")
        formato: \(txt(CMVideoFormatDescriptionGetDimensions(fmt.formatDescription))) @\(fps)fps
        fotos do formato: \(todas.map(txt).joined(separator: ", "))
        pedido ao output: \(txt(out))
        visor: \(videoOutput.videoSettings?[kCVPixelBufferWidthKey as String] ?? "?")x\(videoOutput.videoSettings?[kCVPixelBufferHeightKey as String] ?? "?")\(Self.experimentoVisorPequeno ? " (experimento)" : "")
        ZSL: \(photoOutput.isZeroShutterLagEnabled) · responsive: \(photoOutput.isResponsiveCaptureEnabled)
        """
    }

    // UI (Configurações): liga/desliga a resolução máxima e reaplica na hora.
    func definirResolucaoMaxima(_ ligado: Bool) {
        resolucaoMaxima = ligado
        aplicarMaxPhotoDimensions()
    }

    // MARK: - Zoom / distância focal (Rua)

    // Converte a focal do Rua no fator de RECORTE da lente ATUAL. Só a wide recebe o recorte; a
    // ultra-wide e o Pro ficam no nativo (1.0). O zoom óptico/digital do device fica sempre em 1x
    // (ver fatorCropFocal). Roda na videoQueue (serializa com o loop de AE que também trava o device).
    func aplicarZoomParaLenteAtual() {
        let cropAtivo = (lenteAtual == .wide) && !modoProAtivo
        let mm = focalRuaMm
        videoQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            let alvo: CGFloat = cropAtivo ? Self.fatorZoom(focalMm: mm, format: device.activeFormat) : 1.0
            self.fatorCropFocal = max(alvo, 1.0)
            if device.videoZoomFactor != 1.0 {
                do {
                    try device.lockForConfiguration()
                    device.videoZoomFactor = 1.0
                    device.unlockForConfiguration()
                } catch { /* mantém o zoom anterior */ }
            }
        }
    }

    // Recorte central por um fator (>1 fecha o enquadramento), com origem em (0,0). Não amplia:
    // a resolução final é a área recortada do sensor.
    static func cortarCentro(_ img: CIImage, fator: CGFloat) -> CIImage {
        guard fator > 1.0001 else { return img }
        let e = img.extent
        let w = (e.width / fator).rounded(), h = (e.height / fator).rounded()
        let x = e.minX + ((e.width - w) / 2).rounded(), y = e.minY + ((e.height - h) / 2).rounded()
        return img.cropped(to: CGRect(x: x, y: y, width: w, height: h))
            .transformed(by: CGAffineTransform(translationX: -x, y: -y))
    }

    // tan(meio-ângulo nativo do lado longo) / tan(meio-ângulo alvo), com o alvo = lado longo de
    // 36mm na focal pedida. < 1 (formato mais fechado que a focal) cai no 1.0 pelo clamp.
    static func fatorZoom(focalMm: Int, format: AVCaptureDevice.Format) -> CGFloat {
        let fovNativoGraus = Double(format.videoFieldOfView)
        guard fovNativoGraus > 1 else { return CGFloat(Double(focalMm) / 26.0) }   // fallback antigo
        let tanNativo = tan(fovNativoGraus * .pi / 360)
        let tanAlvo = 18.0 / Double(focalMm)
        return CGFloat(tanNativo / tanAlvo)
    }

    // UI (Modo Rua): escolhe a focal. Garante a lente wide (a focal é um crop da wide) e aplica.
    func definirFocalRua(_ mm: Int) {
        focalRuaMm = mm
        if lenteAtual != .wide, lentesDisponiveis.contains(where: { $0.id == .wide }) {
            trocarLente(para: .wide)   // trocarLente -> configurarEntrada -> aplicarZoomParaLenteAtual
        } else {
            aplicarZoomParaLenteAtual()
        }
    }

    // Orientação de captura/preview seguindo a orientação FÍSICA do aparelho (iOS 17+). Usa o
    // AVCaptureDevice.RotationCoordinator, que lê o sensor e dá o ângulo "horizonte nivelado" —
    // sem precisar mapear à mão as direções de paisagem. Recriado a cada troca de lente.
    // PREVIEW sempre em retrato (a UI é travada em retrato — confiável, sem rotação dupla nem
    // layout quebrado). Só a FOTO segue a orientação física do aparelho.
    private func aplicarOrientacaoPreviewRetrato() {
        guard #available(iOS 17.0, *),
              let c = videoOutput.connection(with: .video), c.isVideoRotationAngleSupported(90) else { return }
        c.videoRotationAngle = 90
    }

    // Lê a orientação física (sensor) e aplica SÓ na foto: a conexão da foto real (photoOutput)
    // recebe o ângulo de captura; a captura silenciosa congela o frame de preview (retrato = 90°)
    // e guarda a diferença p/ girar o arquivo até o nível de horizonte (paisagem na horizontal).
    private func configurarRotationCoordinator() {
        guard #available(iOS 17.0, *), let device = currentDevice else { return }
        rotationObservation?.invalidate()
        let coord = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotationCoordinator = coord
        rotationObservation = coord.observe(
            \.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]
        ) { [weak self] c, _ in
            self?.aplicarAnguloCaptura(c.videoRotationAngleForHorizonLevelCapture)
        }
    }

    private func aplicarAnguloCaptura(_ captura: CGFloat) {
        guard #available(iOS 17.0, *) else { return }
        if let c = photoOutput.connection(with: .video), c.isVideoRotationAngleSupported(captura) {
            c.videoRotationAngle = captura
        }
        // Frame silencioso vem em retrato (90°); gira pela diferença p/ o nível de horizonte.
        deltaSilencioso = Int((captura - 90).rounded())
    }

    // MARK: - Frames de preview (delegate está na extensão abaixo)

    // Atualiza o snapshot da receita ativa (chamado da main quando o usuário troca de receita).
    func definirReceitaAtiva(_ receita: Receita) {
        receitaAtivaValores = RecipeValues(from: receita)
    }

    func definirPreviewPB(_ ativo: Bool) { previewPB = ativo }

    // Alterna Rua/Pro: no Pro, para a prioridade de obturador e volta ao auto contínuo (base
    // para os ajustes manuais); no Rua, (re)liga a prioridade de obturador.
    func definirModoPro(_ ativo: Bool) {
        modoProAtivo = ativo
        if ativo {
            pararShutterPriority()
            // Pro sempre começa no automático limpo (EV zerado, sliders relidos) — ajustes de uma
            // visita anterior ao Pro não "grudam".
            restaurarAutomatico()
        } else {
            // Entrando no Rua: reseta foco/WB manuais do Pro pro automático (não deixa "grudar"),
            // e reestabelece a prioridade de obturador (exposição).
            resetarFocoWBContinuo()
            iniciarShutterPriority()
        }
        // Pro = quadro cheio; Rua = crop da focal escolhida. aplicarZoom respeita o modo atual.
        aplicarZoomParaLenteAtual()
    }

    // Define o piso de obturador do Rua (denominador: 250 => 1/250s) e reaplica se estiver no Rua.
    func definirObturadorMinimoRua(denominador: Int) {
        ruaShutterAlvoSegundos = 1.0 / Double(max(denominador, 1))
        if !modoProAtivo { iniciarShutterPriority() }
    }

    // MARK: - Loop de prioridade de obturador (Rua)

    // Liga o loop: fixa a duração do obturador e ajusta o ISO a ~8Hz para acompanhar a luz.
    func iniciarShutterPriority() {
        guard currentDevice != nil else { return }   // sessão ainda não configurada
        shutterPriorityAtivo = true
        aeTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: videoQueue)
        timer.schedule(deadline: .now() + 0.2, repeating: 0.125)
        timer.setEventHandler { [weak self] in self?.ajustarISOParaObturadorFixo() }
        aeTimer = timer
        timer.resume()
    }

    func pararShutterPriority() {
        shutterPriorityAtivo = false
        aeTimer?.cancel()
        aeTimer = nil
    }

    // Um passo do loop: mantém a duração fixa e move o ISO em direção à exposição correta
    // (com amortecimento e banda morta para não tremular).
    private func ajustarISOParaObturadorFixo() {
        guard shutterPriorityAtivo, let device = currentDevice else { return }
        let offset = device.exposureTargetOffset            // EV; + = mais claro que o alvo
        guard abs(offset) > 0.08 else { return }             // banda morta
        let isoAtualDev = device.iso
        let alvoISO = isoAtualDev * pow(2, -offset)          // corrige a exposição via ISO
        let suavizado = isoAtualDev + (alvoISO - isoAtualDev) * 0.4   // amortecimento
        let fmt = device.activeFormat
        let clamped = min(max(suavizado, fmt.minISO), fmt.maxISO)
        let dur = CMTime(seconds: ruaShutterAlvoSegundos, preferredTimescale: 1_000_000)
        do {
            try device.lockForConfiguration()
            device.setExposureModeCustom(duration: dur, iso: clamped)
            device.unlockForConfiguration()
        } catch { /* mantém o último estado válido */ }
        DispatchQueue.main.async { self.isoAtual = clamped }
    }
}
