//
//  RootView.swift
//  WXYCDJ
//
//  Auth gate. Observes AuthService.state and shows LoginView or MainView. Also
//  hosts the deep-link surfaces: the browser sign-in sheet a device-auth
//  universal link opens (issue #253), and the Spotlight one (issue #19 step 7): the
//  CSSearchableItemActionType continuation, the auth-replay drain, and the
//  fullScreenCover live here so they're active in every auth state — including
//  the cold-launch spinner, when a tap can arrive mid-restoreSession().
//
//  Created by Jake on 5/14/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import CoreSpotlight
import SwiftUI
import WXYCAPI

struct RootView: View {
    @Environment(AppDependencies.self) private var deps
    @Environment(AuthService.self) private var auth
    @Environment(Router.self) private var router
    @Environment(ConnectivityMonitor.self) private var connectivity

    /// The Reject toast for a sign-in sheet a device-auth link opened (issue
    /// #253). The in-app scanner's sheet reports to `SearchView`'s own toast;
    /// this one is presented here, so it reports here.
    @State private var toastMessage: String?
    @State private var toastKind: String = "ok"

    var body: some View {
        Group {
            switch auth.state {
            case .unknown, .signingIn:
                ProgressView()
                    .progressViewStyle(.circular)
            case .signedOut:
                LoginView()
            case .signedIn:
                MainView()
            }
        }
        // Offline banner (issue #56): overlays the primary screens while offline
        // and auto-hides when ConnectivityMonitor flips back online. The banner
        // renders nothing when online, so the inset reserves no space. Hoisted
        // onto the always-mounted Group so it's live in every auth state.
        .safeAreaInset(edge: .top, spacing: 0) {
            OfflineBanner()
        }
        // A Spotlight tap delivers an NSUserActivity carrying the item's
        // "album.<id>" identifier; handleSpotlightContinuation parses it and
        // either presents immediately (signed in) or stashes for replay.
        //
        // NOTE: this view-level modifier is a FALLBACK; `SceneDelegate` is the
        // primary delivery. Since #192 fixed the scene delegate's lookup, both
        // fire for a warm tap. That is absorbed: present() ignores a same-source
        // repeat of the album showing, and its token latch collapses two
        // concurrent presents into one. Kept until Spotlight through the scene
        // delegate is confirmed on a device, then it can be removed.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            Task { await deps.handleSpotlightContinuation(activity) }
        }
        // Reconcile the deep link with every auth transition (old → new). On the
        // flip to signed-in (cold-launch resolve or a fresh sign-in) a parked tap
        // replays into the cover; on a genuine sign-out (was signed in, now not)
        // the cover is torn down so a detail can't strand over LoginView; a
        // cold-launch .unknown → .signedOut keeps the park for a later sign-in.
        // The old/new flags are why this needs both values, not just the new one.
        // Do NOT collapse this to a one-shot keyed on the first signed-in — that
        // reintroduces the race where a tap arriving mid-restoreSession() is
        // dropped. (A routine JWT refresh does NOT fire this: AuthService.refreshJWT
        // updates only the cached token, never `state`, so .signedIn keeps its
        // original payload and stays Equatable-equal.)
        .onChange(of: auth.state) { oldState, newState in
            Task {
                await deps.handleAuthChange(
                    wasSignedIn: oldState.isSignedIn,
                    isSignedIn: newState.isSignedIn
                )
            }
        }
        // Issue #108's two connectivity events. Deliberately sourced from
        // this onChange, not ConnectivityMonitor.reconnects: that stream is a
        // single-consumer AsyncStream issue #61's queued-bin flush is
        // documented to claim, and there is no offline-edge stream at all —
        // this needs both edges and must not race a future #61 consumer for
        // the online one. ConnectivityTransition.classify is the pure
        // decision (unit-tested independent of this otherwise-untestable
        // SwiftUI wiring, the same carve-out AlbumDetailView's four events
        // have — see CLAUDE.md's Telemetry section).
        .onChange(of: connectivity.isOnline) { wasOnline, isOnline in
            guard let transition = ConnectivityTransition.classify(wasOnline: wasOnline, isOnline: isOnline) else { return }
            deps.analytics.capture(transition.event)
        }
        // The deep-linked detail lives in its own cover (own NavigationStack),
        // never on the Search/Bin tab stacks — so dismissing returns the DJ to
        // the exact tab + scroll position they left.
        //
        // A link for a different album while the cover is up swaps it (issue
        // #126): `AppDependencies.present` writes the new route over the old
        // one, and `fullScreenCover(item:)` dismisses and re-presents when the
        // item's identity changes. The binding's setter is the one place the
        // DJ's Close is visible: SwiftUI writes `nil` back only when dismissing
        // a presented cover, so `closeDeepLinkCover()` marks a dismissal in
        // progress and a link arriving during the animation waits for
        // `onDismiss` instead of presenting into it.
        .fullScreenCover(item: Binding(
            get: { router.deepLink },
            set: { newValue in
                if let newValue {
                    router.deepLink = newValue
                } else {
                    deps.closeDeepLinkCover()
                }
            }
        ), onDismiss: {
            Task { await deps.deepLinkCoverDidDismiss() }
        }) { deepLink in
            // fullScreenCover content is hosted in a separate presentation
            // context that does NOT inherit the presenter's
            // .environment(_:)-injected @Observable objects. Re-inject the SAME
            // trio WXYCDJApp injects at the root (one shared helper, so the two
            // sites can't drift) — the shared AlbumDetailView then runs under an
            // identical environment whether reached here or pushed onto a tab
            // stack, so a future auth/router read can't crash only on this path.
            DeepLinkAlbumCover(deepLink: deepLink)
                .wxycAppEnvironment(deps)
                // Report what SwiftUI really presented: a set `deepLink` is
                // only a request, and a dropped one sends no `onDismiss`.
                .onAppear { deps.deepLinkSurfaceDidAppear(.album(id: deepLink.id)) }
                .onDisappear { deps.deepLinkSurfaceDidDisappear(.album(id: deepLink.id)) }
        }
        // The browser sign-in sheet a dj.wxyc.org/device-auth universal link
        // opens (issue #253): the same DeviceAuthView the in-app scanner
        // presents from SearchView, handed the already-parsed code instead of
        // a scan. Presented here, not from SearchView, so it is reachable from
        // either tab and on cold launch. It follows the cover's pattern: the
        // binding's nil write-back is the DJ's dismissal, and onDismiss
        // presents any link held behind it. `AppDependencies` never sets this
        // and the cover at once, since one view can present one at a time.
        // Both contents report `onAppear`/`onDisappear`, so a link of the other
        // kind waits for an `onDismiss` only when one is certain to come.
        .sheet(item: Binding(
            get: { router.deviceAuth },
            set: { newValue in
                if let newValue {
                    router.deviceAuth = newValue
                } else {
                    deps.closeDeviceAuthSheet()
                }
            }
        ), onDismiss: {
            Task { await deps.deepLinkCoverDidDismiss() }
        }) { request in
            DeviceAuthView(
                scannedCode: .constant(request.userCode),
                onDismissWithToast: { text, kind in
                    showToast(text, kind: kind)
                }
            )
            .presentationDetents([.fraction(0.68)])
            .presentationDragIndicator(.visible)
            .wxycAppEnvironment(deps)
            .onAppear { deps.deepLinkSurfaceDidAppear(.deviceAuth(userCode: request.userCode)) }
            .onDisappear { deps.deepLinkSurfaceDidDisappear(.deviceAuth(userCode: request.userCode)) }
        }
        .overlay(alignment: .bottom) {
            if let toastMessage {
                ToastBanner(message: toastMessage, kind: toastKind)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// Show the link path's Reject toast for 2.5 s, as `SearchView` does for
    /// the scanner path.
    private func showToast(_ text: String, kind: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            toastMessage = text
            toastKind = kind
        }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(.easeOut(duration: 0.25)) {
                toastMessage = nil
            }
        }
    }
}
