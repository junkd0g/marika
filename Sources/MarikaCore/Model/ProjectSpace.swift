import Foundation

public enum ProjectSpaceColor: String, CaseIterable, Codable, Sendable {
    case blue, violet, teal, amber, rose, graphite

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .blue
    }
}

public enum SpaceSidebarShortcut: String, CaseIterable, Codable, Sendable {
    case attention, notes, tickets, design, containers, api, usage, pinnedContext
}

public struct ProjectSpace: Codable, Equatable, Sendable, Identifiable {
    public static let personalID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    public static let symbols = ["square.grid.2x2.fill", "briefcase.fill", "house.fill", "hammer.fill", "sparkles", "leaf.fill", "book.fill", "globe"]
    public static var personal: Self { Self(id: personalID, name: "Personal", color: .blue) }

    public var id: UUID
    public var name: String
    public var color: ProjectSpaceColor
    public var symbol: String
    public var lastProjectID: UUID?
    public var notes: [SpaceNote]
    public var tickets: [SpaceTicket]
    public var pinnedFiles: [SpaceFilePin]
    public var ticketPrefix: String
    public var nextTicketNumber: Int
    public var toolPins: [String]?
    public var recentTools: [String]?
    public var section: SpaceSection
    public private(set) var sidebarShortcuts: [SpaceSidebarShortcut]

    public init(id: UUID = UUID(), name: String, color: ProjectSpaceColor = .blue,
                symbol: String = "square.grid.2x2.fill", lastProjectID: UUID? = nil,
                notes: [SpaceNote] = [], tickets: [SpaceTicket] = [], ticketPrefix: String? = nil,
                nextTicketNumber: Int = 1, section: SpaceSection = .projects,
                sidebarShortcuts: [SpaceSidebarShortcut] = [], pinnedFiles: [SpaceFilePin] = []) {
        self.id = id
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        self.name = trimmed.isEmpty ? "Untitled space" : trimmed
        self.color = color
        self.symbol = Self.symbols.contains(symbol) ? symbol : Self.symbols[0]
        self.lastProjectID = lastProjectID
        self.notes = notes; self.tickets = tickets; self.section = section
        self.pinnedFiles = pinnedFiles
        var seen = Set<SpaceSidebarShortcut>()
        self.sidebarShortcuts = (sidebarShortcuts + SpaceSidebarShortcut.allCases).filter { seen.insert($0).inserted }
        let derived = String(self.name.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(6))
        // Collision suffixes are part of the saved identity, including after reordering.
        let prefix = (ticketPrefix ?? derived).uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        self.ticketPrefix = prefix.isEmpty ? "TASK" : prefix
        self.nextTicketNumber = max(1, nextTicketNumber)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(UUID.self, forKey: .id),
                  name: try values.decodeIfPresent(String.self, forKey: .name) ?? "Untitled space",
                  color: try values.decodeIfPresent(ProjectSpaceColor.self, forKey: .color) ?? .blue,
                  symbol: try values.decodeIfPresent(String.self, forKey: .symbol) ?? Self.symbols[0],
                  lastProjectID: try values.decodeIfPresent(UUID.self, forKey: .lastProjectID),
                  notes: try values.decodeIfPresent([SpaceNote].self, forKey: .notes) ?? [],
                  tickets: try values.decodeIfPresent([SpaceTicket].self, forKey: .tickets) ?? [],
                  ticketPrefix: try values.decodeIfPresent(String.self, forKey: .ticketPrefix),
                  nextTicketNumber: try values.decodeIfPresent(Int.self, forKey: .nextTicketNumber) ?? 1,
                  section: try values.decodeIfPresent(SpaceSection.self, forKey: .section) ?? .projects,
                  sidebarShortcuts: (try values.decodeIfPresent([String].self, forKey: .sidebarShortcuts) ?? [])
                      .compactMap(SpaceSidebarShortcut.init(rawValue:)),
                  pinnedFiles: try values.decodeIfPresent([SpaceFilePin].self, forKey: .pinnedFiles) ?? [])
        toolPins = try values.decodeIfPresent([String].self, forKey: .toolPins)
        recentTools = try values.decodeIfPresent([String].self, forKey: .recentTools)
    }

    public mutating func moveSidebarShortcut(_ shortcut: SpaceSidebarShortcut, to target: SpaceSidebarShortcut) {
        guard shortcut != target,
              let source = sidebarShortcuts.firstIndex(of: shortcut),
              let destination = sidebarShortcuts.firstIndex(of: target) else { return }
        sidebarShortcuts.remove(at: source)
        sidebarShortcuts.insert(shortcut, at: destination)
    }
}

extension Workspace {
    public var selectedSpace: ProjectSpace { spaces.first { $0.id == selectedSpaceID } ?? spaces.first ?? .personal }

    public mutating func moveSidebarShortcut(_ shortcut: SpaceSidebarShortcut, to target: SpaceSidebarShortcut, in spaceID: UUID) {
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        spaces[index].moveSidebarShortcut(shortcut, to: target)
    }

    public func projects(in spaceID: UUID) -> [Project] { projects.filter { $0.spaceID == spaceID } }

