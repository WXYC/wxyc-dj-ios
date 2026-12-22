//
//  Router.swift
//  WXYCDJ
//
//  Deep-link state for the Spotlight tap-through (issue #19 step 7), the
//  listener-app link (issue #186), and the device-auth universal link (issue
//  #253). Owned by AppDependencies, injected via .environment, and read by
//  RootView, which binds a fullScreenCover to `deepLink` and a sheet to
//  `deviceAuth`, replays `pending` once auth resolves to .signedIn, and
//  presents a link held during a dismissal from the surface's onDismiss
//  (`dismissal`, issue #126). Album links carry their source (issue #185), so
//  the cover and the analytics event can name where the link came from.
//
//  Created by Jake on 6/23/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Observation

/// Where a deep link came from. Threaded from the entry point, through the
/// park and a link held during a Close, to the presentation, so `DeepLinkAlbumCover` and
/// `present`'s analytics event name the right source rather than assuming one.
/// Every consumer switches over it with no `default:`, so a new source is a
/// compile-time decision at each.
enum DeepLinkSource: Equatable, Sendable {
    /// A home-screen Spotlight tap (issue #19 step 7).
    case spotlight
    /// A `wxycdj://album/<id>` link, opened by the listener app's "Open in
    /// WXYC DJ" button (issue #186).
    case listenerApp
}

/// What a deep link asked the app to show. The type of both ``Router/pending``
/// and a link held in ``Router/dismissal``: the two *slots* stay separate (one
/// is replayed on sign-in, the other when a closing surface finishes), only the
/// shape is shared — hence a name that says neither.
///
/// One case per kind of link (issue #253 added the second), so the park, the
/// hold behind a closing surface, and the replay are written once for every
/// kind. Every consumer switches over it with no `default:`, as with
/// ``DeepLinkSource``, so a third kind is a compile-time decision at each.
enum DeepLinkRequest: Equatable, Sendable {
    /// An album's detail, from a Spotlight tap or a listener-app link. Only
    /// album links carry a ``DeepLinkSource``: it names the detail view's
    /// origin and the opened event, neither of which a sign-in request has.
    case album(id: Int, source: DeepLinkSource)
    /// The browser sign-in approve/reject sheet for a `user_code`, from a
    /// `https://dj.wxyc.org/device-auth?user_code=…` universal link (issue #253).
    case deviceAuth(userCode: String)

    /// An album request; the spelling every album entry point and test uses.
    init(albumID: Int, source: DeepLinkSource) {
        self = .album(id: albumID, source: source)
    }

    /// The album this request asks for, or `nil` for a device-auth request.
    var albumID: Int? {
        switch self {
        case .album(let id, _): id
        case .deviceAuth: nil
        }
    }
}

/// The route on screen in RootView's deep-link cover, plus the source that
/// opened it. The source lives here rather than on ``AlbumRoute`` because
/// `AlbumRoute` is also the Search/Bin `NavigationStack` path value, where a
/// presentation source means nothing. Identity is the album id, as the cover's
/// `fullScreenCover(item:)` binding needs.
struct PresentedDeepLink: Identifiable {
    let route: AlbumRoute
    let source: DeepLinkSource
    var id: Int { route.id }
}

/// The browser sign-in sheet on screen in RootView, opened by a device-auth
/// link (issue #253). Identity is the code, as the sheet's `sheet(item:)`
/// binding needs: a different code dismisses and re-presents the sheet.
struct PresentedDeviceAuth: Identifiable, Equatable, Sendable {
    let userCode: String
    var id: String { userCode }
}

/// A deep-link surface, named by the identity its `item:` presentation uses:
/// the album id for the cover, the code for the sign-in sheet. The type of
/// ``Router/onScreen``.
enum DeepLinkSurface: Equatable, Sendable {
    /// The album cover for this album.
    case album(id: Int)
    /// The browser sign-in sheet for this code.
    case deviceAuth(userCode: String)
}

