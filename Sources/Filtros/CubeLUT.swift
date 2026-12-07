// CubeLUT.swift
// Leitura de LUTs .cube importadas pelo usuário (v1.5). O app NÃO distribui LUT de terceiros:
// quem tem o arquivo importa. Na importação a LUT é convertida uma única vez para o formato do app
// (33³ em Display P3, ver ColorTable) — visor e foto usam o mesmo caminho da receita "Slide Suave".
//
// Dois tipos de entrada:
//   • display (Rec.709/sRGB): LUT feita para foto/vídeo já pronto. Aplicação direta.
//   • F-Log / F-Log2: LUT feita para vídeo log. A foto do iPhone já vem com contraste, então ele é
//     desfeito por uma curva aproximada antes de codificar em log. O resultado é APROXIMADO,
//     sobretudo nos tons claros.

import Foundation

struct CubeLUT {

    enum Entrada { case display, fLog, fLog2 }

    enum Erro: Error {
        case invalido          // não é .cube 3D válido
        case grandeDemais
        case logNaoSuportado   // log que o app não converte (F-Log2 C, S-Log, Apple Log…)

        var chave: String {
            switch self {
            case .invalido:        return "lut_error_invalid"
            case .grandeDemais:    return "lut_error_size"
            case .logNaoSuportado: return "lut_error_log"
            }
        }
    }

    static let tamanhoMaximo = 20_000_000   // 65³ da Fuji tem ~7,4 MB

    let dimensao: Int
    let valores: [Float]        // RGB intercalado, vermelho varia mais rápido
    let dominioMin: [Double]
    let dominioMax: [Double]
    let entrada: Entrada

    // MARK: - Leitura

    init(dados: Data, nomeArquivo: String) throws {
        guard dados.count <= Self.tamanhoMaximo else { throw Erro.grandeDemais }
        var n = 0
        var v = [Float]()
        var minimo = [0.0, 0.0, 0.0], maximo = [1.0, 1.0, 1.0]
        var descricao = nomeArquivo

        for linhaBytes in dados.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
            let linha = String(decoding: linhaBytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard let primeiro = linha.unicodeScalars.first else { continue }
            if primeiro == "#" || linha.hasPrefix("TITLE") { descricao += " " + linha; continue }
            let partes = linha.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if CharacterSet.letters.contains(primeiro) {
                switch partes[0] {
                case "LUT_3D_SIZE":
                    guard n == 0, partes.count == 2, let d = Int(partes[1]), (2...65).contains(d) else { throw Erro.invalido }
                    n = d
                    v.reserveCapacity(d * d * d * 3)
                case "DOMAIN_MIN": minimo = try Self.trio(partes.dropFirst())
                case "DOMAIN_MAX": maximo = try Self.trio(partes.dropFirst())
                case "LUT_3D_INPUT_RANGE":
                    let f = partes.dropFirst().compactMap { Double($0) }
                    guard f.count == 2 else { throw Erro.invalido }
                    minimo = [f[0], f[0], f[0]]; maximo = [f[1], f[1], f[1]]
                case "LUT_1D_SIZE": throw Erro.invalido
                default: continue
                }
            } else {
                guard n > 0, v.count < n * n * n * 3 else { throw Erro.invalido }
                for x in try Self.trio(partes[...]) { v.append(Float(x)) }
            }
        }
        guard n > 0, v.count == n * n * n * 3,
              zip(minimo, maximo).allSatisfy({ $0 < $1 }) else { throw Erro.invalido }
        dimensao = n; valores = v; dominioMin = minimo; dominioMax = maximo
        entrada = try Self.detectarEntrada(descricao)
    }

    private static func trio<S: Sequence>(_ partes: S) throws -> [Double] where S.Element == Substring {
        let f = partes.compactMap { Double($0) }
        guard f.count == 3, f.allSatisfy({ $0.isFinite }) else { throw Erro.invalido }
        return f
    }

    // O .cube não tem campo para o espaço de entrada: só o nome do arquivo e os comentários dizem.
    static func detectarEntrada(_ descricao: String) throws -> Entrada {
        let t = descricao.uppercased().filter { $0.isLetter || $0.isNumber }
        if t.contains("FLOG2C") || t.contains("FGAMUTC") { throw Erro.logNaoSuportado }
        if t.contains("FLOG2") { return .fLog2 }
        if t.contains("FLOG") { return .fLog }
        for outro in ["SLOG", "CLOG", "VLOG", "NLOG", "LOGC", "APPLELOG", "DLOG", "LLOG"] where t.contains(outro) {
            throw Erro.logNaoSuportado
        }
        return .display
    }

