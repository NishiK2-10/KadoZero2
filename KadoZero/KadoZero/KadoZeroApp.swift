//
//  KadoZeroApp.swift
//  KadoZero
//

import SwiftUI

@main
struct KadoZeroApp: App {
    @State private var session = SessionStore()

    var body: some Scene {
        WindowGroup {
            LaunchView(session: session)
        }
    }
}
