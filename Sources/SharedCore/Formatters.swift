import Foundation

public enum RUFormat {
    /// `ByteCountFormatter` is not thread-safe, so it never leaves this lock.
    private final class SystemByteFormatter: @unchecked Sendable {
        private let lock = NSLock()
        private let formatter: ByteCountFormatter = {
            let f = ByteCountFormatter()
            f.countStyle = .file
            f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
            f.includesUnit = true
            f.isAdaptive = true
            return f
        }()

        func string(_ bytes: Int64) -> String {
            lock.lock()
            defer { lock.unlock() }
            return formatter.string(fromByteCount: bytes)
        }
    }

    private static let byteFormatter = SystemByteFormatter()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let formatterLock = NSLock()

    public static func plural(_ count: Int, one: String, few: String, many: String) -> String {
        let absVal = abs(count)
        let mod100 = absVal % 100
        let mod10 = absVal % 10
        if mod100 >= 11 && mod100 <= 14 {
            return "\(count) \(many)"
        }
        switch mod10 {
        case 1: return "\(count) \(one)"
        case 2, 3, 4: return "\(count) \(few)"
        default: return "\(count) \(many)"
        }
    }

    public static func days(_ n: Int) -> String {
        plural(n, one: "день", few: "дня", many: "дней")
    }

    public static func launches(_ n: Int) -> String {
        plural(n, one: "запуск", few: "запуска", many: "запусков")
    }

    public static func files(_ n: Int) -> String {
        plural(n, one: "файл", few: "файла", many: "файлов")
    }

    public static func items(_ n: Int) -> String {
        plural(n, one: "объект", few: "объекта", many: "объектов")
    }

    /// Natural Russian age tag — never outputs awkward "На диске 0 дней".
    public static func ageTag(_ days: Int) -> String {
        if days <= 0 { return "Сегодня" }
        if days == 1 { return "Вчера" }
        return "На диске \(RUFormat.days(days))"
    }

    public static func bytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 Б" }
        let b = Double(bytes)
        if b < 1000 {
            return "\(bytes) Б"
        } else if b < 1_000_000 {
            return String(format: "%.0f КБ", b / 1_000.0)
        } else if b < 1_000_000_000 {
            let mb = b / 1_000_000.0
            return mb >= 100 ? String(format: "%.0f МБ", mb) : String(format: "%.1f МБ", mb)
        } else {
            let gb = b / 1_000_000_000.0
            return gb >= 10 ? String(format: "%.1f ГБ", gb) : String(format: "%.2f ГБ", gb)
        }
    }

    public static func systemBytes(_ bytes: Int64) -> String {
        byteFormatter.string(max(0, bytes))
    }

    public static func durationMinutes(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        let h = clamped / 60
        let m = clamped % 60
        if h > 0 && m > 0 {
            return "\(h) ч \(m) мин"
        } else if h > 0 {
            return "\(h) ч"
        } else {
            return "\(m) мин"
        }
    }

    public static func relativeDate(_ date: Date?) -> String {
        guard let date else { return "неизвестно" }
        let daysAgo = max(0, Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0)
        if daysAgo == 0 { return "сегодня" }
        if daysAgo == 1 { return "вчера" }
        return "\(days(daysAgo)) назад"
    }

    public static func relativeTimestamp(_ date: Date?) -> String {
        guard let date else { return "никогда" }
        let secs = max(0, Int(Date().timeIntervalSince(date)))
        if secs < 60 { return "только что" }
        if secs < 3600 { return "\(secs / 60) мин назад" }
        if secs < 86_400 {
            formatterLock.lock()
            let t = timeFormatter.string(from: date)
            formatterLock.unlock()
            return "сегодня в \(t)"
        }
        let daysAgo = secs / 86_400
        if daysAgo == 1 { return "вчера" }
        if daysAgo < 7 { return "\(days(daysAgo)) назад" }
        return shortDate(date)
    }

    public static func shortDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return shortDateFormatter.string(from: date)
    }
}
