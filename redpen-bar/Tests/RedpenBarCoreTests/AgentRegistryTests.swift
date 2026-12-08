import Testing
import Foundation
@testable import RedpenBarCore

struct AgentRegistryTests {
    private func write(_ json: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agents-\(UUID().uuidString).json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func loadsBackendsSortedByID() throws {
        let url = try write("""
        {"registry_version": 1, "agents": {
            "gemini": {"command": "gemini", "args": ["-o", "stream-json"]},
            "claude": {"command": "claude"}
        }}
        """)
        let backends = AgentRegistry.backends(at: url)
        #expect(backends?.map(\.id) == ["claude", "gemini"])
        #expect(backends?[0].prefix == "claude")   // known hand-off prefix
        #expect(backends?[1].prefix == "gemini")      // unknown id: bare command
        #expect(backends?[1].name == "Gemini")
    }

    @Test func savedCommandSelectsRegistryAgentNamedDifferently() throws {
        let url = try write("""
        {"registry_version": 1, "agents": {
            "agy": {"command": "agy"},
            "claude-code": {"command": "claude"}
        }}
        """)
        let s = HandoffSettings.read(text: "REVIEW_HANDOFF_BACKEND=\"claude\"\n",
                                     home: URL(fileURLWithPath: "/Users/test"),
                                     available: AgentRegistry.backends(at: url)!)
        #expect(s.backend.id == "claude-code")
        #expect(s.backend.prefix == "claude")
        #expect(HandoffSettings.prefixKey(for: "claude-code") == "REVIEW_HANDOFF_PREFIX_CLAUDE_CODE")
    }

    @Test func missingFileYieldsNil() {
        let url = URL(fileURLWithPath: "/nonexistent/agent-registry/agents.json")
        #expect(AgentRegistry.backends(at: url) == nil)
    }

    @Test func malformedWrongVersionAndEmptyYieldNil() throws {
        #expect(AgentRegistry.backends(at: try write("not json")) == nil)
        #expect(AgentRegistry.backends(at: try write(
            #"{"registry_version": 2, "agents": {"claude": {"command": "claude"}}}"#
        )) == nil)
        #expect(AgentRegistry.backends(at: try write(
            #"{"registry_version": 1, "agents": {}}"#
        )) == nil)
    }

    @Test func prefixOverridesLayerOnRegistryBackends() throws {
        let url = try write(
            #"{"registry_version": 1, "agents": {"gemini": {"command": "gemini"}}}"#
        )
        let available = AgentRegistry.backends(at: url)!
        let text = "REVIEW_HANDOFF_PREFIX_GEMINI=\"gemini --yolo -p\"\n"
        let s = HandoffSettings.read(text: text,
                                     home: URL(fileURLWithPath: "/Users/test"),
                                     available: available)
        #expect(s.backends.count == 1)
        #expect(s.backends[0].prefix == "gemini --yolo -p")
    }
}
