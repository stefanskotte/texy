import Foundation

enum SSEFixtures {
    static func event(_ name: String, _ json: String) -> String { "event: \(name)\ndata: \(json)\n\n" }

    static let messageStart = event("message_start", #"{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[]}}"#)
    static let ping = event("ping", #"{"type":"ping"}"#)
    static let messageStop = event("message_stop", #"{"type":"message_stop"}"#)

    static func textStart(_ index: Int = 0) -> String {
        event("content_block_start", #"{"type":"content_block_start","index":\#(index),"content_block":{"type":"text","text":""}}"#)
    }
    static func textDelta(_ text: String, index: Int = 0) -> String {
        event("content_block_delta", #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"text_delta","text":"\#(text)"}}"#)
    }
    static func blockStop(_ index: Int = 0) -> String {
        event("content_block_stop", #"{"type":"content_block_stop","index":\#(index)}"#)
    }
    static func stop(_ reason: String, details: String? = nil) -> String {
        let d = details.map { #","stop_details":\#($0)"# } ?? ""
        return event("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"\#(reason)"\#(d)},"usage":{"output_tokens":2}}"#)
    }

    static let thinkingBlock =
        event("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#)
        + event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}"#)
        + event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#)
        + blockStop(0)

    /// "Hello" as two deltas, ending normally.
    static let hello = messageStart + ping + textStart(0) + textDelta("Hel") + textDelta("lo") + blockStop(0) + stop("end_turn") + messageStop
}
