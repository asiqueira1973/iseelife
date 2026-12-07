// RecipeSelectorSheet.swift
// Seletor de receita expandido (tela 05 / critério 8.4). Grade de 2 colunas com as receitas,
// miniatura de preview ao vivo, nome e a receita ativa destacada (borda + check âmbar).
// Apresentado como sheet sobre o visor. Lê `receita`; escreve a escolha via callback.

import SwiftUI
import UniformTypeIdentifiers

struct RecipeSelectorSheet: View {
    let receitas: [Receita]
    let ativa: Receita
    let camera: CameraSession
    var aoSelecionar: (Receita) -> Void
    var aoFechar: () -> Void
    // LUTs do usuário (v1.5): importar .cube e apagar as importadas.
    var importando: Bool
    @Binding var mensagem: String?
    var aoImportar: ([URL]) -> Void
    var aoApagar: (Receita) -> Void

    @State private var escolhendoArquivo = false
    @State private var paraApagar: Receita?

    private let colunas = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("recipes_title"))
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button(L("close"), action: aoFechar)
                    .font(.system(size: 17))
                    .foregroundStyle(Estilo.textoSecundario)
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 18)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    botaoImportar
                    LazyVGrid(columns: colunas, spacing: 16) {
                        ForEach(receitas) { receita in
                            tile(receita)
                        }
                    }
                    Text(L("recipes_live_note"))
                        .font(.system(size: 14))
                        .foregroundStyle(Estilo.textoSecundario)
                }
                .padding(.horizontal, 20).padding(.bottom, 24)
            }
        }
        // .cube não é um tipo registrado no iOS: aceita qualquer arquivo e o CubeLUT valida.
        .fileImporter(isPresented: $escolhendoArquivo, allowedContentTypes: [.data],
                      allowsMultipleSelection: true) { resultado in
            if case .success(let urls) = resultado { aoImportar(urls) }
        }
        .alert(L("lut_error_title"), isPresented: Binding(get: { mensagem != nil },
                                                         set: { if !$0 { mensagem = nil } })) {
            Button(L("close"), role: .cancel) {}
        } message: { Text(mensagem ?? "") }
        .alert(L("lut_delete_title"), isPresented: Binding(get: { paraApagar != nil },
                                                          set: { if !$0 { paraApagar = nil } }),
               presenting: paraApagar) { receita in
            Button(L("lut_delete"), role: .destructive) { aoApagar(receita) }
            Button(L("cancel"), role: .cancel) {}
        } message: { Text($0.nomeExibicao) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black.ignoresSafeArea())
    }

    private var botaoImportar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { escolhendoArquivo = true } label: {
                HStack(spacing: 8) {
                    if importando { ProgressView().tint(.white) } else { Image(systemName: "square.and.arrow.down") }
                    Text(L(importando ? "lut_importing" : "lut_import"))
                }
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Estilo.painel))
            }
            .disabled(importando)
            Text(L("lut_hint")).font(.system(size: 13)).foregroundStyle(Estilo.textoSecundario)
            // Só um link: o usuário baixa no site do fabricante; o app não baixa nem embute LUT.
            Link(destination: URL(string: "https://www.fujifilm-x.com/global/support/download/lut/")!) {
                HStack(spacing: 6) {
                    Text(L("lut_fuji_link"))
                    Image(systemName: "arrow.up.right")
                }
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Estilo.accent)
                .padding(.vertical, 6)
            }
            Text(L("lut_fuji_hint")).font(.system(size: 13)).foregroundStyle(Estilo.textoSecundario)
        }
    }

    private func tile(_ receita: Receita) -> some View {
        let ativoBool = receita.id == ativa.id
        return VStack(alignment: .leading, spacing: 10) {
            RecipeThumbnail(receita: receita, camera: camera, lado: 160, cantos: 14)
                .frame(maxWidth: .infinity)
            HStack {
                Text(receita.nomeExibicao)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(ativoBool ? Estilo.accent : .white)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                if ativoBool {
                    Image(systemName: "checkmark").foregroundStyle(Estilo.accent)
                }
                if receita.criadaPeloUsuario {
                    Button { paraApagar = receita } label: {
                        Image(systemName: "trash").foregroundStyle(Estilo.textoSecundario)
                            .frame(width: 32, height: 32)
                    }
                    .accessibilityLabel(L("lut_delete"))
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(ativoBool ? Estilo.accent : Color.white.opacity(0.12),
                        lineWidth: ativoBool ? 2.5 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { aoSelecionar(receita) }
    }
}
