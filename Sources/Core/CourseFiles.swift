import Foundation

/// What a course folder tells about its course: the TAU course codes (like 0366110001) in its file names,
/// for linking Moodle courses.
struct CourseFiles: Sendable, Equatable {
    var codes: Set<String> = []

    private static let skip: Set<String> = ["_to_delete", "build", "node_modules"]

    static func scan(_ root: URL, maxFiles: Int = 20_000) -> CourseFiles {
        var out = CourseFiles()
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return out }
        for (seen, item) in en.enumerated() {
            guard seen < maxFiles, let url = item as? URL else { break }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir && (en.level >= 4 || skip.contains(url.lastPathComponent.lowercased())) { en.skipDescendants(); continue }
            for r in url.deletingPathExtension().lastPathComponent.matches(of: #/\d{8,}/#) { out.codes.insert(String(r.output)) }
        }
        return out
    }
}

extension AppData {
    /// Links unmapped Moodle courses to tracker courses: by a course code found in the course's files,
    /// or by name (all the tracker name's words appear in Moodle's course name). Only unambiguous matches.
    mutating func autoLinkCourses(files: [UUID: CourseFiles]) {
        let digits = { (s: String) in s.filter(\.isNumber) }
        let words = AppData.nameWords
        // Not the courses you said aren't yours: another group's copy would grab your course by name.
        let keys = Set(moodleCourseKeys).subtracting(courses.compactMap(\.moodleKey))
        for key in keys.sorted() {
            let free = courses.indices.filter { courses[$0].moodleKey == nil }
            let byCode = free.filter { i in
                let d = digits(key)
                return d.count >= 8 && (files[courses[i].id]?.codes.contains { $0.hasPrefix(d) || d.hasPrefix($0) } ?? false)
            }
            // Moodle's course label ("0321213001 - שיטות בפיזיקה עיונית 1") already carries the name.
            let full = moodleCourseNames[key] ?? key
            let byName = free.filter { i in
                let w = words(courses[i].name)
                return !w.isEmpty && w.isSubset(of: words(full))
            }
            if let i = (byCode.count == 1 ? byCode : byName.count == 1 ? byName : []).first { courses[i].moodleKey = key }
        }
    }
}
