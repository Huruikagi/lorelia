import Foundation

// Process only new SSE text, retaining at most one unfinished page. Counting
// does not accept the world: the final response still goes through parseWorld.
struct PageCounter {
    private(set) var count = 0
    // Count real data within the current page in small steps so long
    // biographies also advance the system indicator before a page closes.
    func units(for detail: Detail) -> Int64 {
        detail.progressUnits(pages: count, partialBytes: page.count)
    }

    private var depth = 0
    private var inString = false
    private var escaped = false
    private var token = Data()
    private var pagesKey = false
    private var expectingArray = false
    private var inPages = false
    private var page = Data()
    private var collecting = false
    private var done = false

    mutating func append(_ delta: String) {
        for byte in delta.utf8 {
            if done { return }
            if collecting { page.append(byte) }
            if inString {
                if depth == 1 { token.append(byte) }
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 {
                    inString = false
                    if depth == 1 {
                        pagesKey = (try? JSONDecoder().decode(String.self, from: token)) == "pages"
                        token.removeAll(keepingCapacity: true)
                    }
                }
                continue
            }
            switch byte {
            case 34: // "
                inString = true
                if depth == 1 { token = Data([byte]) }
            case 58: // :
                if depth == 1 { expectingArray = pagesKey }
            case 44: // ,
                if depth == 1 { pagesKey = false; expectingArray = false }
            case 91: // [
                if depth == 1 && expectingArray { inPages = true }
                depth += 1
            case 123: // {
                if depth == 2 && inPages {
                    collecting = true
                    page = Data([byte])
                }
                depth += 1
            case 125: // }
                if depth == 3 && collecting {
                    if let value = try? JSONSerialization.jsonObject(with: page) as? [String: Any],
                       value["title"] is String, value["sections"] is [[String: Any]] {
                        count += 1
                    }
                    collecting = false
                    page.removeAll()
                }
                depth -= 1
                if depth == 0 { done = true }
            case 93: // ]
                if depth == 2 && inPages { inPages = false }
                depth -= 1
            default: break
            }
        }
    }
}
