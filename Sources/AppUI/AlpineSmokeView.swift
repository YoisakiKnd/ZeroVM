// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct AlpineSmokeView: View {
    @ObservedObject var session: AlpineSmokeSession
    let library: URL
    let log: PhaseZeroLog
    @State private var pickingFolder = false
    @State private var command = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("状态", value: session.status.rawValue)
            if session.canStart {
                Button("启动 Alpine 系统盘并联网") {
                    session.startPrepared(library: library, log: log, mode: .systemNetwork)
                }
                .buttonStyle(.borderedProminent)
                Button("启动 Alpine 系统盘") {
                    session.startPrepared(library: library, log: log, mode: .system)
                }
                Button("启动持久 Alpine") {
                    session.startPrepared(library: library, log: log, mode: .data)
                }
                Button("启动临时 Alpine") { session.startPrepared(library: library, log: log) }
                Button("手动选择启动文件夹") { pickingFolder = true }
                    .font(.footnote)
            }
            if let error = session.error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }

            ScrollViewReader { scroll in
                ScrollView {
                    Text(session.output)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("console-end")
                }
                .frame(maxHeight: .infinity)
                .onChange(of: session.output) { _ in
                    scroll.scrollTo("console-end", anchor: .bottom)
                }
            }

            HStack {
                TextField("串口命令", text: $command)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .onSubmit(send)
                Button("发送", action: send)
                    .disabled(command.isEmpty)
            }
            .disabled(!session.canSend)

            if session.canShutDown {
                Button("关闭 Alpine") { session.requestShutdown(log: log) }
                    .buttonStyle(.bordered)
            } else if session.status == .shell {
                Text("输入 exit 可退出 shell 并关闭客户机。").font(.footnote)
            }
        }
        .padding()
        .navigationTitle("Alpine · TCTI")
        .toolbar {
            Button("复制串口") { UIPasteboard.general.string = session.output }
                .disabled(session.output.isEmpty)
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { selection in
            switch selection {
            case .success(let folder): session.start(folder: folder, library: library, log: log)
            case .failure(let error): session.reportImportError(error)
            }
        }
    }

    private func send() {
        guard session.canSend, !command.isEmpty else { return }
        session.send(command)
        command = ""
    }
}
