import Foundation

public struct GhosttySurfaceConfiguration: Equatable, Sendable {
    public let projectPath: String
    public let command: String?
    public let environment: [String]

    public init(projectPath: String, command: String? = nil, environment: [String] = []) {
        self.projectPath = projectPath
        self.command = command
        self.environment = environment
    }

    var descriptor: NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(string: projectPath), forKeyword: GhosttyAutomation.code("GScD"))
        if let command {
            record.setDescriptor(NSAppleEventDescriptor(string: command), forKeyword: GhosttyAutomation.code("GScC"))
        }
        if !environment.isEmpty {
            let variables = NSAppleEventDescriptor.list()
            for (index, assignment) in environment.enumerated() {
                variables.insert(NSAppleEventDescriptor(string: assignment), at: index + 1)
            }
            record.setDescriptor(variables, forKeyword: GhosttyAutomation.code("GScE"))
        }
        return record
    }
}

public enum GhosttyLaunchDestination: Sendable {
    case tab
    case window
}

public struct GhosttyAutomationFailure: LocalizedError {
    public let number: Int
    public let detail: String

    public init(number: Int, detail: String) {
        self.number = number
        self.detail = detail
    }

    public var errorDescription: String? {
        if number == -1743 {
            return L10n.string(
                "Ghostty 自动化不可用。请在系统设置 → 隐私与安全性 → 自动化中允许本应用控制 Ghostty，并确认 Ghostty 未关闭 macos-applescript。"
            )
        }
        if number == -1708 {
            return L10n.string("此 Ghostty 未提供所需的官方标签页接口，请使用支持该接口的版本（已验证 1.4.0）。")
        }
        return L10n.string("Ghostty 打开失败（%ld）：%@", number, detail)
    }
}

public struct GhosttyAutomation {
    private let target: NSAppleEventDescriptor
    private let sendEvent: (NSAppleEventDescriptor) throws -> NSAppleEventDescriptor

    public init(processIdentifier: Int32) {
        self.init(target: NSAppleEventDescriptor(processIdentifier: processIdentifier)) { event in
            try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 30)
        }
    }

    init(target: NSAppleEventDescriptor, sendEvent: @escaping (NSAppleEventDescriptor) throws -> NSAppleEventDescriptor)
    {
        self.target = target
        self.sendEvent = sendEvent
    }

    public func open(_ configuration: GhosttySurfaceConfiguration) throws -> GhosttyLaunchDestination {
        do {
            let query = event(eventClass: kAECoreSuite, eventID: kAEGetData)
            query.setParam(try frontWindowSpecifier(), forKeyword: keyDirectObject)
            let window = try send(query)
            let hasWindow = !Self.isMissing(window)
            let create = event(eventClass: Self.code("Ghst"), eventID: Self.code(hasWindow ? "NTab" : "NWin"))
            create.setParam(configuration.descriptor, forKeyword: Self.code(hasWindow ? "GNtS" : "GNwS"))
            if hasWindow { create.setParam(window, forKeyword: Self.code("GNtW")) }
            let created = try send(create)
            guard !Self.isMissing(created) else {
                throw GhosttyAutomationFailure(
                    number: -1700, detail: L10n.string("官方接口未返回新建的标签页或窗口。"))
            }
            return hasWindow ? .tab : .window
        } catch let failure as GhosttyAutomationFailure {
            throw failure
        } catch {
            let failure = error as NSError
            throw GhosttyAutomationFailure(number: failure.code, detail: failure.localizedDescription)
        }
    }

    static func code(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func isMissing(_ descriptor: NSAppleEventDescriptor) -> Bool {
        descriptor.descriptorType == typeNull || descriptor.descriptorType == code("msng")
            || (descriptor.descriptorType == typeType && descriptor.typeCodeValue == code("msng"))
    }

    private func event(eventClass: AEEventClass, eventID: AEEventID) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(
            eventClass: eventClass, eventID: eventID, targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    private func frontWindowSpecifier() throws -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: typeProperty), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(
            NSAppleEventDescriptor(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(NSAppleEventDescriptor(typeCode: Self.code("GFWn")), forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyAEContainer))
        guard let specifier = record.coerce(toDescriptorType: typeObjectSpecifier) else {
            throw GhosttyAutomationFailure(number: -1700, detail: L10n.string("无法创建 Ghostty 窗口引用。"))
        }
        return specifier
    }

    private func send(_ event: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let reply = try sendEvent(event)
        if let failure = reply.paramDescriptor(forKeyword: keyErrorNumber), failure.int32Value != 0 {
            throw GhosttyAutomationFailure(
                number: Int(failure.int32Value),
                detail: reply.paramDescriptor(forKeyword: keyErrorString)?.stringValue
                    ?? L10n.string("官方自动化接口返回错误。"))
        }
        return reply.paramDescriptor(forKeyword: keyDirectObject) ?? NSAppleEventDescriptor.null()
    }
}
