import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showTranscriptIfAvailable") private var showTranscriptIfAvailable: Bool = true
    @AppStorage("announceTranscriptSpeech") private var announceTranscriptSpeech = false
    @AppStorage("effectsEnabled") private var effectsEnabled = false
    @AppStorage("createBookmarkOnPause") private var createBookmarkOnPause = false
    @AppStorage("seekBackOnPause") private var seekBackOnPause: Double = 0
    @AppStorage("radioPauseResumeWithoutRefetch") private var radioPauseResumeWithoutRefetch = false
    @AppStorage("remoteSeekInterval") private var remoteSeekInterval: Double = 30
    @AppStorage(BookConversionCoordinator.autoConvertBooksKey) private var autoConvertBooks = false
    @AppStorage(BookReaderViewModel.seekBackOnPauseKey) private var bookSeekBackOnPause = BookReaderViewModel.PauseRewind.off.rawValue

    // Remote seek options matching FilePlaybackView.seekOptions
    // Special value -1 means "file/chapter" mode
    private var remoteSeekOptions: [(label: String, seconds: Double)] {
        [
            ("5 s", 5),
            ("30 s", 30),
            ("1 min", 60),
            ("5 min", 300),
            ("10 min", 600),
            ("30 min", 1800),
            (NSLocalizedString("Archivo/Capítulo", comment: "file/chapter seek option"), -1)
        ]
    }

    /// Offered rewind-on-pause amounts, in seconds. 0 is "off" — the default, since a
    /// pause that silently moves the position would surprise anyone who didn't ask for it.
    private var seekBackOptions: [(label: String, seconds: Double)] {
        [
            (NSLocalizedString("Desactivado", comment: "off"), 0),
            ("1 s", 1),
            ("3 s", 3),
            ("5 s", 5),
            ("10 s", 10),
            ("30 s", 30),
            ("1 min", 60)
        ]
    }

    /// The book reader's rewind-on-pause steps. Books have no seconds — position is a
    /// sentence index — so the units are a sentence or a paragraph.
    private var bookSeekBackOptions: [(label: String, value: BookReaderViewModel.PauseRewind)] {
        [
            (NSLocalizedString("Desactivado", comment: "off"), .off),
            (NSLocalizedString("1 frase", comment: "book rewind on pause: one sentence"), .sentence),
            (NSLocalizedString("1 párrafo", comment: "book rewind on pause: one paragraph"), .paragraph)
        ]
    }

    var body: some View {
        Form {
            Section(header: Text(NSLocalizedString("Transcripción", comment: "transcription section header"))) {
                Toggle(NSLocalizedString("Mostrar transcripción si está disponible", comment: "show transcript toggle"), isOn: $showTranscriptIfAvailable)
                Toggle(NSLocalizedString("Anunciar transcripción con voz", comment: "announce transcript with speech toggle"), isOn: $announceTranscriptSpeech)
                Text(NSLocalizedString("La transcripción siempre se envía a la pantalla braille. Activa esta opción para que VoiceOver también la lea en voz alta.", comment: "transcript speech info note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(header: Text(NSLocalizedString("Control remoto", comment: "remote control section header"))) {
                Picker(NSLocalizedString("Salto con botones remotos", comment: "remote seek picker"), selection: $remoteSeekInterval) {
                    ForEach(remoteSeekOptions, id: \.seconds) { opt in
                        Text(opt.label).tag(opt.seconds)
                    }
                }
                Text(NSLocalizedString("Intervalo de salto cuando usas los botones de avance/retroceso del control remoto, auriculares o pantalla de bloqueo. 'Archivo/Capítulo' salta al siguiente o anterior archivo o capítulo.", comment: "remote seek info note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(header: Text(NSLocalizedString("Audio", comment: "audio section header"))) {
                Toggle(NSLocalizedString("Crear marcador al pausar", comment: "create bookmark on pause toggle"), isOn: $createBookmarkOnPause)
                Picker(NSLocalizedString("Retroceder al pausar", comment: "seek back on pause picker"), selection: $seekBackOnPause) {
                    ForEach(seekBackOptions, id: \.seconds) { opt in
                        Text(opt.label).tag(opt.seconds)
                    }
                }
                Text(NSLocalizedString("Al pausar, la reproducción retrocede este tiempo para que al reanudar escuches un poco de contexto.", comment: "seek back on pause info note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle(NSLocalizedString("Usar Efectos de Sonido", comment: "use audio effects toggle"), isOn: $effectsEnabled)
                Text(NSLocalizedString("El volumen y la velocidad no se consideran efectos de sonido. Efectos como el compresor y el ecualizador se pueden configurar durante la reproducción.", comment: "effects info note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(header: Text(NSLocalizedString("Libros", comment: "books section header"))) {
                Toggle(NSLocalizedString("Convertir libros automáticamente", comment: "auto-convert books toggle"), isOn: $autoConvertBooks)
                Text(NSLocalizedString("Si está activado, los archivos EPUB, DOCX y TXT se convierten en libros en cuanto aparecen en la biblioteca y el archivo original se elimina. Si está desactivado, toca un libro para convertirlo cuando quieras.", comment: "auto-convert books info note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker(NSLocalizedString("Retroceder al pausar un libro", comment: "book seek back on pause picker"), selection: $bookSeekBackOnPause) {
                    ForEach(bookSeekBackOptions, id: \.value) { opt in
                        Text(opt.label).tag(opt.value.rawValue)
                    }
                }
                Text(NSLocalizedString("Al pausar un libro, la lectura retrocede una frase o al principio del párrafo para que al reanudar escuches un poco de contexto.", comment: "book seek back on pause info note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(header: Text(NSLocalizedString("Reproducción de Radio por Internet", comment: "internet radio section header"))) {
                Toggle(NSLocalizedString("Guardar la Posición al reanudar", comment: "save position on resume toggle"), isOn: $radioPauseResumeWithoutRefetch)
                Text(NSLocalizedString("Guardar la posición en radio por Internet aumentará la demora de reproducción; para archivos estáticos alojados online puede ser preferible mantenerlo activado.", comment: "save position on resume info note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .navigationTitle(NSLocalizedString("Configuración", comment: "settings title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(NSLocalizedString("Cerrar", comment: "close")) { dismiss() }
            }
        }
    }
}