/// A deep-link surface going away, from the moment it is told to go until
/// SwiftUI's `onDismiss` reports it gone: the DJ's Close of the album cover,
/// the DJ's dismissal of the sign-in sheet, or the app closing a surface that
/// is on screen to open the other (RootView presents one at a time). `next` is a link that
/// arrived in that window, held so it isn't presented into a surface that is
/// animating out.
struct CoverDismissal: Equatable, Sendable {
    var next: DeepLinkRequest?
    /// Whether `next` was a parked replay, so the event it records keeps
    /// `parked: true` when the dismissal presents it.
    var nextParked = false
}

/// Holds the one in-flight deep link. Five slots:
///
/// - ``deepLink`` is the resolved route (and its source) currently presented in RootView's
///   `fullScreenCover`. Setting it presents the album's detail in its own
///   `NavigationStack`; the cover's Close button (and `dismiss`) clears it back
///   to `nil`, returning the DJ to the exact tab + scroll position they left.
/// - ``pending`` is the parked request from a link that arrived while signed out
///   or mid-`restoreSession()`. RootView drains it into ``deepLink`` (with a
///   local-clone `fallback` lookup) the moment auth flips to `.signedIn`.
/// - ``dismissal`` is set while a surface is animating out (issue #126), and
///   holds a link that arrived meanwhile for the surface's `onDismiss` to
///   present. Two things set it: the DJ's own dismissal of the cover or the
///   sheet, and a link of the *other* kind arriving while one is
///   ``onScreen`` (issue #253), which closes it so the new one can present
///   from its `onDismiss`. Never a same-kind swap, a sign-out, or a surface
///   that is set but not on screen, so it is set only for a surface that was
///   on screen and whose `onDismiss` is therefore guaranteed to fire and
///   clear it. A same-kind swap needs no slot: writing a different value
///   into ``deepLink`` or ``deviceAuth`` makes the `item:` presentation
///   dismiss the old one and present the new one.
/// - ``deviceAuth`` is the browser sign-in sheet a device-auth link opened
///   (issue #253). It is the second presented surface beside ``deepLink``;
///   the park and the hold are shared, since ``DeepLinkRequest`` carries both
///   kinds. At most one of the two is set: RootView can present only one
///   surface at a time, so switching kinds closes the other first.
/// - ``onScreen`` is the surface SwiftUI actually showed, reported by the
///   presented content's `onAppear` and `onDisappear`. A set ``deepLink`` or
///   ``deviceAuth`` is only a request: a view below RootView that is already
///   presenting (the in-app scanner's sheet, a Bin alert) makes SwiftUI drop
///   RootView's presentation, and then no `onDismiss` ever comes. Waiting on
///   one there stranded ``dismissal``, and every later link with it (PR #254
///   review). So a link of the other kind waits only on a surface that is on
///   screen, and replaces one that never appeared at once.
///
/// State only — the clone lookup that turns a `pending` id into a `deepLink`
/// route lives on ``AppDependencies`` (it owns the catalog store). `@MainActor`
/// so SwiftUI observes it directly.
@MainActor
@Observable
final class Router {
    /// The resolved deep-link route bound to RootView's `fullScreenCover`. `nil`
    /// when nothing is presented.
    var deepLink: PresentedDeepLink?

    /// A request parked from a link that landed before sign-in
    /// resolved. Drained into ``deepLink`` on the flip to `.signedIn`; `nil`
    /// once replayed (or when the tap was handled immediately).
    var pending: DeepLinkRequest?

    /// The browser sign-in sheet bound to RootView's `sheet(item:)`, opened by a
    /// device-auth link (issue #253). `nil` when it isn't presented.
    var deviceAuth: PresentedDeviceAuth?

    /// A surface's dismissal in progress, and any link held behind it (issue
    /// #126). `nil` when nothing is animating out.
    var dismissal: CoverDismissal?

    /// The deep-link surface SwiftUI is showing, as its presented content
    /// reported through `onAppear`, or `nil` when none appeared. Only a surface
    /// named here is certain to send an `onDismiss` when it is closed.
    var onScreen: DeepLinkSurface?
}
