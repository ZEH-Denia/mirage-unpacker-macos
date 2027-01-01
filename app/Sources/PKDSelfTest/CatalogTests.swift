import Foundation
import PKDKit

func runCatalogTests() throws {
    enum Failure: Error { case check(String) }
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let a = dir.appendingPathComponent("A"), b = dir.appendingPathComponent("B")
    let external = dir.appendingPathComponent("External")
    let sources = dir.appendingPathComponent("sources.json")
    defer { try? fm.removeItem(at: dir) }
    var checked = 0
    func require(_ condition: Bool, _ name: String) throws {
        guard condition else { throw Failure.check(name) }
        checked += 1
    }
    try LibraryCatalog.save([a,b,external,a], to: sources)
    let folders = try LibraryCatalog.load(from: sources)
    try require(folders.map(\.path) == [a,b,external].map(\.path), "ordered unique roots")
    let shared = Data("same bytes".utf8)
    for folder in [a,b] {
        let source = folder.appendingPathComponent("426")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try shared.write(to: source.appendingPathComponent("scene.pkg"))
        try Data(#"{"title":"同名","type":"scene"}"#.utf8).write(to: source.appendingPathComponent("project.json"))
    }
    try Data("other data".utf8).write(to: a.appendingPathComponent("local.pkg"))
    let sections = LibraryCatalog.scan(roots: folders)
    try require(sections.count == 3 && sections[2].issue != nil, "offline retained")
    let items = sections.flatMap(\.items)
    try require(items.count == 3 && Set(items.map(\.id)).count == 3,"isolated IDs")
    try require(items.filter { $0.workshopID == "426" }.count == 2, "searchable IDs")
    try require(items.contains { $0.id.hasPrefix("archive-") }, "flat archive")
    let result = try LibraryCatalog.duplicates(in: items)
    try require(result.groups.count == 1 && result.ids.count == 2 && result.unreadable == 0, "strong content match")
    try require(!result.ids.contains(where: { $0.hasPrefix("archive-") }), "equal-size different content")
    try fm.createDirectory(at: external, withIntermediateDirectories: true)
    try require(LibraryCatalog.scan(roots: folders).allSatisfy { $0.issue == nil }, "reconnect")
    try LibraryCatalog.save([b], to: sources)
    try require(try LibraryCatalog.load(from: sources).count == 1, "removed reference")
    try require(try Data(contentsOf: a.appendingPathComponent("426/scene.pkg")) == shared, "read-only sources")
    let alias = dir.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: b)
    try require(LibraryCatalog.scan(roots: [b,alias]).flatMap(\.items).count == 1, "alias suppressed")
    print("✅ 多素材库与文件去重通过（\(checked) 项断言）")
}
