// ColorTable.swift
// Tabelas de cor (3D LUT) geradas por CÓDIGO, para receitas que precisam tratar cada matiz de
// um jeito — coisa que saturação/WB globais não fazem. Nenhum arquivo .cube de terceiros entra
// no app: os valores abaixo são nossos, escolhidos à mão e calibráveis no device.
//
// A conta é feita em Oklch (luminosidade, croma, matiz), espaço perceptual em que mexer na
// saturação de uma cor não muda o brilho aparente dela. A tabela é indexada em Display P3, o
// espaço das fotos do iPhone, para não cortar as cores fora do sRGB.

import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

enum ColorTable {

    private static let dimensao = 33
    static let bytesDoCubo = dimensao * dimensao * dimensao * 4 * MemoryLayout<Float>.size
    private static let espaco = CGColorSpace(name: CGColorSpace.displayP3)!

    // Gerada uma única vez, no primeiro uso (static let é thread-safe), e reusada a cada frame.
    private static let dadosSlideSuave = gerar { paraP3(slideSuave(paraOklch($0))) }

    static func aplicar(_ tabela: TabelaCor, to image: CIImage) -> CIImage {
        switch tabela {
        case .slideSuave: return aplicar(cubo: dadosSlideSuave, to: image)
        }
    }

    // Aplica um cubo já no formato do app (33³ RGBA Float, indexado em Display P3). É o mesmo
    // caminho das LUTs importadas pelo usuário (CubeLUT.swift).
    static func aplicar(cubo dados: Data, to image: CIImage) -> CIImage {
        guard dados.count == bytesDoCubo else { return image }
        let f = CIFilter.colorCubeWithColorSpace()
        f.inputImage = image
        f.cubeDimension = Float(dimensao)
        f.cubeData = dados
        f.colorSpace = espaco
        return f.outputImage ?? image
    }

    // MARK: - "Slide Suave": filme slide de retrato

    // Cores vivas com pele clara contida; cinzas seguem neutros (só o croma é multiplicado).
    // A 1ª calibração (metade destes ganhos) ficou igual à Neutra no iPhone; reforçada em 06/12/2026.
    // Matizes Oklch: pele ~50, folhagem ~125, ciano ~205, céu/azul ~255.
    private static func slideSuave(_ c: Oklch) -> Oklch {
        var s = c

        // Tom: sombras um pouco mais firmes, meios-tons abertos, altas luzes seguras.
        s.l += -0.032 * sino(c.l, 0.27, 0.10) + 0.020 * sino(c.l, 0.64, 0.10) - 0.010 * sino(c.l, 0.88, 0.05)

        // Saturação por matiz. Na faixa da pele depende do brilho: clara contida, escura mais rica.
        let pele = sinoMatiz(c.h, 50, 26)
        let claro = suave(0.45, 0.75, c.l)
        var ganho = pele * (0.28 * (1 - claro) - 0.03 * claro)
        ganho += 0.40 * sinoMatiz(c.h, 255, 30)
        ganho += 0.24 * sinoMatiz(c.h, 130, 22)
        ganho += 0.12 * sinoMatiz(c.h, 22, 12)
        // Cores já muito saturadas recebem menos ganho, para não chapar.
        if ganho > 0 { ganho *= 1 - suave(0.18, 0.32, c.c) }
        s.c = c.c * (1 + ganho)

        // Matiz: pele para o dourado, folhagem para o amarelo, ciano para o azul.
        s.h += 5 * pele - 6 * sinoMatiz(c.h, 130, 22) + 9 * sinoMatiz(c.h, 205, 24)
        return s
    }

    // MARK: - Geração

    private struct Oklch { var l: Double; var c: Double; var h: Double }

    // `look` recebe e devolve RGB em Display P3 codificado (0...1).
    static func gerar(_ look: ([Double]) -> [Double]) -> Data {
        let n = dimensao
        var v = [Float]()
        v.reserveCapacity(n * n * n * 4)
        // Ordem exigida pelo CIColorCube: vermelho varia mais rápido, azul mais devagar.
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let e = [r, g, b].map { Double($0) / Double(n - 1) }
            for x in look(e) { v.append(Float(x)) }
            v.append(1)
        } } }
        return v.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static func sino(_ x: Double, _ centro: Double, _ largura: Double) -> Double {
        let d = (x - centro) / largura
        return exp(-0.5 * d * d)
    }

    private static func sinoMatiz(_ h: Double, _ centro: Double, _ largura: Double) -> Double {
        sino((h - centro).remainder(dividingBy: 360), 0, largura)
    }

    private static func suave(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: - Conversões (P3 e sRGB usam a mesma curva de codificação)

    static func decodificar(_ e: Double) -> Double { e <= 0.04045 ? e / 12.92 : pow((e + 0.055) / 1.055, 2.4) }
    static func codificar(_ x: Double) -> Double { x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055 }

    // Fora do sRGB o resultado fica negativo ou acima de 1 (sRGB estendido).
    static func srgbLinear(p3Linear p: [Double]) -> [Double] {
        [1.2249402 * p[0] - 0.2249402 * p[1],
         -0.0420570 * p[0] + 1.0420570 * p[1],
         -0.0196376 * p[0] - 0.0786361 * p[1] + 1.0982736 * p[2]]
    }

    static func p3Linear(srgbLinear c: [Double]) -> [Double] {
        [0.8224620 * c[0] + 0.1775380 * c[1],
         0.0331942 * c[0] + 0.9668058 * c[1],
         0.0170826 * c[0] + 0.0723974 * c[1] + 0.9105199 * c[2]]
    }

    private static func paraOklch(_ p3: [Double]) -> Oklch {
        let rgb = srgbLinear(p3Linear: p3.map(decodificar))
        let r = rgb[0], g = rgb[1], b = rgb[2]
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let a1 = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let b1 = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        return Oklch(l: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                     c: hypot(a1, b1), h: atan2(b1, a1) * 180 / .pi)
    }

    // Fora do gamut P3, reduz só o croma (preserva matiz e brilho) em vez de cortar por canal.
    private static func paraP3(_ c: Oklch) -> [Double] {
        func cabe(_ v: [Double]) -> Bool { v.allSatisfy { $0 >= -0.0005 && $0 <= 1.0005 } }
        var lin = p3Linear(c)
        if !cabe(lin) {
            var baixo = 0.0, alto = c.c
            for _ in 0..<18 {
                let meio = (baixo + alto) / 2
                if cabe(p3Linear(Oklch(l: c.l, c: meio, h: c.h))) { baixo = meio } else { alto = meio }
            }
            lin = p3Linear(Oklch(l: c.l, c: baixo, h: c.h))
        }
        return lin.map { codificar(min(max($0, 0), 1)) }
    }

    private static func p3Linear(_ c: Oklch) -> [Double] {
        let a = c.c * cos(c.h * .pi / 180), b = c.c * sin(c.h * .pi / 180)
        func cubo(_ x: Double) -> Double { x * x * x }
        let l = cubo(c.l + 0.3963377774 * a + 0.2158037573 * b)
        let m = cubo(c.l - 0.1055613458 * a - 0.0638541728 * b)
        let s = cubo(c.l - 0.0894841775 * a - 1.2914855480 * b)
        let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let z = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return p3Linear(srgbLinear: [r, g, z])
    }
}
