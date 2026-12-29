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
        let approveError: String?
        @State private var code: String? = "ABCD1234"

        var body: some View {
            Color.clear.sheet(isPresented: .constant(true)) {
                DeviceAuthView(scannedCode: $code, makeViewModel: { auth in
                    let viewModel = DeviceAuthViewModel(auth: auth)
                    viewModel.approveError = approveError
                    return viewModel
                })
                    .environment(auth)
                    .wxycAppEnvironment(AppDependencies(catalogStoreURL: nil))
            }
        }
    }

    /// Issue #260: at the largest accessibility text size on an iPhone SE
    /// screen, the phishing warning is on screen beside Approve without any
    /// scrolling, also after a failed approve has added its note above them.
    @Test(arguments: [nil, DeviceAuthViewModel.memberBlockedMessage])
    func warningIsOnScreenWithApproveAtTheLargestTextSize(approveError: String?) async throws {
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
        window.rootViewController = UIHostingController(rootView: Presenter(auth: auth, approveError: approveError))
        window.makeKeyAndVisible()
        defer {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
        }

        var text = ""
        for _ in 0..<20 where !Self.shows("codes match", in: text) {
            try await Task.sleep(for: .milliseconds(500))
            text = try Self.visibleText(in: window)
        }

        try #require(Self.shows("codes match", in: text), "the request card never rendered: \(text)")
        #expect(Self.shows("never sends sign-in links", in: text), "warning not on screen: \(text)")
        if approveError != nil {
            #expect(Self.shows("requires a DJ role", in: text), "approve error not on screen: \(text)")
        }
    }

    /// Whether the recognized text contains `phrase`, comparing letters only, so
    /// a line that wraps inside "sign-in" still matches.
    private static func shows(_ phrase: String, in text: String) -> Bool {
        text.filter(\.isLetter).contains(phrase.filter(\.isLetter))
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
