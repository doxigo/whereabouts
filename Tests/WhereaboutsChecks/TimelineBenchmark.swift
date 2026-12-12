import Foundation
@testable import WhereaboutsCore

func timelineBenchmark() throws {
    let fm = FileManager.default
    let path = fm.temporaryDirectory.appending(path: "Whereabouts-benchmark-\(UUID().uuidString)")
    try fm.createDirectory(at: path, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: path) }
    let file = path.appending(path: "previous.json")
    let store = TimelineStore(directory: path)
    let count = 60
    let events = (0..<(Store.maxTimeline + count)).map { i in
        let location = TimelineLocation(place: "Test", ip: "192.0.2.1", asn: 64500, isp: "Example",
                                        source: "fixture", message: "Match")
        return ProtectionEvent(category: "Location check", detail: "Synthetic location check \(i)", location: location)
    }
    func saveJSON(_ items: [ProtectionEvent]) throws {
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(items).write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func elapsed(_ action: () throws -> Void) throws -> Double {
        let start = DispatchTime.now()
        try action()
        return Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
    }
    var json: [Double] = [], sqlite: [Double] = []
    for index in 0...count {
        let items = Array(events[index..<(index + Store.maxTimeline)].reversed())
        if index.isMultiple(of: 2) {
            json.append(try elapsed { try saveJSON(items) })
            sqlite.append(try elapsed { try store.save(items) })
        } else {
            sqlite.append(try elapsed { try store.save(items) })
            json.append(try elapsed { try saveJSON(items) })
        }
        if index == count {
            guard try store.load() == items, try JSONDecoder().decode([ProtectionEvent].self, from: Data(contentsOf: file)) == items
            else { throw CocoaError(.fileReadCorruptFile) }
        }
    }
    func median(_ samples: [Double]) -> Double { samples.dropFirst().sorted()[count / 2] }
    print(String(format: "Timeline: %d updates of %d entries, median wall ms per save, previous JSON %.3f, SQLite %.3f",
                 count, Store.maxTimeline, median(json), median(sqlite)))
}
