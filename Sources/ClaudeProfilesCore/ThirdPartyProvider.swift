/// The provider a profile runs Claude on instead of its claude.ai sign-in:
/// Microsoft Foundry, Amazon Bedrock, Google Vertex AI, a gateway or an API
/// key. These bill per use, so there is no 5-hour or weekly limit to show.
public struct ThirdPartyProvider: Equatable, Sendable {
    /// Claude's own name for it (`inferenceProvider`): "foundry", "bedrock",
    /// "vertex", "gateway" or "anthropic". Nil when the setup names none.
    public let id: String?

    public init(id: String?) {
        self.id = id
    }

    /// For a sentence: "runs Claude on Microsoft Foundry".
    public var name: String {
        switch id {
        case "foundry": "Microsoft Foundry"
        case "bedrock": "Amazon Bedrock"
        case "vertex": "Google Vertex AI"
        case "gateway": "an LLM gateway"
        case "anthropic": "the Claude API"
        default: "a third-party provider"
        }
    }

    /// For a label: "Foundry".
    public var shortName: String {
        switch id {
        case "foundry": "Foundry"
        case "bedrock": "Bedrock"
        case "vertex": "Vertex AI"
        case "gateway": "Gateway"
        case "anthropic": "Claude API"
        default: "Third-party"
        }
    }
}
