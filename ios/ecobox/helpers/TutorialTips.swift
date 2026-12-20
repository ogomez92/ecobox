import SwiftUI

/// One-time tutorial tips presented as native alerts the first time a feature
/// is used. Alerts are deliberate for accessibility: VoiceOver moves focus to
/// them automatically and reads title + message with no custom focus handling.
enum TutorialTip: String {
    case recording
    case playback
    case remoteLibrary
    case effects
    case backup
    case addContent
    case webServer
    case bookBeta
    // Apple Watch app
    case watchLibrary
    case watchPlayback
    case watchBook
    case watchPhoneFiles

    var title: String {
        switch self {
        case .recording:
            return NSLocalizedString("Grabación de audio", comment: "recording tutorial title")
        case .playback:
            return NSLocalizedString("Reproductor", comment: "playback tutorial title")
        case .remoteLibrary:
            return NSLocalizedString("Biblioteca remota", comment: "remote library tutorial title")
        case .effects:
            return NSLocalizedString("Efectos de Sonido", comment: "sound effects")
        case .backup:
            return NSLocalizedString("Copia de seguridad", comment: "icloud backup menu")
        case .addContent:
            return NSLocalizedString("Añadir Contenido", comment: "add content")
        case .webServer:
            return NSLocalizedString("Servidor Web", comment: "web server")
        case .bookBeta:
            return NSLocalizedString("Lectura de libros (beta)", comment: "book beta notice title")
        case .watchLibrary:
            return NSLocalizedString("Biblioteca remota", comment: "remote library tutorial title")
        case .watchPlayback:
            return NSLocalizedString("Reproductor", comment: "playback tutorial title")
        case .watchBook:
            return NSLocalizedString("Libro", comment: "book")
        case .watchPhoneFiles:
            return NSLocalizedString("Archivos del iPhone", comment: "watch: the phone's local library")
        }
    }

