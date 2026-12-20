import SwiftUI

/// 外部 MCP 工具：填一个远程服务器地址，连上后就能看到并使用它的工具。
struct MCPView: View {
    @StateObject private var client = MCPClient()
    @Environment(\.dismiss) private var dismiss

    @State private var serverURL = ""
    @State private var transport: MCPClient.Transport = .streamableHTTP
    @State private var key = ""
    @State private var toolForCall: MCPClient.Tool?
    @State private var argumentsJSON = ""
    @State private var outputText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("服务器地址", text: $serverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Picker("传输方式", selection: $transport) {
                        ForEach(MCPClient.Transport.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    SecureField(client.hasKey ? "已保存 key，填写可替换" : "API key（可选）", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("服务器")
                } footer: {
                    Text("只支持远程 MCP 服务器（https）。地址一般以 /mcp 或 /sse 结尾，具体看服务商的说明。key 只存在这台手机的钥匙串里。")
                }

                Section {
                    Button {
                        saveSettings()
                        Task { await client.connect() }
                    } label: {
                        Label(client.isBusy ? "正在连接…" : "连接并列出工具", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(client.isBusy || serverURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    if !client.tools.isEmpty {
                        Button(role: .destructive) {
                            client.disconnect()
                            outputText = nil
                        } label: {
                            Label("断开", systemImage: "xmark.circle")
                        }
                    }
                }

                if let error = client.errorMessage {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if !client.tools.isEmpty {
                    Section("工具（\(client.tools.count)）") {
                        ForEach(client.tools) { tool in
                            Button {
                                toolForCall = tool
                                argumentsJSON = ""
                                outputText = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tool.name)
                                        .font(.subheadline.weight(.semibold))
                                    if !tool.description.isEmpty {
                                        Text(tool.description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }

                if let outputText {
                    Section("结果") {
                        Text(outputText)
                            .font(.footnote)
                            .textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = outputText
                        } label: {
                            Label("复制结果", systemImage: "doc.on.doc")
                        }
                    }
                }

                if !client.log.isEmpty {
                    Section("记录") {
                        ForEach(Array(client.log.suffix(6).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("MCP 工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                serverURL = client.serverURL
                transport = client.transport
            }
            .sheet(item: $toolForCall) { tool in
                MCPToolCallView(tool: tool, client: client) { result in
                    outputText = result
                }
            }
        }
    }

    private func saveSettings() {
        client.serverURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        client.transport = transport
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            client.apiKey = trimmedKey
            key = ""
        }
    }
}

/// 给一个工具填参数（JSON）并调用。
struct MCPToolCallView: View {
    let tool: MCPClient.Tool
    let client: MCPClient
    let onResult: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var argumentsJSON = ""
    @State private var isCalling = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("参数说明") {
                    Text(tool.inputSchema)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Section("参数（JSON 对象）") {
                    TextEditor(text: $argumentsJSON)
                        .frame(minHeight: 120)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(tool.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCalling ? "调用中…" : "调用") { call() }
                        .disabled(isCalling)
                }
            }
        }
    }

    private func call() {
        isCalling = true
        errorMessage = nil
        Task {
            defer { isCalling = false }
            if let result = await client.call(tool: tool.name, argumentsJSON: argumentsJSON) {
                onResult(result)
                dismiss()
            } else {
                errorMessage = client.errorMessage ?? "调用失败"
            }
        }
    }
}
