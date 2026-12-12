import Foundation

// Canonical status messages stay in Russian; resolve them at display time.
func L(_ text: String) -> String {
    guard UserDefaults.standard.string(forKey: "interfaceLanguage") == "en" else { return text }
    if let value = englishStrings[text] { return value }
    for (ru, en) in [("Видеозахват подключен • ", "Video capture connected • "), ("Сохранено: ", "Saved: ")] {
        if text.hasPrefix(ru) { return en + text.dropFirst(ru.count) }
    }
    if text.hasPrefix("Ошибка записи: ") { return text.replacingOccurrences(of: "Ошибка записи: ", with: "Recording error: ").replacingOccurrences(of: ". Проверьте файл в выбранной папке.", with: ". Check the file in the selected folder.") }
    return text
}
let englishStrings: [String: String] = [
    "Выберите устройство видеозахвата": "Select a video capture device",
    "Устройство отключено. Подключите его и нажмите «Просмотр».": "Device disconnected. Connect it and click “Preview”.",
    "Ошибка видеозахвата": "Video capture error",
    "Ожидаю разрешения macOS. Нажмите «Разрешить» в запросе доступа к камере.": "Waiting for macOS permission. Click “Allow” in the camera access prompt.",
    "Подключаю видеозахват…": "Connecting video capture…",
    "Разрешите доступ к камере: Системные настройки → Конфиденциальность и безопасность → Камера.": "Allow camera access: System Settings → Privacy & Security → Camera.",
    "Устройство не найдено": "Device not found",
    "Не удалось подключить видеовход": "Could not connect the video input",
    "Запись с этого устройства недоступна": "Recording is unavailable for this device",
    "Не удалось запустить видеозахват": "Could not start video capture",
    "Выбрать папку": "Choose folder",
    "Сохраняю запись…": "Saving recording…",
    "Начинаю запись…": "Starting recording…",
    "Идет запись видео без звука": "Recording video without audio",
    "Завершить запись и закрыть приложение?": "Finish recording and quit?",
    "Остаться": "Stay",
    "Завершить и закрыть": "Finish and quit",
    "Сервис телеметрии недоступен": "Telemetry service unavailable",
    "Не удалось загрузить телеметрию": "Could not load telemetry",
    "Телеметрия DJI Pilot 2": "DJI Pilot 2 telemetry",
    "Перезагрузить дашборд": "Reload dashboard",
    "Обновить телеметрию": "Refresh telemetry",
    "Проверьте локальный сервис на Mac и повторите подключение.": "Check the local service on your Mac and try again.",
    "Повторить подключение": "Retry connection",
    "Заполнить экран": "Fill screen",
    "Видео на весь экран с сохранением пропорций; края могут обрезаться": "Fill the screen without stretching; edges may be cropped",
    "Телеметрия": "Telemetry",
    "На весь экран": "Full screen",
    "На весь экран: Control-Command-F или двойной щелчок по видео": "Full screen: Control-Command-F or double-click the video",
    "Видео с пульта Mavic": "Mavic controller video",
    "Выберите USB-видеозахват и нажмите «Просмотр»": "Select USB video capture and click “Preview”",
    "Показать весь кадр": "Show entire frame",
    "Скрыть телеметрию": "Hide telemetry",
    "Выйти из полного экрана · Esc": "Exit full screen · Esc",
    "Источник": "Source",
    "Видеозахват не найден": "No capture device found",
    "Обновить": "Refresh",
    "Отключить": "Disconnect",
    "Просмотр": "Preview",
    "Просмотр остановлен": "Preview stopped",
    "Остановить запись": "Stop recording",
    "Начать запись": "Start recording",
    "Папка записи…": "Recording folder…",
    "Показать записи": "Show recordings",
    "HDMI • MOV • Без звука. Телеметрия DJI Pilot 2 поступает по локальной сети.": "HDMI • MOV • No audio. DJI Pilot 2 telemetry over the local network."
]
