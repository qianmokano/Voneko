import Foundation

/// Segment estimate matching how modems split SMS: GSM-7 160/153, UCS-2 70/67.
public enum SMSLength {
    private static let gsm7 = Set("@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà")
    private static let gsm7Extended = Set("^{}\\[~]|€")

    public static func segments(_ text: String) -> (count: Int, units: Int, unicode: Bool) {
        let unicode = text.contains { !gsm7.contains($0) && !gsm7Extended.contains($0) }
        if unicode {
            let units = text.utf16.count
            return (units <= 70 ? 1 : Int((Double(units) / 67).rounded(.up)), units, true)
        }
        let units = text.reduce(0) { $0 + (gsm7Extended.contains($1) ? 2 : 1) }
        return (units <= 160 ? 1 : Int((Double(units) / 153).rounded(.up)), units, false)
    }

    public static func describe(_ text: String) -> String {
        let value = segments(text)
        return String(localized: "\(value.units) 字符 · \(value.count) 条") + (value.unicode ? " · Unicode" : "")
    }
}
