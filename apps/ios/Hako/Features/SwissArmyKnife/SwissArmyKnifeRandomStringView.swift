import SwiftUI
import UIKit

struct SwissArmyKnifeRandomStringView: View {
    @State private var lengthText = "16"
    @State private var options = RandomStringGenerator()
    @State private var result = ""
    @State private var copied = false
    @State private var generationError: String?
    @State private var savedSets: [RandomStringPunctuationSet] = []
    @State private var libraryReady = false
    @State private var libraryError: String?
    @State private var savingSet: RandomStringPunctuationSet?
    @State private var showingSets = false
    @FocusState private var editingLength: Bool
    @FocusState private var editingSymbols: Bool

    private var configuration: RandomStringGenerator {
        var configuration = options
        configuration.length = Int(lengthText) ?? 0
        return configuration
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("字符串长度")
                        .font(.subheadline).foregroundStyle(.secondary)
                    TextField("1–1024", text: $lengthText)
                        .keyboardType(.numberPad)
                        .focused($editingLength)
                        .accessibilityLabel("字符串长度")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .contentShape(Rectangle())
                .onTapGesture { editingLength = true }
                .listRowInsets(EdgeInsets())
                Toggle("数字（0–9）", isOn: $options.includesDigits)
                Toggle("小写字母（a–z）", isOn: $options.includesLowercase)
                Toggle("大写字母（A–Z）", isOn: $options.includesUppercase)
                Toggle("标点符号（!@#…）", isOn: $options.includesPunctuation)
            } header: {
                Text("生成选项")
            } footer: {
                Text("长度为 1–1024 位，每种勾选的字符类型至少包含一个字符。标点符号使用英文半角字符，不包含空格。")
            }

            if options.includesPunctuation {
                Section {
                    Picker("兼容性范围", selection: $options.punctuationPreset) {
                        ForEach(RandomStringGenerator.PunctuationPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    if options.punctuationPreset == .custom {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("自定义标点集合")
                                .font(.subheadline).foregroundStyle(.secondary)
                            TextField("例如：!@#_-", text: $options.customPunctuation, axis: .vertical)
                                .font(.body.monospaced())
                                .lineLimit(2...4)
                                .keyboardType(.asciiCapable)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($editingSymbols)
                                .accessibilityLabel("自定义标点集合")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        if !savedSets.isEmpty {
                            Menu {
                                ForEach(savedSets) { entry in
                                    Button(entry.name) { useSet(entry) }
                                }
                            } label: { Label("使用已保存集合", systemImage: "text.badge.checkmark") }
                            .disabled(!libraryReady)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        }
                        Button {
                            savingSet = RandomStringPunctuationSet(symbols: options.customPunctuation)
                        } label: { Label("保存为命名集合", systemImage: "square.and.arrow.down") }
                        .disabled(!libraryReady || (try? RandomStringPunctuationSet.normalizedSymbols(options.customPunctuation)) == nil)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        Button { showingSets = true } label: { Label("管理已保存集合", systemImage: "list.bullet") }
                            .disabled(!libraryReady)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        if let libraryError {
                            Text(libraryError).font(.footnote).foregroundStyle(.red)
                            Button("重新读取集合", action: loadSets)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("实际使用（\(configuration.punctuationCharacters.count) 个）")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Text(configuration.punctuationCharacters.isEmpty ? "尚未设置" : String(configuration.punctuationCharacters))
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                } header: {
                    Text("标点符号范围")
                } footer: {
                    Text("S 到 D 按跨环境兼容性由高到低排列，所选范围包含更高等级的符号；具体使用仍需遵循目标系统的字符规则。只从显示的集合中生成标点，自定义集合自动去重。")
                }
            }

            if let message = configuration.validationMessage ?? generationError {
                Text(message)
                    .font(.footnote).foregroundStyle(.red)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            VStack {
                Button {
                    editingLength = false
                    editingSymbols = false
                    do {
                        result = try configuration.generate()
                        copied = false
                        generationError = nil
                    } catch {
                        generationError = error.localizedDescription
                    }
                } label: {
                    Label(result.isEmpty ? "生成字符串" : "重新生成", systemImage: "shuffle")
                }
                .buttonStyle(HakoActionButtonStyle())
                .disabled(configuration.validationMessage != nil)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if !result.isEmpty {
                Section {
                    Text(result)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("生成结果")
                        .accessibilityValue(result)
                    Button {
                        HakoClipboard.copy(result, source: "随机字符串", sensitive: true)
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制字符串", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(HakoActionButtonStyle(primary: false))
                } header: {
                    Text("生成结果 · \(result.count) 位")
                } footer: {
                    Text("更改选项后点击“重新生成”更新结果。字符串仅在本机生成，不上传或保存历史记录。")
                }
            }
        }
        .navigationTitle("随机字符串")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { editingLength = false; editingSymbols = false }
            }
        }
        .task { if !libraryReady { loadSets() } }
        .sheet(item: $savingSet) { entry in RandomStringPunctuationSetEditor(initial: entry, save: saveSet) }
        .sheet(isPresented: $showingSets) {
            RandomStringPunctuationLibraryView(sets: $savedSets, use: useSet, save: saveSet, remove: removeSet)
        }
    }

    private func loadSets() {
        do {
            savedSets = try RandomStringPunctuationLibrary.load()
            libraryReady = true; libraryError = nil
        } catch {
            libraryReady = false
            libraryError = "无法读取本机标点集合，原有内容未改动。"
        }
    }

    private func useSet(_ entry: RandomStringPunctuationSet) {
        options.punctuationPreset = .custom
        options.customPunctuation = entry.symbols
        editingSymbols = false
    }

    private func saveSet(_ entry: RandomStringPunctuationSet) throws {
        guard libraryReady else { throw RandomStringGenerator.GenerationError.invalidOptions("请先成功读取本机集合。") }
        var proposed = savedSets
        if let index = proposed.firstIndex(where: { $0.id == entry.id }) { proposed[index] = entry }
        else { proposed.append(entry) }
        savedSets = try RandomStringPunctuationLibrary.save(proposed)
    }

    private func removeSet(_ entry: RandomStringPunctuationSet) throws {
        guard libraryReady else { throw RandomStringGenerator.GenerationError.invalidOptions("请先成功读取本机集合。") }
        savedSets = try RandomStringPunctuationLibrary.save(savedSets.filter { $0.id != entry.id })
    }
}
