import Foundation

enum DatabasePropertyType: String, Codable, CaseIterable, Identifiable, Sendable {
    case title
    case text
    case number
    case select
    case multiSelect
    case date
    case checkbox
    case url
    case fileType
    case createdTime
    case lastEditedTime
    case formula

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return "Title"
        case .text: return "Text"
        case .number: return "Number"
        case .select: return "Select"
        case .multiSelect: return "Multi-select"
        case .date: return "Date"
        case .checkbox: return "Checkbox"
        case .url: return "URL"
        case .fileType: return "File type"
        case .createdTime: return "Created time"
        case .lastEditedTime: return "Last edited"
        case .formula: return "Formula"
        }
    }

    var icon: String {
        switch self {
        case .title: return "textformat"
        case .text: return "text.alignleft"
        case .number: return "number"
        case .select: return "tag"
        case .multiSelect: return "tag.fill"
        case .date: return "calendar"
        case .checkbox: return "checkmark.square"
        case .url: return "link"
        case .fileType: return "doc"
        case .createdTime: return "clock"
        case .lastEditedTime: return "clock.arrow.circlepath"
        case .formula: return "function"
        }
    }

    var isComputed: Bool {
        switch self {
        case .title, .fileType, .createdTime, .lastEditedTime, .formula:
            return true
        default:
            return false
        }
    }

    var supportsOptions: Bool {
        self == .select || self == .multiSelect
    }

    /// Property types that can be chosen when creating a new property.
    static var creatable: [DatabasePropertyType] {
        allCases.filter { $0 != .title && $0 != .createdTime && $0 != .lastEditedTime }
    }
}

struct DatabaseProperty: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var type: DatabasePropertyType
    var options: [String]
    var formula: String

    init(
        id: String = UUID().uuidString,
        name: String,
        type: DatabasePropertyType,
        options: [String] = [],
        formula: String = ""
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.options = options
        self.formula = formula
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, type, options, formula
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Property"
        type = try container.decodeIfPresent(DatabasePropertyType.self, forKey: .type) ?? .text
        options = try container.decodeIfPresent([String].self, forKey: .options) ?? []
        formula = try container.decodeIfPresent(String.self, forKey: .formula) ?? ""
    }
}

enum DatabaseLayout: String, CaseIterable, Identifiable, Sendable {
    case table
    case board
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .table: return "Table"
        case .board: return "Board"
        case .list: return "List"
        }
    }

    var icon: String {
        switch self {
        case .table: return "tablecells"
        case .board: return "rectangle.3.group"
        case .list: return "list.bullet"
        }
    }
}

extension DatabaseLayout: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        // Older configs may contain gallery views. Treat them as list views
        // now that the gallery layout has been removed.
        if raw == "gallery" {
            self = .list
            return
        }
        guard let value = DatabaseLayout(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown database layout: \(raw)"
            )
        }
        self = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum DatabaseRowSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case notes
    case assets
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notes: return "Notes"
        case .assets: return "Assets"
        case .all: return "All files"
        }
    }
}

enum DatabaseFilterOperator: String, Codable, CaseIterable, Identifiable, Sendable {
    case contains
    case doesNotContain
    case isExactly
    case isNot
    case isEmpty
    case isNotEmpty
    case greaterThan
    case lessThan
    case isChecked
    case isNotChecked

    var id: String { rawValue }

    var title: String {
        switch self {
        case .contains: return "contains"
        case .doesNotContain: return "does not contain"
        case .isExactly: return "is"
        case .isNot: return "is not"
        case .isEmpty: return "is empty"
        case .isNotEmpty: return "is not empty"
        case .greaterThan: return "is greater than"
        case .lessThan: return "is less than"
        case .isChecked: return "is checked"
        case .isNotChecked: return "is not checked"
        }
    }

    var needsValue: Bool {
        switch self {
        case .isEmpty, .isNotEmpty, .isChecked, .isNotChecked:
            return false
        default:
            return true
        }
    }
}

struct DatabaseFilter: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var propertyID: String
    var op: DatabaseFilterOperator
    var value: String

    init(
        id: String = UUID().uuidString,
        propertyID: String,
        op: DatabaseFilterOperator = .contains,
        value: String = ""
    ) {
        self.id = id
        self.propertyID = propertyID
        self.op = op
        self.value = value
    }

    private enum CodingKeys: String, CodingKey {
        case id, propertyID, op, value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        propertyID = try container.decodeIfPresent(String.self, forKey: .propertyID) ?? ""
        op = try container.decodeIfPresent(DatabaseFilterOperator.self, forKey: .op) ?? .contains
        value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
    }
}

