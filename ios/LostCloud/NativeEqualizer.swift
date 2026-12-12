import SwiftUI

extension Notification.Name {
    static let lostCloudEqualizerChanged = Notification.Name("LostCloudEqualizerChanged")
}

struct EqualizerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var player: PlayerStore
    @ObservedObject var library: LibraryStore
    @AppStorage("lostcloud.eq.enabled") private var enabled = false
    @AppStorage("lostcloud.eq.gains") private var encodedGains = "0,0,0,0,0"
    @State private var gains = [0.0, 0, 0, 0, 0]
    private let frequencies = ["60 Гц", "250 Гц", "1 кГц", "4 кГц", "12 кГц"]
    private let presets: [(String, [Double])] = [("Ровно", [0,0,0,0,0]), ("Больше баса", [5,3,0,-1,0]), ("Вокал", [-2,0,3,3,0]), ("Мягкий", [2,1,0,-2,-3])]

    var body: some View {
        Form {
            Section {
                Toggle("Эквалайзер", isOn: $enabled).onChange(of: enabled) { _ in persist() }
                Menu {
                    ForEach(presets, id: \.0) { preset in
                        Button(preset.0) { gains = preset.1; persist() }
                    }
                } label: { Label("Выбрать пресет", systemImage: "slider.vertical.3") }
                Button("Сбросить настройки") { gains = [0,0,0,0,0]; persist() }
            } footer: {
                Text("Звук обрабатывается сервером. Для треков, сохранённых на устройстве, используется оригинальная запись.")
            }
            Section("Частоты") {
                ForEach(0..<5, id: \.self) { index in
                    VStack(spacing: 5) {
                        HStack {
                            Text(frequencies[index]).font(.subheadline.weight(.medium))
                            Spacer()
                            Text(String(format: "%+.0f дБ", gains[index])).monospacedDigit().foregroundColor(.secondary)
                        }
                        Slider(value: Binding(get: { gains[index] }, set: { gains[index] = $0; persist() }), in: -12...12, step: 1)
                            .accessibilityLabel(frequencies[index])
                    }.padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Эквалайзер")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Готово") { dismiss() } } }
        .onAppear {
            let values = encodedGains.split(separator: ",").compactMap { Double($0) }
            if values.count == 5 { gains = values }
        }
    }

    private func persist() {
        encodedGains = gains.map { String(Int($0)) }.joined(separator: ",")
        NotificationCenter.default.post(name: .lostCloudEqualizerChanged, object: nil)
    }
}