    // "pasta\\FLog2_to_NOME_33grid_V.1.00.cube" -> "NOME". Outros nomes: só tira extensão e "_".
    static func nomeSugerido(_ arquivo: String) -> String {
        var s = arquivo.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? arquivo
        if s.lowercased().hasSuffix(".cube") { s = String(s.dropLast(5)) }
        if let r = s.range(of: "_to_", options: .caseInsensitive) { s = String(s[r.upperBound...]) }
        for padrao in ["_\\d+grid.*$", "_BT\\.?709.*$"] {
            s = s.replacingOccurrences(of: padrao, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "LUT" : String(s.prefix(28))
    }

    // MARK: - Conversão para o cubo do app

    func cuboDoApp() -> Data {
        ColorTable.gerar { p3 in
            // A LUT trabalha em Rec.709; cores P3 fora dele são limitadas à borda.
            let srgb = ColorTable.srgbLinear(p3Linear: p3.map(ColorTable.decodificar)).map { min(max($0, 0), 1) }
            let e: [Double]
            switch entrada {
            case .display: e = srgb.map(ColorTable.codificar)
            case .fLog:    e = Self.paraCena(srgb).map(Self.fLog)
            case .fLog2:   e = Self.paraCena(srgb).map(Self.fLog2)
            }
            let saida = amostrar(e).map { ColorTable.decodificar(min(max($0, 0), 1)) }
            return ColorTable.p3Linear(srgbLinear: saida).map { ColorTable.codificar(min(max($0, 0), 1)) }
        }
    }

    private func amostrar(_ rgb: [Double]) -> [Double] {
        let n = dimensao
        var i = [0, 0, 0], d = [0.0, 0.0, 0.0]
        for k in 0..<3 {
            let t = (rgb[k] - dominioMin[k]) / (dominioMax[k] - dominioMin[k])
            let f = min(max(t, 0), 1) * Double(n - 1)
            i[k] = min(Int(f), n - 2)
            d[k] = f - Double(i[k])
        }
        var o = [0.0, 0.0, 0.0]
        for canto in 0..<8 {
            let b = [canto & 1, (canto >> 1) & 1, (canto >> 2) & 1]
            let w = (0..<3).reduce(1.0) { $0 * (b[$1] == 1 ? d[$1] : 1 - d[$1]) }
            guard w > 0 else { continue }
            let base = 3 * ((i[0] + b[0]) + n * (i[1] + b[1]) + n * n * (i[2] + b[2]))
            for k in 0..<3 { o[k] += w * Double(valores[base + k]) }
        }
        return o
    }

    // MARK: - Foto pronta -> luz da cena -> log (aproximação)

    // Desfaz o contraste típico de uma foto pronta: cinza médio fica em 0,18 e as altas luzes se
    // abrem acima de 1. Ajustada para que uma LUT "padrão" devolva os cinzas quase intactos.
    private static func abrirContraste(_ e: Double) -> Double {
        let x = max(e, 1e-5)
        return 0.385 * pow(x, 1.059) / pow(1.084 - pow(x, 2.853), 1.757)
    }

    // Só por canal, a pele clara satura demais; só pelo canal máximo, perde cor. Usa uma mistura.
    private static func paraCena(_ srgbLinear: [Double]) -> [Double] {
        let lin = srgbLinear.map { max($0, 1e-6) }
        let m = lin.max()!
        let ganho = abrirContraste(ColorTable.codificar(m)) / m
        let mistura = 0.63
        var s = lin.map { pow(abrirContraste(ColorTable.codificar($0)), mistura) * pow($0 * ganho, 1 - mistura) }
        let y = 0.2126 * s[0] + 0.7152 * s[1] + 0.0722 * s[2]
        s = s.map { max(y + 0.97 * ($0 - y), 0) }
        // Rec.709 -> Rec.2020 (primárias do F-Gamut).
        return [0.6274 * s[0] + 0.3293 * s[1] + 0.0433 * s[2],
                0.0691 * s[0] + 0.9195 * s[1] + 0.0114 * s[2],
                0.0164 * s[0] + 0.0880 * s[1] + 0.8956 * s[2]]
    }

    private static func fLog2(_ x: Double) -> Double {
        x >= 0.000889 ? 0.245281 * log10(5.555556 * x + 0.064829) + 0.384316 : 8.799461 * x + 0.092864
    }

    private static func fLog(_ x: Double) -> Double {
        x >= 0.00089 ? 0.344676 * log10(0.555556 * x + 0.009468) + 0.790453 : 8.735631 * x + 0.092864
    }
}