struct DatabaseSort: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var propertyID: String
    var ascending: Bool

    init(
        id: String = UUID().uuidString,
        propertyID: String,
        ascending: Bool = true
    ) {
        self.id = id
        self.propertyID = propertyID
        self.ascending = ascending
    }

    private enum CodingKeys: String, CodingKey {
        case id, propertyID, ascending
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        propertyID = try container.decodeIfPresent(String.self, forKey: .propertyID) ?? ""
        ascending = try container.decodeIfPresent(Bool.self, forKey: .ascending) ?? true
    }
}

struct DatabaseView: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var layout: DatabaseLayout
    var visiblePropertyIDs: [String]
    var groupPropertyID: String?
    var filters: [DatabaseFilter]
    var sorts: [DatabaseSort]
    var fixedHeight: Bool

    /// Legacy single-sort accessors kept for configs written by older builds.
    var sortPropertyID: String? {
        get { sorts.first?.propertyID }
        set {
            if let newValue {
                if sorts.isEmpty {
                    sorts = [DatabaseSort(propertyID: newValue)]
                } else {
                    sorts[0].propertyID = newValue
                }
            } else {
                sorts.removeAll()
            }
        }
    }

    var sortAscending: Bool {
        get { sorts.first?.ascending ?? true }
        set {
            guard !sorts.isEmpty else { return }
            sorts[0].ascending = newValue
        }
    }

    init(
        id: String,
        name: String,
        layout: DatabaseLayout,
        visiblePropertyIDs: [String],
        sortPropertyID: String? = nil,
        sortAscending: Bool = true,
        groupPropertyID: String? = nil,
        filters: [DatabaseFilter] = [],
        sorts: [DatabaseSort] = [],
        fixedHeight: Bool = false
    ) {
        self.id = id
        self.name = name
        self.layout = layout
        self.visiblePropertyIDs = visiblePropertyIDs
        self.groupPropertyID = groupPropertyID
        self.filters = filters
        self.fixedHeight = fixedHeight
        if sorts.isEmpty, let sortPropertyID {
            self.sorts = [
                DatabaseSort(propertyID: sortPropertyID, ascending: sortAscending)
            ]
        } else {
            self.sorts = sorts
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, layout, visiblePropertyIDs, sortPropertyID, sortAscending
        case groupPropertyID, filters, sorts, fixedHeight
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "View"
        layout = try container.decodeIfPresent(DatabaseLayout.self, forKey: .layout) ?? .table
        visiblePropertyIDs = try container.decodeIfPresent([String].self, forKey: .visiblePropertyIDs) ?? []
        groupPropertyID = try container.decodeIfPresent(String.self, forKey: .groupPropertyID)
        filters = try container.decodeIfPresent([DatabaseFilter].self, forKey: .filters) ?? []
        fixedHeight = try container.decodeIfPresent(Bool.self, forKey: .fixedHeight) ?? false
        if let decodedSorts = try container.decodeIfPresent([DatabaseSort].self, forKey: .sorts),
           !decodedSorts.isEmpty {
            sorts = decodedSorts
        } else if let legacyPropertyID = try container.decodeIfPresent(String.self, forKey: .sortPropertyID),
                  !legacyPropertyID.isEmpty {
            let ascending = try container.decodeIfPresent(Bool.self, forKey: .sortAscending) ?? true
            sorts = [DatabaseSort(propertyID: legacyPropertyID, ascending: ascending)]
        } else {
            sorts = []
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(layout, forKey: .layout)
        try container.encode(visiblePropertyIDs, forKey: .visiblePropertyIDs)
        try container.encodeIfPresent(groupPropertyID, forKey: .groupPropertyID)
        try container.encode(filters, forKey: .filters)
        try container.encode(sorts, forKey: .sorts)
        try container.encode(fixedHeight, forKey: .fixedHeight)
    }
}

struct DatabaseConfig: Codable, Equatable, Sendable {
    var version: Int
    var rowSource: DatabaseRowSource
    var properties: [DatabaseProperty]
    var views: [DatabaseView]
    var assetValues: [String: [String: String]]

    init(
        version: Int = 1,
        rowSource: DatabaseRowSource = .notes,
        properties: [DatabaseProperty],
        views: [DatabaseView],
        assetValues: [String: [String: String]] = [:]
    ) {
        self.version = version
        self.rowSource = rowSource
        self.properties = properties
        self.views = views
        self.assetValues = assetValues
    }

    private enum CodingKeys: String, CodingKey {
        case version, rowSource, properties, views, assetValues
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        rowSource = try container.decodeIfPresent(DatabaseRowSource.self, forKey: .rowSource) ?? .notes
        properties = try container.decodeIfPresent([DatabaseProperty].self, forKey: .properties)
            ?? Self.defaultConfig().properties
        views = try container.decodeIfPresent([DatabaseView].self, forKey: .views)
            ?? Self.defaultConfig().views
        assetValues = try container.decodeIfPresent([String: [String: String]].self, forKey: .assetValues)
            ?? [:]
    }

    static func defaultConfig() -> DatabaseConfig {
        let title = DatabaseProperty(id: "title", name: "Name", type: .title)
        let status = DatabaseProperty(
            id: "status",
            name: "Status",
            type: .select,
            options: ["Todo", "In progress", "Done"]
        )
        let type = DatabaseProperty(id: "fileType", name: "Type", type: .fileType)
        let modified = DatabaseProperty(id: "modifiedAt", name: "Modified", type: .lastEditedTime)

        return DatabaseConfig(
            properties: [title, status, type, modified],
            views: [
                DatabaseView(
                    id: DatabaseLayout.list.rawValue,
                    name: "List",
                    layout: .list,
                    visiblePropertyIDs: ["title", "status", "fileType", "modifiedAt"]
                )
            ]
        )
    }

    func property(for id: String) -> DatabaseProperty? {
        properties.first { $0.id == id }
    }

    func view(for id: String?) -> DatabaseView {
        if let id, let view = views.first(where: { $0.id == id }) {
            return view
        }
        return views.first ?? Self.defaultConfig().views[0]
    }
}

struct DatabaseRow: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    let relativePath: String
    let title: String
    let fileExtension: String
    let isMarkdown: Bool
    let createdAt: Date
    let modifiedAt: Date
    var values: [String: String]

    var isPDF: Bool { fileExtension == "pdf" }
    var isImage: Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "heif",
         "tif", "tiff", "bmp", "avif"].contains(fileExtension)
    }

    var icon: String {
        if isPDF { return "doc.richtext" }
        if isImage { return "photo" }
        return "doc.text"
    }

    var fileTypeLabel: String {
        fileExtension.isEmpty ? "File" : fileExtension.uppercased()
    }

    func rawValue(for property: DatabaseProperty) -> String {
        switch property.type {
        case .title:
            return title
        case .fileType:
            return fileTypeLabel
        case .createdTime:
            return Self.dateFormatter.string(from: createdAt)
        case .lastEditedTime:
            return Self.dateFormatter.string(from: modifiedAt)
        case .formula:
            return ""
        default:
            return values[property.id] ?? ""
        }
    }

    func rawValue(for property: DatabaseProperty, config: DatabaseConfig) -> String {
        if property.type == .formula {
            return DatabaseFormula.evaluate(property: property, row: self, config: config)
        }
        return rawValue(for: property)
    }

    func displayValue(for property: DatabaseProperty) -> String {
        let value = rawValue(for: property)
        switch property.type {
        case .checkbox:
            return value == "true" ? "Yes" : "No"
        case .date:
            guard let date = Self.isoFormatter.date(from: value) else { return value }
            return Self.displayDateFormatter.string(from: date)
        default:
            return value
        }
    }

    func displayValue(for property: DatabaseProperty, config: DatabaseConfig) -> String {
        let value = rawValue(for: property, config: config)
        switch property.type {
        case .checkbox:
            return value == "true" ? "Yes" : "No"
        case .date:
            guard let date = Self.isoFormatter.date(from: value) else { return value }
            return Self.displayDateFormatter.string(from: date)
        default:
            return value
        }
    }

    static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}

