import SwiftUI

@main
struct BFGMeterApp: App {
    @StateObject private var transport = BLETransport()
    @StateObject private var session: VehicleSession

    init() {
        let transport = BLETransport()
        _transport = StateObject(wrappedValue: transport)
        _session = StateObject(wrappedValue: VehicleSession(transport: transport))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(transport)
                .environmentObject(session)
        }
    }
}