    public func preferredProject(in spaceID: UUID) -> Project? {
        let available = projects(in: spaceID)
        if let id = spaces.first(where: { $0.id == spaceID })?.lastProjectID,
           let saved = available.first(where: { $0.id == id }) { return saved }
        if let saved = available.first(where: { $0.id == selectedProjectID }) { return saved }
        let ids = Set(available.map(\.id))
        if let recent = sessions.filter({ ids.contains($0.projectID) }).max(by: { $0.updatedAt < $1.updatedAt }),
           let project = available.first(where: { $0.id == recent.projectID }) { return project }
        return available.first
    }

    /// Migration also repairs stale membership without dropping projects or conversations.
    public mutating func normalizeSpaces() {
        var seen = Set<UUID>()
        spaces = spaces.filter { seen.insert($0.id).inserted }
        if spaces.isEmpty { spaces = [.personal] }
        let ids = Set(spaces.map(\.id)), fallback = spaces[0].id
        for index in projects.indices where projects[index].spaceID.map({ !ids.contains($0) }) ?? true {
            projects[index].spaceID = fallback
        }
        for index in spaces.indices {
            let projectIDs = Set(projects(in: spaces[index].id).map(\.id))
            spaces[index].pinnedFiles.removeAll { !projectIDs.contains($0.projectID) }
            if let last = spaces[index].lastProjectID,
               !projects.contains(where: { $0.id == last && $0.spaceID == spaces[index].id }) {
                spaces[index].lastProjectID = nil
            }
        }
        normalizeSpaceContent()
        if selectedSpaceID.map({ !ids.contains($0) }) ?? true {
            selectedSpaceID = projects.first(where: { $0.id == selectedProjectID })?.spaceID ?? fallback
        }
        if let selectedProjectID, !projects.contains(where: { $0.id == selectedProjectID && $0.spaceID == selectedSpaceID }) {
            self.selectedProjectID = nil
        }
    }

    public mutating func rememberProject(_ id: UUID) {
        guard let project = projects.first(where: { $0.id == id }),
              let index = spaces.firstIndex(where: { $0.id == project.spaceID }) else { return }
        selectedSpaceID = spaces[index].id
        selectedProjectID = id
        spaces[index].lastProjectID = id
    }

    @discardableResult
    public mutating func activateSpace(_ id: UUID) -> Bool {
        guard spaces.contains(where: { $0.id == id }) else { return false }
        let project = preferredProject(in: id)
        selectedSpaceID = id
        selectedProjectID = project?.id
        return true
    }

    @discardableResult
    public mutating func createSpace(name: String, color: ProjectSpaceColor, symbol: String) -> ProjectSpace? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40 else { return nil }
        let space = ProjectSpace(name: name, color: color, symbol: symbol)
        spaces.append(space)
        normalizeSpaceContent()
        return spaces.last
    }

    @discardableResult
    public mutating func editSpace(_ id: UUID, name: String, color: ProjectSpaceColor, symbol: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40, let index = spaces.firstIndex(where: { $0.id == id }) else { return false }
        spaces[index].name = name
        spaces[index].color = color
        spaces[index].symbol = ProjectSpace.symbols.contains(symbol) ? symbol : ProjectSpace.symbols[0]
        return true
    }

    @discardableResult
    public mutating func moveProject(_ id: UUID, to spaceID: UUID) -> Bool {
        guard spaces.contains(where: { $0.id == spaceID }),
              let index = projects.firstIndex(where: { $0.id == id }), projects[index].spaceID != spaceID else { return false }
        let old = projects[index].spaceID
        projects[index].spaceID = spaceID
        if let destination = spaces.firstIndex(where: { $0.id == spaceID }) {
            if let source = spaces.firstIndex(where: { $0.id == old }) {
                let pins = spaces[source].pinnedFiles.filter { $0.projectID == id }
                spaces[source].pinnedFiles.removeAll { $0.projectID == id }
                spaces[destination].pinnedFiles += pins
                if spaces[source].lastProjectID == id {
                    spaces[source].lastProjectID = projects(in: spaces[source].id).first?.id
                }
            }
            if spaces[destination].lastProjectID == nil { spaces[destination].lastProjectID = id }
        }
        if selectedProjectID == id { selectedProjectID = preferredProject(in: selectedSpace.id)?.id }
        normalizeSpaceContent()
        return true
    }

    @discardableResult
    public mutating func deleteSpace(_ id: UUID, movingProjectsTo destinationID: UUID) -> Bool {
        guard id != destinationID, spaces.count > 1, spaces.contains(where: { $0.id == id }),
              spaces.contains(where: { $0.id == destinationID }) else { return false }
        let selected = selectedProjectID
        if let source = spaces.first(where: { $0.id == id }), let target = spaces.firstIndex(where: { $0.id == destinationID }) {
            spaces[target].notes += source.notes
            spaces[target].tickets += source.tickets
            spaces[target].pinnedFiles += source.pinnedFiles
        }
        for index in projects.indices where projects[index].spaceID == id { projects[index].spaceID = destinationID }
        spaces.removeAll { $0.id == id }
        normalizeSpaceContent()
        if selectedSpaceID == id {
            selectedSpaceID = destinationID
            if let selected { rememberProject(selected) }
            else { selectedProjectID = preferredProject(in: destinationID)?.id }
        }
        return true
    }

    @discardableResult
    public mutating func reorderSpace(_ id: UUID, offset: Int) -> Bool {
        guard let index = spaces.firstIndex(where: { $0.id == id }), spaces.indices.contains(index + offset) else { return false }
        let space = spaces.remove(at: index)
        spaces.insert(space, at: index + offset)
        return true
    }
}
