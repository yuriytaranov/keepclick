import Foundation
import ScreenCaptureKit

public enum CaptureError: LocalizedError, Equatable, Sendable {
    case permissionDenied(permission: String)
    case insufficientDiskSpace(availableMB: Int, requiredMB: Int)
    case storageDirectoryUnavailable(path: String)
    case invalidStateTransition(from: String, to: String)
    case busyTransitioning
    case audioDeviceUnavailable(reason: String)
    case systemAudioTapFailed(status: Int32, detail: String)
    case displayNotFound
    case screenshotCancelled
    case screenshotEncodingFailed
    case writerInitializationFailed(reason: String)
    case finalizationFailed(reason: String)
    case streamFailed(reason: String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied(let permission):
            return "Отсутствует разрешение macOS: \(permission). Проверьте Системные настройки → Конфиденциальность и безопасность."
        case .insufficientDiskSpace(let availableMB, let requiredMB):
            return "Недостаточно свободного места на диске (\(availableMB) МБ доступно, требуется минимум \(requiredMB) МБ)."
        case .storageDirectoryUnavailable(let path):
            return "Папка сохранения недоступна: \(path)."
        case .invalidStateTransition(let from, let to):
            return "Недопустимый переход состояния записи: \(from) → \(to)."
        case .busyTransitioning:
            return "Подождите завершения предыдущей операции запуска или остановки."
        case .audioDeviceUnavailable(let reason):
            return "Аудиоустройство недоступно: \(reason)."
        case .systemAudioTapFailed(let status, let detail):
            return "Не удалось запустить захват системного звука (код \(status)): \(detail)."
        case .displayNotFound:
            return "Не удалось определить активный монитор для захвата."
        case .screenshotCancelled:
            return "Выбор области скриншота отменён."
        case .screenshotEncodingFailed:
            return "Не удалось сохранить изображение скриншота."
        case .writerInitializationFailed(let reason):
            return "Ошибка инициализации записи файла: \(reason)."
        case .finalizationFailed(let reason):
            return "Ошибка финализации файла записи: \(reason)."
        case .streamFailed(let reason):
            return "Поток захвата прерван: \(reason)."
        }
    }

    public static func mapScreenCaptureError(_ error: Error) -> CaptureError {
        if let captureError = error as? CaptureError {
            return captureError
        }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.userDeclined.rawValue {
            return .permissionDenied(permission: PermissionKind.screenRecording.rawValue)
        }
        return .streamFailed(reason: error.localizedDescription)
    }
}
