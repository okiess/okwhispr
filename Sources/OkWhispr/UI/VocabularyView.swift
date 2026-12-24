import SwiftUI
import OkWhisprCore

/// The Settings tab for replacements after the transcription.
struct VocabularyView: View {
    @ObservedObject private var settings = SettingsStore.shared

    var body: some View {
        Form {
            Section {
                ForEach($settings.vocabulary) { $entry in
                    HStack {
                        TextField(L.vocabularyHeard, text: $entry.heard, prompt: Text(L.vocabularyHeard))
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField(L.vocabularyWritten, text: $entry.written, prompt: Text(L.vocabularyWritten))
                        Button(role: .destructive) {
                            settings.vocabulary.removeAll { $0.id == entry.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .help(L.settingsDelete)
                        .accessibilityLabel(L.settingsDelete)
                    }
                    .labelsHidden()
                }
                Button(L.vocabularyAdd, systemImage: "plus") {
                    settings.vocabulary.append(.init(heard: "", written: ""))
                }
            } footer: {
                Text(L.vocabularyHelp)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}
