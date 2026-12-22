//
//  DeviceAuthDeepLinkTests.swift
//  WXYCDJTests
//
//  Pins the device-auth universal link (issue #253): a Camera-app scan of the
//  dj.wxyc.org sign-in QR opens https://dj.wxyc.org/device-auth?user_code=…,
//  which routes to the same approve/reject sheet the in-app scanner opens. It
//  is the router's second request kind beside the album link, so it shares the
//  park (`Router.pending`), the hold behind a closing surface
//  (`Router.dismissal`), and the most-recent-wins rule, and it must leave the
//  Spotlight and wxycdj:// album paths as they were.
//
//  Created by Jake Bromberg on 12/21/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import CoreSpotlight
import Foundation
import Testing
import WXYCAPI
@testable import WXYCDJ

@Suite("Device-auth universal link")
@MainActor
struct DeviceAuthDeepLinkTests {
    nonisolated private static let link = "https://dj.wxyc.org/device-auth?user_code=ABCD-1234"

    /// The activity iOS delivers for a universal link.
    private static func webActivity(_ urlString: String) throws -> NSUserActivity {
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = try #require(URL(string: urlString))
        return activity
    }

    private static func makeDeps(analytics: any Analytics = NoOpAnalytics()) -> (AppDependencies, URL) {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "device-auth-deeplink-\(UUID().uuidString).sqlite")
        return (AppDependencies(catalogStoreURL: url, analytics: analytics), url)
    }

    private static func cleanup(_ url: URL) {
        let base = url.path(percentEncoded: false)
        try? FileManager.default.removeItem(at: url)
        for suffix in ["-journal", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(filePath: base + suffix))
        }
    }

    // MARK: - Activity routing

    /// A fresh `AppDependencies` is not signed in, so a routed link parks: what
    /// lands in `pending` is exactly what the activity was routed to.
    @Test("A browsing-web activity routes by its URL", arguments: [
        (link, DeepLinkRequest.deviceAuth(userCode: "ABCD-1234")),
        ("https://dj.wxyc.org/device-auth", nil),
        ("https://dj.wxyc.org/device-auth?user_code=", nil),
        ("https://dj.wxyc.org/login?user_code=ABCD-1234", nil),
        ("https://example.org/device-auth?user_code=ABCD-1234", nil),
    ] as [(String, DeepLinkRequest?)])
    func browsingWebActivityRoutesByURL(urlString: String, expected: DeepLinkRequest?) async throws {
        let deps = AppDependencies(catalogStoreURL: nil)

        await deps.handleUserActivity(try Self.webActivity(urlString))

        #expect(deps.router.pending == expected)
        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.deepLink == nil)
    }

    @Test func aBrowsingWebActivityWithNoURLIsIgnored() async {
        let deps = AppDependencies(catalogStoreURL: nil)
        await deps.handleUserActivity(NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb))
        #expect(deps.router.pending == nil)
    }

    /// The scene delegate now sends every activity through
    /// `handleUserActivity`; a Spotlight continuation still reaches the album path.
    @Test func aSpotlightActivityStillRoutesToItsAlbum() async {
        let deps = AppDependencies(catalogStoreURL: nil)
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: "album.100"]

        await deps.handleUserActivity(activity)

        #expect(deps.router.pending == DeepLinkRequest(albumID: 100, source: .spotlight))
    }

    // MARK: - Park and replay

    @Test func aLinkWhileSignedOutParksAndReplaysOnSignIn() async throws {
        let analytics = SpyAnalytics()
        let (deps, url) = Self.makeDeps(analytics: analytics)
        defer { Self.cleanup(url) }

        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: false)
        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.pending == .deviceAuth(userCode: "ABCD-1234"))

        await deps.handleAuthChange(wasSignedIn: false, isSignedIn: true)

        #expect(deps.router.deviceAuth == PresentedDeviceAuth(userCode: "ABCD-1234"))
        #expect(deps.router.pending == nil)
        #expect(deps.router.deepLink == nil)
        let capture = try #require(analytics.captures.first)
        #expect(analytics.captures.count == 1)
        #expect(capture.name == "device_auth_link_opened")
        #expect(capture.properties == ["parked": .bool(true)])
    }

    /// PR #254 review, finding 2. A device code lives five minutes on the
    /// server, so a code parked longer than that would replay after sign-in as
    /// an unexplained "Unable to Verify Code" sheet. It is dropped instead. A
    /// parked album link has no lifetime and still replays however late.
    @Test("A parked link replays after sign-in only while it can still work", arguments: [
        (DeepLinkRequest.deviceAuth(userCode: "ABCD-1234"), Duration.seconds(0), true),
        (DeepLinkRequest.deviceAuth(userCode: "ABCD-1234"), Duration.seconds(299), true),
        (DeepLinkRequest.deviceAuth(userCode: "ABCD-1234"), Duration.seconds(300), false),
        (DeepLinkRequest.deviceAuth(userCode: "ABCD-1234"), Duration.seconds(4 * 3600), false),
        (DeepLinkRequest.album(id: 100, source: .spotlight), Duration.seconds(4 * 3600), true),
    ] as [(DeepLinkRequest, Duration, Bool)])
    func aParkedLinkReplaysOnlyWhileItCanStillWork(link: DeepLinkRequest, waited: Duration, replays: Bool) async {
        let clock = ManualClock()
        let analytics = SpyAnalytics()
        let deps = AppDependencies(catalogStoreURL: nil, analytics: analytics, now: clock.reader)
        await Self.open(link, on: deps, isSignedIn: false)

        clock.advance(by: waited)
        await deps.handleAuthChange(wasSignedIn: false, isSignedIn: true)

        #expect(Self.presented(on: deps) == (replays ? link : nil))
        #expect(deps.router.pending == nil)
        #expect(analytics.captures.count == (replays ? 1 : 0))
    }

    /// The window runs from the newest park, not the first: a fresh scan while
    /// still signed out replaces the older code and restarts the clock.
    @Test func aNewerParkRestartsTheWindow() async {
        let clock = ManualClock()
        let deps = AppDependencies(catalogStoreURL: nil, now: clock.reader)
        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: false)
        clock.advance(by: .seconds(240))
        await deps.handleDeviceAuthLink(userCode: "WXYZ-9876", isSignedIn: false)
        clock.advance(by: .seconds(240))

        await deps.handleAuthChange(wasSignedIn: false, isSignedIn: true)

        #expect(deps.router.deviceAuth?.userCode == "WXYZ-9876")
    }

    @Test func aColdLaunchSignedOutResolutionKeepsTheParkForALaterSignIn() async {
        let deps = AppDependencies(catalogStoreURL: nil)
        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: false)

        await deps.handleAuthChange(wasSignedIn: false, isSignedIn: false)

        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.pending == .deviceAuth(userCode: "ABCD-1234"))
    }

    @Test func aLinkWhileSignedInPresentsTheSheetAtOnce() async throws {
        let analytics = SpyAnalytics()
        let (deps, url) = Self.makeDeps(analytics: analytics)
        defer { Self.cleanup(url) }

        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)

        #expect(deps.router.deviceAuth?.userCode == "ABCD-1234")
        #expect(analytics.captures.map(\.name) == ["device_auth_link_opened"])
        #expect(analytics.captures.first?.properties["parked"] == .bool(false))
    }

    /// A fresh signed-in link supersedes an older park of either kind.
    @Test func aSignedInLinkClearsAParkedAlbum() async {
        let deps = AppDependencies(catalogStoreURL: nil)
        await deps.handleSpotlightTap(albumID: 100, isSignedIn: false)

        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)

        #expect(deps.router.pending == nil)
        #expect(deps.router.deviceAuth?.userCode == "ABCD-1234")
    }

    /// The same QR scanned twice (or delivered twice) changes nothing.
    @Test func theSameCodeAgainIsANoOp() async {
        let analytics = SpyAnalytics()
        let deps = AppDependencies(catalogStoreURL: nil, analytics: analytics)

        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)
        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)

        #expect(deps.router.deviceAuth?.userCode == "ABCD-1234")
        #expect(analytics.captures.count == 1)
    }

    /// A fresh QR while the sheet is up replaces it: `sheet(item:)` dismisses
    /// and re-presents when the identity changes, as the album cover does.
    @Test func aDifferentCodeReplacesTheSheet() async {
        let deps = AppDependencies(catalogStoreURL: nil)

        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)
        await deps.handleDeviceAuthLink(userCode: "WXYZ-9876", isSignedIn: true)

        #expect(deps.router.deviceAuth?.userCode == "WXYZ-9876")
        #expect(deps.router.dismissal == nil)
    }

    // MARK: - Sign-out

    @Test func signOutTearsDownTheSheetAndThePark() async {
        let deps = AppDependencies(catalogStoreURL: nil)
        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)

        await deps.handleAuthChange(wasSignedIn: true, isSignedIn: false)

        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.pending == nil)
        #expect(deps.router.dismissal == nil)
    }

    // MARK: - One deep-link surface at a time

    /// The review's stuck state (PR #254, finding 1). A router item that is set
    /// does not mean SwiftUI presented it: a view below `RootView` that is
    /// already presenting (the in-app scanner's sheet, a Bin alert) makes it
    /// drop `RootView`'s presentation, and then no `onDismiss` ever comes. Here
    /// nothing reports the surface on screen, so a link of the other kind must
    /// present at once rather than wait on a dismissal that will never end,
    /// and every later link must still present.
    @Test("A link of the other kind over a surface that never appeared presents at once", arguments: [
        DeepLinkRequest.deviceAuth(userCode: "ABCD-1234"),
        DeepLinkRequest.album(id: 100, source: .spotlight),
    ])
    func aLinkOverASurfaceThatNeverAppearedPresentsAtOnce(first: DeepLinkRequest) async throws {
        let (deps, url) = Self.makeDeps()
        defer { Self.cleanup(url) }
        await Self.open(first, on: deps)
        let second: DeepLinkRequest = switch first {
        case .deviceAuth: .album(id: 200, source: .listenerApp)
        case .album: .deviceAuth(userCode: "WXYZ-9876")
        }

        await Self.open(second, on: deps)

        #expect(deps.router.dismissal == nil)
        #expect(Self.presented(on: deps) == second)

        // And the router is not stuck: a third link, of the first kind, presents too.
        let third: DeepLinkRequest = switch first {
        case .deviceAuth: .deviceAuth(userCode: "QRST-5555")
        case .album: .album(id: 300, source: .spotlight)
        }
        await Self.open(third, on: deps)

        #expect(deps.router.dismissal == nil)
        #expect(Self.presented(on: deps) == third)
    }

    /// A surface that disappeared is no longer on screen, so a later link of
    /// the other kind does not wait on it; one that is still on screen keeps
    /// the report when an older surface's late `onDisappear` arrives.
    @Test func onlyTheSurfaceThatAppearedIsOnScreen() {
        let deps = AppDependencies(catalogStoreURL: nil)

        deps.deepLinkSurfaceDidAppear(.album(id: 200))
        deps.deepLinkSurfaceDidDisappear(.album(id: 100))
        #expect(deps.router.onScreen == .album(id: 200))

        deps.deepLinkSurfaceDidDisappear(.album(id: 200))
        #expect(deps.router.onScreen == nil)
    }

    /// The recovery half of finding 1. A surface SwiftUI dropped leaves its
    /// item set, so the same link again matched it and did nothing. Every
    /// link source takes the DJ out of the app (the Camera app, Spotlight, the
    /// listener app), so leaving clears an item that never appeared, and the
    /// rescan presents. One that is on screen is kept.
    @Test("Going to the background drops only a surface that never appeared", arguments: [
        (DeepLinkRequest.deviceAuth(userCode: "ABCD-1234"), false),
        (DeepLinkRequest.deviceAuth(userCode: "ABCD-1234"), true),
        (DeepLinkRequest.album(id: 100, source: .spotlight), false),
        (DeepLinkRequest.album(id: 100, source: .spotlight), true),
    ] as [(DeepLinkRequest, Bool)])
    func goingToTheBackgroundDropsOnlyASurfaceThatNeverAppeared(link: DeepLinkRequest, appeared: Bool) async throws {
        let analytics = SpyAnalytics()
        let (deps, url) = Self.makeDeps(analytics: analytics)
        defer { Self.cleanup(url) }
        await Self.open(link, on: deps)
        if appeared {
            deps.deepLinkSurfaceDidAppear(Self.surface(for: link))
        }

        deps.dropDeepLinkSurfacesThatNeverAppeared()

        #expect(Self.presented(on: deps) == (appeared ? link : nil))

        // The rescan: presented again (and counted) only if it had been dropped.
        await Self.open(link, on: deps)
        #expect(Self.presented(on: deps) == link)
        #expect(analytics.captures.count == (appeared ? 1 : 2))
    }

    private static func surface(for request: DeepLinkRequest) -> DeepLinkSurface {
        switch request {
        case .album(let id, _): .album(id: id)
        case .deviceAuth(let userCode): .deviceAuth(userCode: userCode)
        }
    }

    /// Open `request` as a link of its kind, signed in unless told otherwise.
    private static func open(_ request: DeepLinkRequest, on deps: AppDependencies, isSignedIn: Bool = true) async {
        switch request {
        case .album(let id, let source):
            await deps.handleDeepLink(albumID: id, isSignedIn: isSignedIn, source: source)
        case .deviceAuth(let userCode):
            await deps.handleDeviceAuthLink(userCode: userCode, isSignedIn: isSignedIn)
        }
    }

    /// The one surface the router asks `RootView` to present, as a request, or
    /// `nil` when it asks for none (or, wrongly, for both).
    private static func presented(on deps: AppDependencies) -> DeepLinkRequest? {
        switch (deps.router.deepLink, deps.router.deviceAuth) {
        case (let album?, nil): .album(id: album.id, source: album.source)
        case (nil, let sheet?): .deviceAuth(userCode: sheet.userCode)
        default: nil
        }
    }

    /// RootView can present one surface at a time, so a sign-in link over an
    /// album cover that is on screen closes the cover and opens the sheet from
    /// its `onDismiss`. The cover reported itself on screen, so that
    /// `onDismiss` is certain to come.
    @Test func aLinkOverAnOpenAlbumCoverWaitsForTheCoverToClose() async throws {
        let analytics = SpyAnalytics()
        let (deps, url) = Self.makeDeps(analytics: analytics)
        defer { Self.cleanup(url) }
        await deps.handleSpotlightTap(albumID: 100, isSignedIn: true)
        deps.deepLinkSurfaceDidAppear(.album(id: 100))

        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)

        #expect(deps.router.deepLink == nil)
        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.dismissal?.next == .deviceAuth(userCode: "ABCD-1234"))

        await deps.deepLinkCoverDidDismiss()

        #expect(deps.router.deviceAuth?.userCode == "ABCD-1234")
        #expect(deps.router.dismissal == nil)
        #expect(analytics.captures.map(\.name) == ["spotlight_deeplink_opened", "device_auth_link_opened"])
    }

    /// The reverse: an album link over the sheet on screen closes the sheet first.
    @Test func anAlbumLinkOverTheOpenSheetWaitsForTheSheetToClose() async throws {
        let (deps, url) = Self.makeDeps()
        defer { Self.cleanup(url) }
        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)
        deps.deepLinkSurfaceDidAppear(.deviceAuth(userCode: "ABCD-1234"))

        await deps.handleDeepLink(albumID: 100, isSignedIn: true, source: .listenerApp)

        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.deepLink == nil)
        #expect(deps.router.dismissal?.next == DeepLinkRequest(albumID: 100, source: .listenerApp))

        await deps.deepLinkCoverDidDismiss()

        #expect(deps.router.deepLink?.id == 100)
        #expect(deps.router.deepLink?.source == .listenerApp)
    }

    /// The DJ's own dismissal of the sheet (swipe, Close, Reject) holds a link
    /// that arrives during the animation, exactly as the cover's Close does.
    @Test func aLinkDuringTheDJsSheetDismissalIsHeldUntilItEnds() async {
        let deps = AppDependencies(catalogStoreURL: nil)
        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)

        deps.closeDeviceAuthSheet()
        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.dismissal == CoverDismissal())

        await deps.handleDeviceAuthLink(userCode: "WXYZ-9876", isSignedIn: true)
        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.dismissal?.next == .deviceAuth(userCode: "WXYZ-9876"))

        await deps.deepLinkCoverDidDismiss()
        #expect(deps.router.deviceAuth?.userCode == "WXYZ-9876")
    }

    /// Closing the sheet with nothing held leaves nothing behind.
    @Test func closingTheSheetWithNothingHeldEndsCleanly() async {
        let deps = AppDependencies(catalogStoreURL: nil)
        await deps.handleDeviceAuthLink(userCode: "ABCD-1234", isSignedIn: true)

        deps.closeDeviceAuthSheet()
        await deps.deepLinkCoverDidDismiss()

        #expect(deps.router.deviceAuth == nil)
        #expect(deps.router.deepLink == nil)
        #expect(deps.router.dismissal == nil)
    }
}

@Suite("Device-auth link analytics vocabulary")
struct DeviceAuthLinkVocabularyTests {
    /// A name of its own, distinct from every dj-site event in the shared
    /// project, and no property but `parked`: the user code is never sent.
    @Test func eventNameAndPropertiesArePinned() {
        let event = DeviceAuthLinkOpenedEvent(parked: true)
        #expect(DeviceAuthLinkOpenedEvent.name == "device_auth_link_opened")
        #expect(event.properties == ["parked": .bool(true)])
    }
}