/// Thread-safe cache of parsed frontmatter values for Markdown rows.
///
/// Entries are keyed by (file URL, project-relative path) and validated against
/// the file's modification date, so unchanged files are never read from disk
/// again while edited files are reparsed. Only the parsed values are cached;
/// the surrounding `DatabaseRow` is rebuilt cheaply (and can pick up a new
/// modification date) on every scan.
final class DatabaseRowCache: @unchecked Sendable {
    private struct Key: Hashable {
        let url: URL
        let relativePath: String
    }

    private struct Entry {
        let modifiedAt: Date
        let values: [String: String]
    }

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]

    func values(for url: URL, relativePath: String, modifiedAt: Date) -> [String: String]? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[Key(url: url, relativePath: relativePath)],
              entry.modifiedAt == modifiedAt else {
            return nil
        }
        return entry.values
    }

    func store(
        _ values: [String: String],
        for url: URL,
        relativePath: String,
        modifiedAt: Date
    ) {
        lock.lock()
        defer { lock.unlock() }
        entries[Key(url: url, relativePath: relativePath)] = Entry(
            modifiedAt: modifiedAt,
            values: values
        )
    }

    func removeValues(for url: URL, relativePath: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: Key(url: url, relativePath: relativePath))
    }

    /// Drops entries for files that were deleted or renamed since the last scan
    /// of `folderURL`. Entries for other folders are left untouched.
    func prune(folderURL: URL, keeping urls: Set<URL>) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { key, _ in
            key.url.deletingLastPathComponent() != folderURL || urls.contains(key.url)
        }
    }
}

