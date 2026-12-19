import AppKit

/// Host-authorized, independent field writes. Tool arguments can select only
/// prebound fields. A failed attempt consumes its target, including on interruption.
@MainActor final class StreamedFields {
    struct Field {
        let window:DesktopWindow
        let element:AXUIElement
        let original:String
    }
    private var available:[Int:Field]
    private let authorize:@MainActor (Field,String) throws -> String

    init(_ fields:[Int:Field],authorize:@escaping @MainActor (Field,String) throws -> String) throws {
        guard !fields.isEmpty else {throw Problem("No fields selected.")}
        var seen = [AXUIElement]()
        for field in fields.values {
            guard !seen.contains(where:{CFEqual(field.element,$0)}) else {throw Problem("Duplicate field.")}
            seen.append(field.element)
        }
        available = fields
        self.authorize = authorize
    }

    func execute(_ call:GlideFunctionStream.Call) async throws -> String {
        struct Write:Decodable {let index:Int;let text:String}
        try Task.checkCancellation()
        let write = try JSONDecoder().decode(Write.self,from:call.arguments)
        guard call.name == "write", !write.text.isEmpty,
              let field = available.removeValue(forKey:write.index) else {throw Problem("Unknown or repeated write.")}
        let value = try authorize(field,write.text)
        try await field.window.writeVerified(field.element,expected:field.original,value:value)
        return String(write.index)
    }
}
