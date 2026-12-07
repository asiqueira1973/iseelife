// RecipeCarousel.swift
// Carrossel horizontal de receitas na base do Modo Rua (design tela 03 / critério 8.4).
// Cada item é uma miniatura de preview ao vivo; a receita ativa ganha borda e rótulo âmbar
// (accent só no estado ativo — spec seção 16). É um dos 4 elementos de UI do Modo Rua.

import SwiftUI

struct RecipeCarousel: View {
    let receitas: [Receita]
    let ativa: Receita
    let camera: CameraSession
    var aoSelecionar: (Receita) -> Void
    var aoAdicionar: () -> Void

    // Coluna de largura fixa: nome longo quebra em 2 linhas em vez de afastar os quadros.
    private let larguraColuna: CGFloat = 76

    var body: some View {
        ScrollViewReader { rolagem in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 4) {
                    ForEach(receitas) { receita in
                        let ativoBool = receita.id == ativa.id
                        VStack(spacing: 6) {
                            RecipeThumbnail(receita: receita, camera: camera, lado: 64)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(ativoBool ? Estilo.accent : .clear, lineWidth: 2.5)
                                )
                            Text(receita.nomeExibicao)
                                .font(.system(size: 12, weight: ativoBool ? .bold : .regular))
                                .foregroundStyle(ativoBool ? Estilo.accent : Estilo.textoSecundario)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(width: larguraColuna)
                        .id(receita.id)
                        .contentShape(Rectangle())
                        .onTapGesture { aoSelecionar(receita) }
                    }
                    // Abre o seletor expandido, onde se importa e apaga LUT.
                    Button(action: aoAdicionar) {
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Estilo.textoSecundario)
                            .frame(width: 64, height: 64)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.white.opacity(0.25), lineWidth: 1))
                    }
                    .frame(width: larguraColuna)
                    .accessibilityLabel(L("lut_import"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            // LUT importada fica no fim da lista: sem isto a receita ativa abriria fora da tela.
            .onAppear { rolagem.scrollTo(ativa.id, anchor: .center) }
            .onChange(of: ativa.id) { _, id in
                withAnimation { rolagem.scrollTo(id, anchor: .center) }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.black.opacity(0.45))
        )
    }
}
