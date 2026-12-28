//
//  DeviceAuthViewTests.swift
//  WXYCDJ
//
//  Renders the QR request card as a real sheet and reads the pixels, to pin what a DJ can see without scrolling.
//
//  Created by Jake Bromberg on 12/27/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import SwiftUI
import Testing
import UIKit
import Vision
@testable import WXYCAPI
@testable import WXYCDJ

@Suite("DeviceAuthView", .serialized)
@MainActor
struct DeviceAuthViewTests {
    private struct Presenter: View {
        let auth: AuthService
        @State private var code: String? = "ABCD1234"

        var body: some View {
            Color.clear.sheet(isPresented: .constant(true)) {
                DeviceAuthView(scannedCode: $code)
                    .environment(auth)
                    .wxycAppEnvironment(AppDependencies(catalogStoreURL: nil))
            }
        }
    }

    /// Issue #260: at the largest accessibility text size on an iPhone SE
    /// screen, the phishing warning is on screen beside Approve without any
    /// scrolling.
    @Test func warningIsOnScreenWithApproveAtTheLargestTextSize() async throws {
        let session = StubRequestSession()
        let storage = InMemoryTokenStorage()
        try storage.save("session-abc", for: .sessionToken)
        let auth = AuthService(configuration: WXYCAPIConfiguration.localDevelopment, storage: storage, session: session)
        session.enqueue(StubRequestSession.Stub(statusCode: 200, body: Data(#"{"token":"\#(Fixtures.jwt(role: "dj"))"}"#.utf8)))
        await auth.restoreSession()
        session.enqueue(StubRequestSession.Stub(statusCode: 200, body: Data(#"{"user_code":"ABCD1234","status":"pending"}"#.utf8)))

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        window.windowLevel = .alert
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = UIHostingController(rootView: Presenter(auth: auth))
        window.makeKeyAndVisible()
        defer {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
        }

        var text = ""
        for _ in 0..<20 where !text.contains("codes match") {
            try await Task.sleep(for: .milliseconds(500))
            text = try Self.visibleText(in: window)
        }

        try #require(text.contains("codes match"), "the request card never rendered: \(text)")
        #expect(text.contains("never sends sign-in links"), "warning not on screen: \(text)")
    }

    private static func visibleText(in window: UIWindow) throws -> String {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let request = VNRecognizeTextRequest()
        try VNImageRequestHandler(cgImage: try #require(image.cgImage)).perform([request])
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }
}
