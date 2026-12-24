import Foundation
#if canImport(dnssd)
import dnssd

// Asks the home router to send connections on the listening port to this computer. The system speaks NAT-PMP, PCP or UPnP, whichever the router knows.

final class SlskPortMap {
    /// What the C callback gets. Kept apart from the map itself, and alive until the request is taken down.
    private final class Context {
        let report: (UInt16) -> Void
        init(_ report: @escaping (UInt16) -> Void) { self.report = report }
    }
    private let queue = DispatchQueue(label: "slsk.portmap", qos: .utility)
    private var ref: DNSServiceRef?
    private var context: Unmanaged<Context>?

    /// `report` gets the port the router forwards to us, or 0 when it forwards none; it runs again whenever that changes.
    init?(port: UInt16, report: @escaping (UInt16) -> Void) {
        let reply: DNSServiceNATPortMappingReply = { _, _, _, error, address, _, _, external, _, info in
            guard let info else { return }
            let mapped = error == DNSServiceErrorType(kDNSServiceErr_NoError) && address != 0
            Unmanaged<Context>.fromOpaque(info).takeUnretainedValue().report(mapped ? UInt16(bigEndian: external) : 0)
        }
        let box = Unmanaged.passRetained(Context(report))
        var made: DNSServiceRef?
        // ports travel in network byte order; a time to live of 0 asks for the usual one
        let error = DNSServiceNATPortMappingCreate(&made, 0, 0, DNSServiceProtocol(kDNSServiceProtocol_TCP), port.bigEndian, port.bigEndian, 0, reply, box.toOpaque())
        guard error == DNSServiceErrorType(kDNSServiceErr_NoError), let request = made else { box.release(); return nil }
        guard DNSServiceSetDispatchQueue(request, queue) == DNSServiceErrorType(kDNSServiceErr_NoError) else { DNSServiceRefDeallocate(request); box.release(); return nil }
        ref = request; context = box
    }

    /// Removes the mapping. Never called from the callback.
    func stop() {
        queue.sync {                        // on the callback's queue, so none is running or can follow
            if let request = ref { DNSServiceRefDeallocate(request) }
            context?.release()
            ref = nil; context = nil
        }
    }

    deinit { stop() }
}
#endif
