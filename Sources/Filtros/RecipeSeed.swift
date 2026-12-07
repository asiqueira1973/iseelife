// RecipeSeed.swift
// Seed das 4 receitas de `receita` na primeira execução do app (spec seção 7 e regra 11.2).
// Inserção idempotente: só popula se a tabela `receita` estiver vazia (verificado no
// onAppear do app root). Somente-leitura depois disso — o usuário não edita receitas no MVP.
//
// Os valores vêm literalmente da tabela 11.2. Onde a spec dá faixa ("+3 a +4") ou termo
// qualitativo ("quente", "fria", "neutro"), o valor concreto escolhido está anotado aqui e
// registrado como interpretação em DOCUMENTACAO-TECNICA.md (item 6 — divergências).
//
// Convenção de temperatura_wb_kelvin: é o Kelvin ASSUMIDO da cena (como o dial de WB de uma
// câmera). Valor BAIXO esfria/azula o resultado; valor ALTO esquenta — por isso Soft "fria"
// = 2650K (explícito no spec). nil = segue o WB automático
// do sensor, sem shift (regra 11.2).

import Foundation
import SwiftData

enum RecipeSeed {

    // Sincroniza o catálogo fixo (regra 11.2 / seção 7). `receita` é dado somente-leitura do
    // app, não do usuário — então SEMPRE reflete os valores canônicos do código. Faz upsert por
    // `nomeExibicao` (a identidade estável da receita): insere o que falta e atualiza in-place o
    // que existe, mantendo o mesmo `id` — assim `configuracao_usuario.receitaAtivaID` continua
    // válido mesmo quando a ORDEM muda (ex.: ao inserir "Neutra" na frente, "Soft" continua
    // sendo o mesmo objeto, só muda a ordem_exibicao). Ajustes de receita propagam na próxima
    // abertura, mesmo em app já instalado.
    static func sincronizarCatalogo(context: ModelContext) {
        let existentes = (try? context.fetch(FetchDescriptor<Receita>())) ?? []
        // Só as fixas: uma LUT importada com o nome de uma receita do app não pode ser sobrescrita.
        let porNome = Dictionary(existentes.filter { !$0.criadaPeloUsuario }.map { ($0.nomeExibicao, $0) }, uniquingKeysWith: { a, _ in a })

        for canonica in receitasPadrao() {
            if let atual = porNome[canonica.nomeExibicao] {
                atual.ordemExibicao = canonica.ordemExibicao
                atual.inspiracao = canonica.inspiracao
                atual.highlight = canonica.highlight
                atual.shadow = canonica.shadow
                atual.saturacao = canonica.saturacao
                atual.temperaturaWbKelvin = canonica.temperaturaWbKelvin
                atual.tintaWb = canonica.tintaWb
                atual.intensidadeGrao = canonica.intensidadeGrao
                atual.nitidez = canonica.nitidez
                atual.monocromatico = canonica.monocromatico
                atual.filtroMono = canonica.filtroMono
                atual.ajusteVermelho = canonica.ajusteVermelho
                atual.ajusteAzul = canonica.ajusteAzul
                atual.efeitoColorChrome = canonica.efeitoColorChrome
                atual.efeitoColorChromeAzul = canonica.efeitoColorChromeAzul
                atual.clareza = canonica.clareza
                atual.tamanhoGrao = canonica.tamanhoGrao
                atual.criadaPeloUsuario = canonica.criadaPeloUsuario
                atual.tabelaCor = canonica.tabelaCor
            } else {
                context.insert(canonica)
            }
        }

        // Remove receitas FIXAS que saíram do catálogo (ex.: Retrô/Retrato/Dourada removidas na
        // v1.1). Não mexe em receitas criadas pelo usuário (roadmap).
        let nomesCanonicos = Set(receitasPadrao().map { $0.nomeExibicao })
        for r in existentes where !r.criadaPeloUsuario && !nomesCanonicos.contains(r.nomeExibicao) {
            context.delete(r)
        }

        try? context.save()
    }