enum DatabaseStore {
    private static let rowCache = DatabaseRowCache()

    static func configURL(for folderURL: URL) -> URL {
        folderURL
            .appendingPathComponent(".luminotes", isDirectory: true)
            .appendingPathComponent("database.json")
    }

    static func loadConfig(for folderURL: URL) -> DatabaseConfig {
        guard let data = try? Data(contentsOf: configURL(for: folderURL)),
              var config = try? JSONDecoder().decode(DatabaseConfig.self, from: data) else {
            return .defaultConfig()
        }

        // Gallery was removed as a layout. Old configs decode it as a list
        // view named "Gallery"; drop it when other views exist, or rename it
        // when it is the only view.
        let legacyGalleryIndices = config.views.indices.filter {
            config.views[$0].name.caseInsensitiveCompare("Gallery") == .orderedSame
                && config.views[$0].layout == .list
        }
        if !legacyGalleryIndices.isEmpty {
            if config.views.count > 1 {
                config.views.removeAll {
                    $0.name.caseInsensitiveCompare("Gallery") == .orderedSame
                        && $0.layout == .list
                }
            } else if let index = legacyGalleryIndices.first {
                config.views[index].name = "List"
            }
        }

        return config
    }

    static func saveConfig(_ config: DatabaseConfig, for folderURL: URL) throws {
        let url = configURL(for: folderURL)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: url, options: .atomic)
    }

    static func folderURL(
        for relativePath: String,
        projectRoot: URL
    ) -> URL? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return projectRoot }
        let root = projectRoot.standardizedFileURL
        let candidate = root
            .appendingPathComponent(trimmed, isDirectory: true)
            .standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard candidate.path == root.path || candidate.path.hasPrefix(rootPath) else {
            return nil
        }
        return candidate
    }

    static func listFolders(projectRoot: URL) -> [String] {
        let root = projectRoot.standardizedFileURL
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var folders: [String] = []
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: Set(keys)))?.isDirectory == true else {
                continue
            }
            let name = url.lastPathComponent
            if [".git", ".obsidian", ".build", ".trash", "node_modules",
                "DerivedData", "xcuserdata"].contains(name) {
                enumerator.skipDescendants()
                continue
            }
            let relative = relativePath(from: root, to: url)
            if !relative.isEmpty {
                folders.append(relative)
            }
        }
        return folders.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    static func listRows(
        folderURL: URL,
        projectRoot: URL,
        config: DatabaseConfig
    ) throws -> [DatabaseRow] {
        try listRows(
            folderURL: folderURL,
            projectRoot: projectRoot,
            config: config,
            cache: rowCache
        )
    }

    /// Loads rows away from the main actor. Directory scans and frontmatter
    /// reads stay off the main thread; unchanged files are served from
    /// `DatabaseRowCache` without touching the disk.
    static func listRowsOffMain(
        folderURL: URL,
        projectRoot: URL,
        config: DatabaseConfig
    ) async -> [DatabaseRow] {
        await Task.detached(priority: .userInitiated) {
            (try? listRows(
                folderURL: folderURL,
                projectRoot: projectRoot,
                config: config
            )) ?? []
        }.value
    }

    private static func listRows(
        folderURL: URL,
        projectRoot: URL,
        config: DatabaseConfig,
        cache: DatabaseRowCache
    ) throws -> [DatabaseRow] {
        let files = try FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [
                .isRegularFileKey, .contentModificationDateKey, .creationDateKey
            ],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )

        let markdownExtensions: Set<String> = ["md", "markdown"]
        let assetExtensions: Set<String> = [
            "pdf", "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "heif",
            "tif", "tiff", "bmp", "avif"
        ]

        var rows: [DatabaseRow] = []
        var cachedURLs: Set<URL> = []
        for url in files {
            let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .contentModificationDateKey, .creationDateKey
            ])
            guard values?.isRegularFile == true else { continue }
            let ext = url.pathExtension.lowercased()
            let isMarkdown = markdownExtensions.contains(ext)
            let isAsset = assetExtensions.contains(ext)
            guard isMarkdown || isAsset else { continue }
            if isMarkdown {
                // Track every Markdown file in the folder, even those the
                // current row source hides, so pruning keeps their entries.
                cachedURLs.insert(url)
            }

            switch config.rowSource {
            case .notes where !isMarkdown: continue
            case .assets where !isAsset: continue
            default: break
            }

            let relative = relativePath(from: projectRoot, to: url)
            let modifiedAt = values?.contentModificationDate ?? .distantPast
            var propertyValues: [String: String] = [:]
            if isMarkdown {
                if let cached = cache.values(
                    for: url,
                    relativePath: relative,
                    modifiedAt: modifiedAt
                ) {
                    propertyValues = cached
                } else if let markdown = try? String(contentsOf: url, encoding: .utf8) {
                    propertyValues = frontmatterValues(from: markdown)
                    cache.store(
                        propertyValues,
                        for: url,
                        relativePath: relative,
                        modifiedAt: modifiedAt
                    )
                } else {
                    // Never cache an unreadable file as empty; the next scan
                    // should retry instead of serving blank values forever.
                    cache.removeValues(for: url, relativePath: relative)
                }
            } else {
                propertyValues = config.assetValues[relative] ?? [:]
            }

            rows.append(
                DatabaseRow(
                    id: relative,
                    url: url,
                    relativePath: relative,
                    title: isMarkdown
                        ? url.deletingPathExtension().lastPathComponent
                        : url.lastPathComponent,
                    fileExtension: ext,
                    isMarkdown: isMarkdown,
                    createdAt: values?.creationDate ?? values?.contentModificationDate ?? .distantPast,
                    modifiedAt: modifiedAt,
                    values: propertyValues
                )
            )
        }

        cache.prune(folderURL: folderURL, keeping: cachedURLs)

        return rows.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    static func matches(
        _ row: DatabaseRow,
        filter: DatabaseFilter,
        config: DatabaseConfig
    ) -> Bool {
        guard let property = config.property(for: filter.propertyID) else {
            return true
        }
        return matches(
            rawValue: row.rawValue(for: property, config: config),
            filter: filter,
            property: property
        )
    }

    /// Filtering against a value that was already computed for the current
    /// render pass, so filtering does not re-evaluate formulas per row.
    static func matches(
        rawValue: String,
        filter: DatabaseFilter,
        property: DatabaseProperty?
    ) -> Bool {
        let raw = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let needle = filter.value
            .trimmingCharacters(in: .whitespacesAndNewlines)

        switch filter.op {
        case .isEmpty:
            return raw.isEmpty
        case .isNotEmpty:
            return !raw.isEmpty
        case .isChecked:
            return raw == "true"
        case .isNotChecked:
            return raw != "true"
        case .contains:
            return raw.localizedCaseInsensitiveContains(needle)
        case .doesNotContain:
            return !raw.localizedCaseInsensitiveContains(needle)
        case .isExactly:
            return raw.localizedCaseInsensitiveCompare(needle) == .orderedSame
        case .isNot:
            return raw.localizedCaseInsensitiveCompare(needle) != .orderedSame
        case .greaterThan:
            if property?.type == .number {
                return (Double(raw) ?? 0) > (Double(needle) ?? 0)
            }
            return raw.localizedStandardCompare(needle) == .orderedDescending
        case .lessThan:
            if property?.type == .number {
                return (Double(raw) ?? 0) < (Double(needle) ?? 0)
            }
            return raw.localizedStandardCompare(needle) == .orderedAscending
        }
    }

    static func setValue(
        _ value: String,
        for property: DatabaseProperty,
        row: DatabaseRow,
        config: DatabaseConfig,
        folderURL: URL
    ) throws -> DatabaseConfig {
        guard !property.type.isComputed else { return config }

        if row.isMarkdown {
            var markdown = (try? String(contentsOf: row.url, encoding: .utf8)) ?? ""
            markdown = updatingFrontmatter(markdown, values: [property.id: value])
            try markdown.write(to: row.url, atomically: true, encoding: .utf8)
            writeCachedValues(from: markdown, for: row)
            return config
        }

        var updated = config
        var values = updated.assetValues[row.relativePath] ?? [:]
        if value.isEmpty {
            values.removeValue(forKey: property.id)
        } else {
            values[property.id] = value
        }
        updated.assetValues[row.relativePath] = values
        try saveConfig(updated, for: folderURL)
        return updated
    }

    /// Keeps the shared row cache in sync after an in-place frontmatter edit so
    /// the next scan does not have to read the file back from disk.
    private static func writeCachedValues(from markdown: String, for row: DatabaseRow) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let modifiedAt = (try? row.url.resourceValues(forKeys: keys))?
            .contentModificationDate else {
            rowCache.removeValues(for: row.url, relativePath: row.relativePath)
            return
        }
        rowCache.store(
            frontmatterValues(from: markdown),
            for: row.url,
            relativePath: row.relativePath,
            modifiedAt: modifiedAt
        )
    }

    static func createRow(
        folderURL: URL,
        title: String,
        values: [String: String] = [:]
    ) throws -> URL {
        let base = sanitizedFilename(title).isEmpty ? "Untitled" : sanitizedFilename(title)
        var candidate = folderURL.appendingPathComponent("\(base).md")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folderURL.appendingPathComponent("\(base) \(counter).md")
            counter += 1
        }
        if values.isEmpty {
            try Data().write(to: candidate, options: .atomic)
        } else {
            let markdown = updatingFrontmatter("", values: values)
            try markdown.write(to: candidate, atomically: true, encoding: .utf8)
        }
        return candidate
    }

    static func frontmatterValues(from markdown: String) -> [String: String] {
        let lines = markdown.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            return [:]
        }

        var values: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                break
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            var value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }

    static func updatingFrontmatter(
        _ markdown: String,
        values: [String: String]
    ) -> String {
        let lines = markdown.components(separatedBy: "\n")
        var header: [String] = []
        var bodyStart = 0

        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            header.append("---")
            var index = 1
            while index < lines.count,
                  lines[index].trimmingCharacters(in: .whitespaces) != "---" {
                header.append(lines[index])
                index += 1
            }
            if index < lines.count {
                header.append("---")
                bodyStart = index + 1
            } else {
                header.append("---")
                bodyStart = lines.count
            }
        } else {
            header = ["---"]
            bodyStart = 0
        }

        var existing: [String: String] = [:]
        var order: [String] = []
        for line in header.dropFirst().dropLast() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            existing[key] = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            order.append(key)
        }

        for (key, value) in values {
            let cleaned = value.replacingOccurrences(of: "\n", with: " ")
            if cleaned.isEmpty {
                existing.removeValue(forKey: key)
                order.removeAll { $0 == key }
            } else {
                if existing[key] == nil {
                    order.append(key)
                }
                existing[key] = cleaned
            }
        }

        var updatedHeader = ["---"]
        for key in order {
            if let value = existing[key] {
                updatedHeader.append("\(key): \(value)")
            }
        }
        updatedHeader.append("---")

        let body = lines.dropFirst(bodyStart).joined(separator: "\n")
        return updatedHeader.joined(separator: "\n") + "\n" + body
    }

    static func relativePath(from root: URL, to url: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let base = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let path = url.standardizedFileURL.path
        if path.hasPrefix(base) {
            return String(path.dropFirst(base.count))
        }
        return url.lastPathComponent
    }

    private static func sanitizedFilename(_ name: String) -> String {
        name
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
