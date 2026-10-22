// Writes a copy of a String Catalog with a pseudo-language, en-XA, for
// testing. Each string becomes an accented, longer and bracketed version of
// its English text, such as "[Éxpörţ Ðöçüméñţ ···]". Text that shows as plain
// English while the app runs in the pseudo-language is not localised, and
// the extra length shows where text is cut off. Format specifiers such as
// %@ and %1$lld and App Intents parameters such as ${file} stay as they are.
//
// build-app.sh runs it for debug builds:
// swift Scripts/pseudo-localize.swift <catalog> <output catalog>
import Foundation

let language = "en-XA"
let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    print("Usage: pseudo-localize <catalog> <output catalog>")
    exit(2)
}

let accents: [Character: Character] = [
    "a": "á", "b": "ƀ", "c": "ç", "d": "ð", "e": "é", "f": "ƒ", "g": "ĝ", "h": "ĥ", "i": "í", "j": "ĵ", "k": "ķ",
    "l": "ļ", "m": "ɱ", "n": "ñ", "o": "ö", "p": "þ", "q": "ǫ", "r": "ŕ", "s": "š", "t": "ţ", "u": "ü", "v": "ṽ",
    "w": "ŵ", "x": "ẋ", "y": "ý", "z": "ž", "A": "Á", "B": "Ɓ", "C": "Ç", "D": "Ð", "E": "É", "F": "Ƒ", "G": "Ĝ",
    "H": "Ĥ", "I": "Í", "J": "Ĵ", "K": "Ķ", "L": "Ļ", "M": "Ṁ", "N": "Ñ", "O": "Ö", "P": "Þ", "Q": "Ǫ", "R": "Ŕ",
    "S": "Š", "T": "Ţ", "U": "Ü", "V": "Ṽ", "W": "Ŵ", "X": "Ẋ", "Y": "Ý", "Z": "Ž",
]
// A format specifier, a plural or substitution token, or an App Intents parameter.
let token = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGcCsSpaA%]|%#@\w+@|\$\{\w+\}"#)

func pseudo(_ text: String) -> String {
    guard !text.isEmpty else { return text }
    let whole = NSRange(text.startIndex..., in: text)
    var result = "", letters = 0
    var position = text.startIndex
    func accent(_ part: Substring) {
        for character in part {
            if character.isLetter { letters += 1 }
            result.append(accents[character] ?? character)
        }
    }
    for match in token.matches(in: text, range: whole) {
        let range = Range(match.range, in: text)!
        accent(text[position..<range.lowerBound])
        result += text[range]
        position = range.upperBound
    }
    accent(text[position...])
    // Translations are often a third longer than English.
    return "[" + result + " " + String(repeating: "·", count: max(2, letters / 3)) + "]"
}

/// Replaces each string value in a localization, with its plural and
/// device variations and its substitutions.
func pseudoValues(_ value: Any) -> Any {
    if var object = value as? [String: Any] {
        for (key, child) in object {
            if key == "value", let text = child as? String { object[key] = pseudo(text) }
            else if key == "state" { object[key] = "translated" }
            else { object[key] = pseudoValues(child) }
        }
        return object
    }
    if let array = value as? [Any] { return array.map(pseudoValues) }
    return value
}

let data = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
var catalog = try JSONSerialization.jsonObject(with: data) as! [String: Any]
var strings = catalog["strings"] as! [String: [String: Any]]
for (key, var entry) in strings {
    // Text that is not translated, such as "100%", stays the same, so the
    // app finds it in the table.
    let translates = entry["shouldTranslate"] as? Bool != false
    var localizations = entry["localizations"] as? [String: Any] ?? [:]
    localizations[language] = translates ? localizations["en"].map(pseudoValues) ?? ["stringUnit": ["state": "translated", "value": pseudo(key)]]
        : localizations["en"] ?? ["stringUnit": ["state": "translated", "value": key]]
    entry.removeValue(forKey: "shouldTranslate")
    entry["localizations"] = localizations
    strings[key] = entry
}
catalog["strings"] = strings
let output = try JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys])
try output.write(to: URL(fileURLWithPath: arguments[2]))