    var message: String {
        switch self {
        case .recording:
            return NSLocalizedString("La grabación empezará al cerrar este aviso. Para detenerla, toca una vez en cualquier lugar de la pantalla. Con VoiceOver, toca dos veces con dos dedos (magic tap) o toca dos veces sobre la pantalla.", comment: "recording tutorial message")
        case .playback:
            return NSLocalizedString("Tu posición se guarda automáticamente y se retoma al volver a abrir el archivo. Con VoiceOver, desliza con tres dedos a la izquierda o a la derecha para retroceder o avanzar, y hacia arriba o abajo para cambiar el intervalo de salto. El botón de marcador guarda la posición actual y el temporizador de sueño detiene la reproducción automáticamente tras el tiempo que elijas.", comment: "playback tutorial message")
        case .remoteLibrary:
            return NSLocalizedString("Estás explorando los archivos de tu servidor Ecobox. Se reproducen por streaming sin ocupar espacio en el dispositivo y tu posición de escucha se sincroniza con el servidor. Desde el menú contextual de un archivo puedes descargarlo al dispositivo, y con el botón de la esquina superior puedes desbloquear el contenido protegido.", comment: "remote library tutorial message")
        case .effects:
            return NSLocalizedString("Los efectos (ecualizador, filtro de corte bajo, reverberación y compresor) se aplican a la reproducción de archivos locales; no afectan a la radio ni a los archivos remotos. Cada sección tiene un botón de información con más detalles. Puedes cambiar los efectos durante la reproducción: el audio continúa en la misma posición.", comment: "effects tutorial message")
        case .backup:
            return NSLocalizedString("La copia guarda tus archivos de audio, posiciones de reproducción, marcadores y favoritos de forma privada en tu iCloud. Solo se suben los archivos nuevos o modificados. Para pasar tu biblioteca a otro dispositivo, crea aquí una copia y restáurala en el otro dispositivo con la misma cuenta de iCloud.", comment: "backup tutorial message")
        case .addContent:
            return NSLocalizedString("Puedes importar audio en formato MP3, M4A, M4B, WAV, AAC, FLAC, AIFF, CAF y ALAC, y libros en formato EPUB, DOCX, PDF y TXT, que Ecobox convierte y lee en voz alta. También puedes crear carpetas y emisoras de radio por Internet, enviar archivos a Ecobox desde otras apps con el menú de compartir, o copiarlos en la carpeta de Ecobox de la app Archivos.", comment: "add content tutorial message")
        case .bookBeta:
            return NSLocalizedString("La conversión de libros a voz todavía está en fase beta. Si el contenido del libro no coincide con el original, por favor informa al desarrollador, Oriol Gómez.", comment: "book beta notice message")
        case .webServer:
            return NSLocalizedString("Al iniciar el servidor web podrás subir y descargar archivos desde el navegador de cualquier dispositivo de tu red local (o mediante Tailscale), abriendo la dirección que se muestra en pantalla. Mantén la app abierta mientras lo usas.", comment: "web server tutorial message")
        case .watchLibrary:
            return NSLocalizedString("Estás explorando los archivos de tu servidor Ecobox, el mismo que usa el iPhone. Se reproducen por streaming y tu posición de escucha se sincroniza con el servidor. Con el botón de la esquina superior puedes cambiar el orden de la lista.", comment: "watchLibrary tutorial message")
        case .watchPlayback:
            return NSLocalizedString("Tu posición se guarda automáticamente. Gira la corona digital para elegir cuánto saltan los botones de retroceder y avanzar, desde 1 segundo hasta 30 minutos. Para cambiar el volumen con la corona, toca antes el control de volumen. Con VoiceOver también puedes deslizar hacia arriba o abajo sobre el intervalo de salto para cambiarlo, y sobre la posición para moverte por el audio.", comment: "watchPlayback tutorial message")
        case .watchBook:
            return NSLocalizedString("El reloj lee el libro en voz alta, frase a frase, y guarda por dónde vas. Puedes saltar de frase en frase o de capítulo en capítulo, añadir marcadores y cambiar la velocidad.", comment: "watchBook tutorial message")
        case .watchPhoneFiles:
            return NSLocalizedString("Toca un archivo para copiarlo al reloj. Cuando termine, podrás escucharlo aunque no lleves el iPhone, y tu posición se sincroniza con él. Para quitar un archivo del reloj, deslízalo hacia la izquierda.", comment: "watchPhoneFiles tutorial message")
        }
    }

    static var dismissButtonTitle: String {
        NSLocalizedString("Entendido", comment: "got it")
    }
}

/// Tracks which tips have already been shown, persisted across launches.
@MainActor
enum TutorialCenter {
    private static func key(_ tip: TutorialTip) -> String { "tutorial.seen.\(tip.rawValue)" }

    static func hasSeen(_ tip: TutorialTip) -> Bool {
        UserDefaults.standard.bool(forKey: key(tip))
    }

    /// Returns true exactly once per tip (ever) and marks it seen, so the
    /// caller can never double-present it — even from multiple onAppear calls.
    static func consume(_ tip: TutorialTip) -> Bool {
        guard !hasSeen(tip) else { return false }
        UserDefaults.standard.set(true, forKey: key(tip))
        return true
    }
}

extension View {
    /// Presents `tip` once, the first time this view appears while `condition` is true.
    func tutorialTip(_ tip: TutorialTip, when condition: Bool = true,
                     onDismiss: @escaping () -> Void = {}) -> some View {
        modifier(TutorialTipModifier(tip: tip, condition: condition, onDismiss: onDismiss))
    }
}

private struct TutorialTipModifier: ViewModifier {
    let tip: TutorialTip
    let condition: Bool
    let onDismiss: () -> Void
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .onAppear { maybePresent() }
            .onChange(of: condition) { _, _ in maybePresent() }
            .onChange(of: isPresented) { _, shown in if !shown { onDismiss() } }
            .alert(tip.title, isPresented: $isPresented) {
                Button(TutorialTip.dismissButtonTitle) {}
            } message: {
                Text(tip.message)
            }
    }

    private func maybePresent() {
        guard condition, TutorialCenter.consume(tip) else { return }
        isPresented = true
    }
}
