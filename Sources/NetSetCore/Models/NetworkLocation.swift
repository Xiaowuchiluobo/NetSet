import Foundation

public struct NetworkLocation: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var isActive: Bool
    public var interfaceSummary: String

    public init(
        id: String,
        name: String,
        isActive: Bool = false,
        interfaceSummary: String = ""
    ) {
        self.id = id
        self.name = name
        self.isActive = isActive
        self.interfaceSummary = interfaceSummary
    }
}