    // Catálogo fixo. Ordem 1 = "Neutra" (imagem crua do iPhone, padrão). Depois: Slide Suave (tabela
    // de cor própria), Soft, Retrato 400 e as 2 P&B inspiradas na Ricoh GR III (Monochrome Film e
    // Black & White Negative). Removidas a pedido do Alexandre em 06/12/2026: Classic, Color Film,
    // Americana Color e Analog Film (o sincronizarCatalogo apaga as não-canônicas na próxima
    // abertura; quem usava uma delas volta para a Neutra).
    static func receitasPadrao() -> [Receita] {
        [
            // "Neutra" — imagem crua, SEM receita. Todos os parâmetros neutros: o RecipePipeline
            // passa o frame do sensor sem alteração. É a receita de ordem 1 (padrão neutro,
            // regra 11.3) — agora, de fato, o raw do iPhone.
            Receita(
                nomeExibicao: "Neutra",
                inspiracao: "Câmera do iPhone (sem receita)",
                highlight: 0,
                shadow: 0,
                saturacao: 0,
                temperaturaWbKelvin: nil,     // segue o WB do sensor, sem shift
                tintaWb: 0,
                intensidadeGrao: .nenhum,
                nitidez: 0,
                monocromatico: false,
                filtroMono: nil,
                ordemExibicao: 1
            ),
            // "Slide Suave" — filme slide de retrato: cores vivas (azul e tons escuros de pele), pele
            // clara contida, cinzas neutros. Todo o caráter vem da tabela por matiz (ColorTable);
            // os parâmetros globais ficam zerados de propósito. Nome sem marca de terceiro.
            Receita(
                nomeExibicao: "Slide Suave",
                inspiracao: "Filme slide de retrato",
                highlight: 0,
                shadow: 0,
                saturacao: 0,
                temperaturaWbKelvin: nil,
                tintaWb: 0,
                intensidadeGrao: .nenhum,
                nitidez: 0,
                monocromatico: false,
                filtroMono: nil,
                ordemExibicao: 2,
                tabelaCor: .slideSuave
            ),
            // "Soft" — insp. Astia/Soft. AJUSTE VISUAL (device, a pedido do Alexandre): o spec
            // dava WB 2650K + tint -8, que juntos deixavam a receita verde-teal — longe do
            // Astia real (suave, baixo contraste, saturação contida, pele levemente quente, sem
            // dominante verde). Revisado para bater com a referência: WB neutra-suave e um sopro
            // de magenta no lugar do verde. Registrado em DOCUMENTACAO-TECNICA.md (divergências).
            Receita(
                nomeExibicao: "Soft",
                inspiracao: "Astia/Soft",
                highlight: -4,  // -2,0 em meio-passo ×2
                shadow: 0,      //  0
                saturacao: -4,  // -2,0
                temperaturaWbKelvin: 5600,   // era 2650 (azul demais) -> neutra-suave
                tintaWb: 1,                  // era -8 (verde) -> +1 sopro de magenta (pele)
                intensidadeGrao: .nenhum,
                nitidez: -1,
                monocromatico: false,
                filtroMono: nil,
                ordemExibicao: 3
            ),
            // ---- Receita aprovada no TestFlight (mantida). hl/sh/sat em MEIO-PASSO ×2. Nome NÃO
            // usa marca de terceiro; o número 400 é a sensibilidade ISO (genérica).

            // "Retrato 400" — negativo de retrato ISO 400: tons de pele quentes, contido, grão fino.
            Receita(
                nomeExibicao: "Retrato 400",
                inspiracao: "Negativo de retrato ISO 400",
                highlight: 0,                 //  0
                shadow: -4,                   // -2
                saturacao: 4,                 // +2 (Color)
                temperaturaWbKelvin: 5200,
                tintaWb: 0,                   // eixo verde/magenta (o R/B vai nos ajustes abaixo)
                intensidadeGrao: .forte,      // Grain Effect: Strong
                nitidez: -2,                  // Sharpness -2
                monocromatico: false,
                filtroMono: nil,
                ordemExibicao: 4,
                ajusteVermelho: 1,            // WB +1 Red
                ajusteAzul: -6,               // WB -6 Blue
                efeitoColorChrome: .forte,    // Color Chrome: Strong
                efeitoColorChromeAzul: .desligado, // Color Chrome Blue: Off
                clareza: -2,                  // Clarity -2
                tamanhoGrao: .pequeno         // Grain: Small
            ),

            // ---- Receitas NOVAS (TestFlight) — inspiradas em receitas Ricoh GR III (Image Control).
            // O Image Control da Ricoh tem mais controles que o pipeline do app (Hue, High/Low Key,
            // Contrast base, Shading, Toning, Filter Effect, correções de highlight/shadow/iluminação
            // periférica) — SEM campo no modelo, então são APROXIMAÇÕES a calibrar no device:
            //   • saturacao  <- Saturation
            //   • highlight  <- Contrast (Highlight)   [sinal direto; se vier invertido, trocar]
            //   • shadow     <- Contrast (Shadow)       [sinal direto; idem]
            //   • nitidez    <- Sharpness   • clareza <- Clarity   • grão <- Grain Effect
            //   • WB: usa CT quando informado; a compensação A/G (âmbar/verde) vira ajuste R/B + tinta.
            // Hue, High/Low Key e Contrast base ficam de fora (sem campo). hl/sh/sat em MEIO-PASSO ×2.

            // "Monochrome Film" — BW Monotone, contraste baixo (Contrast Highlight/Shadow -4/-4),
            // grão leve. Filter Effect 2 sem mapa limpo -> sem filtro.
            Receita(
                nomeExibicao: "Monochrome Film",
                inspiracao: "Ricoh GR — BW Monotone",
                highlight: -8,                // Contrast (Highlight) -4  -> -4 ×2
                shadow: -8,                   // Contrast (Shadow) -4     -> -4 ×2
                saturacao: 0,                 // mono
                temperaturaWbKelvin: nil,     // irrelevante em mono
                tintaWb: 0,
                intensidadeGrao: .fraco,      // Grain Effect 1
                nitidez: 1,                   // Sharpness +1
                monocromatico: true,
                filtroMono: nil,              // Filter Effect 2 (sem mapa) -> nenhum
                ordemExibicao: 5,
                clareza: 2,                   // Clarity +2
                tamanhoGrao: .pequeno
            ),

            // "Black & White Negative" — Hi-Contrast B&W, highlights suaves (Contrast Highlight -4),
            // grão mais presente (Grain Effect 2).
            Receita(
                nomeExibicao: "Black & White Negative",
                inspiracao: "Ricoh GR — Hi-Contrast B&W",
                highlight: -8,                // Contrast (Highlight) -4  -> -4 ×2
                shadow: 0,                    // Contrast (Shadow) 0
                saturacao: 0,                 // mono
                temperaturaWbKelvin: nil,     // irrelevante em mono
                tintaWb: 0,
                intensidadeGrao: .medio,      // Grain Effect 2
                nitidez: -1,                  // Sharpness -1
                monocromatico: true,
                filtroMono: nil,              // Filter Effect Off
                ordemExibicao: 6,
                clareza: 2,                   // Clarity +2
                tamanhoGrao: .pequeno
            ),
        ]
    }
}
