//
//  AppDependencies.swift
//  WXYCDJ
//
//  Single composition root for the app: picks a WXYCAPIConfiguration
//  (production by default; localhost override via Info.plist), wires the
//  AuthService and APIClient, the on-device catalog clone + Spotlight indexer +
//  shared CatalogRefreshService (issue #19), and is injected through the SwiftUI
//  environment.
//
//  Created by Jake on 5/14/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import AVFoundation
import Foundation
import MediaPlayer
import Observation
import OSLog
import WXYCAPI

private let configLog = Logger(subsystem: "org.wxyc.dj", category: "config")
private let deepLinkLog = Logger(subsystem: "org.wxyc.dj", category: "deeplink")

@MainActor
@Observable
final class AppDependencies {
    let configuration: WXYCAPIConfiguration
    let authService: AuthService
    let api: APIClient
    /// App-wide online/offline signal (issue #56), corrected by real transport
    /// outcomes from both the ``APIClient`` hook and the ``AuthService`` hook
    /// (issue #71 — so a JWT-refresh-leg failure that never reaches `APIClient`
    /// still latches offline). Started against the live `NWPathMonitor` from
    /// ``startConnectivityMonitoring()`` at launch; left unstarted (optimistically
    /// online) in unit tests.
    let connectivity: ConnectivityMonitor
    /// Human-readable "last synced" timestamp for the offline banner (issue #56),
    /// derived from the catalog watermark (``CatalogStore/lastModified()``) at the
    /// end of ``refreshCatalog()``. `nil` until the first successful clone — the
    /// banner shows a "Never synced" placeholder. Kept here (not in the banner
    /// body) so the async watermark read stays off the view.
    private(set) var lastCatalogSyncText: String?
    /// The id-keyed on-device catalog clone (issue #19). `nil` only if the
    /// SQLite store couldn't be opened (disk unwritable) — the app degrades to
    /// in-app-only search rather than crashing. The Spotlight deep-link (step 7)
    /// reads it for an O(1) id→row `fallback` lookup.
    let catalogStore: (any CatalogStore)?
    /// The per-DJ bin snapshot store (issue #60). Its **own** SQLite DB + actor,
    /// deliberately independent of ``catalogStore`` so a bin read never queues
    /// behind a multi-second catalog replace. `nil` only if the SQLite store
    /// couldn't be opened — the bin then degrades to online-only.
    let binStore: (any BinStore)?
    /// Online-first / offline-fallback library search router (issue #58). Reads
    /// ``connectivity`` to decide server-vs-local per request and searches the
    /// ``catalogStore`` FTS index when offline or when the request fails.
    /// Constructed once over the shared API client, store, and monitor; handed to
    /// each ``SearchViewModel``.
    let librarySearch: LibrarySearch
    /// The single shared refresh service the foreground path and both background
    /// tasks drive. **Exactly one instance** app-wide: its actor serializes all
    /// index touches (refreshes + the issue-#44 lazy thumbnail upserts) through one
    /// chain, which is what keeps `RealSearchableIndex`'s `@unchecked Sendable` sound
    /// (no two Spotlight batches open at once). `nil` when ``catalogStore`` is.
    let catalogRefreshService: CatalogRefreshService?
    /// The app's error-reporting seam (issue #106). Defaults to
    /// ``NoOpErrorReporter`` on both test-facing initializers below
    /// (``init(catalogStoreURL:binStoreURL:reporter:)`` and
    /// ``init(catalogStore:reporter:)``) so unit tests -- including the
    /// store-open degrade tests just below, which exercise exactly the paths
    /// a capture site lives on -- never fire a real Sentry event. Only
    /// ``init()``, whose sole caller is `AppDelegate`, passes a real
    /// ``CompositeErrorReporter`` (Sentry and PostHog, issue #233) explicitly.
    let errorReporter: any ErrorReporter
    /// The app's product-analytics seam (issue #108). Same default-to-no-op
    /// discipline as ``errorReporter`` -- both test-facing initializers below
    /// default to ``NoOpAnalytics`` so unit tests never fire a real PostHog
    /// event; only ``init()``, whose sole caller is `AppDelegate`, passes a
    /// real ``PostHogAnalytics`` explicitly.
    let analytics: any Analytics
    /// Digital-archive playback state (issue #144): the queue, the transport,
    /// rendition selection, and the manifest-expiry / media-403 policies.
    /// Owned here and injected through ``View/wxycAppEnvironment(_:)`` beside
    /// the other app-wide observables.
    ///
    /// Wired over the real ``AVQueuePlayerEngine`` (issue #145) at the one
    /// production call site, ``init()``. Both test-facing initializers below
    /// take `engine: any PlaybackEngine` defaulted to ``InertPlaybackEngine``
    /// instead -- the same defaulted-to-inert convention `audioSession`,
    /// `nowPlaying`, `reporter`, and `analytics` already follow here, so a
    /// test constructing `AppDependencies` for unrelated (catalog/bin)
    /// coverage never stands up a real `AVQueuePlayer`, and never writes to
    /// the process-wide `MPNowPlayingInfoCenter`.
    let playbackController: PlaybackController
    /// Deep-link state for Spotlight taps and listener-app links (issues #19,
    /// #186), injected via `.environment` and bound to RootView's
    /// `fullScreenCover`. The resolution that turns a linked album id into a
    /// route lives here — on ``handleDeepLink(albumID:isSignedIn:source:)`` /
    /// ``handleAuthChange(wasSignedIn:isSignedIn:)`` — because the `fallback`
    /// lookup needs ``catalogStore``.
    let router = Router()
    /// Monotonic generation for ``present(_:parked:)``'s most-recent-wins latch,
    /// so a stale parked drain can't clobber a freshly-tapped album when their
    /// clone lookups race across the `await`.
    private var presentationToken = 0
    /// When ``Router/pending`` was last parked, read off ``now``, so a parked
    /// device-auth code too old to work is dropped instead of replayed.
    private var pendingParkedAt: ContinuousClock.Instant?
    /// The monotonic clock the device-auth park window is measured on.
    /// Injected so tests advance a manual clock instead of sleeping.
    /// `ContinuousClock` keeps running while the device sleeps, as the
    /// server's expiry does.
    private let now: @Sendable () -> ContinuousClock.Instant

    /// How long a device-auth link parked while signed out stays worth
    /// replaying after sign-in. Backend-Service issues device codes with
    /// `expiresIn: '5min'` (`deviceAuthorization({ … })` in
    /// `shared/authentication/src/auth.definition.ts`), and the QR was shown
    /// before it was scanned, so a code parked this long has certainly
    /// expired. Replaying it would open an unexplained "Unable to Verify Code"
    /// sheet. Album links have no lifetime and are not bounded.
    static let parkedDeviceAuthLifetime: Duration = .seconds(5 * 60)

    convenience init() {
        // Built once and shared: the coordinator wants the same reporter the
        // rest of the graph gets, and this is the **only** place in the app
        // that names either process-wide media singleton --
        // `AVAudioSession.sharedInstance()` (issue #144 review) and
        // `MPNowPlayingInfoCenter.default()` (issue #145 review). Neither
        // `AudioSessionCoordinator.init(session:)` nor
        // `NowPlayingInfoCenterManager.init(infoCenter:)` defaults its
        // parameter, so no test path can reach the real one by omission.
        let reporter = Self.makeProductionErrorReporter()
        self.init(
            catalogStoreURL: Self.defaultCatalogStoreURL(),
            binStoreURL: Self.defaultBinStoreURL(),
            reporter: reporter,
            analytics: PostHogAnalytics(),
            audioSession: AudioSessionCoordinator(session: AVAudioSession.sharedInstance(), reporter: reporter),
            nowPlaying: NowPlayingInfoCenterManager(infoCenter: MPNowPlayingInfoCenter.default()),
            engine: AVQueuePlayerEngine()
        )
    }

    /// The production error reporter: the Sentry + PostHog dual run (issue
    /// #233) while Sentry is phased out (Backend-Service#3393). A named
    /// factory so `ProductionErrorReporterWiringTests` can check its members
    /// without building the rest of the production graph.
    nonisolated static func makeProductionErrorReporter() -> CompositeErrorReporter {
        CompositeErrorReporter([SentryErrorReporter(), PostHogErrorReporter()])
    }

    /// Designated initializer. `catalogStoreURL` is the SQLite clone's path and
    /// `binStoreURL` the bin snapshot's path (both injected in tests; the
    /// defaults point under Application Support). A `nil` URL, or a store that
    /// fails to open, leaves that feature inert. `binStoreURL` defaults to `nil`
    /// so existing catalog-only test call sites don't open a real bin store.
    /// `reporter` defaults to ``NoOpErrorReporter`` -- see ``errorReporter``'s
    /// doc comment for why only ``init()`` overrides it. `analytics` defaults
    /// to ``NoOpAnalytics`` for the identical reason (see ``analytics``'s doc
    /// comment). `audioSession` and `nowPlaying` default to `nil` on the same
    /// principle: the inert value is the default, and `PlaybackController`
    /// treats a `nil` coordinator as "no session to manage" and a `nil` Now
    /// Playing manager as "nothing to mirror", so no test path stands the
    /// process-wide `AVAudioSession` or `MPNowPlayingInfoCenter` up by
    /// omission. `now` is the clock the parked device-auth window is measured
    /// on (``parkedDeviceAuthLifetime``); tests pass a manual one.
    init(
        catalogStoreURL: URL?,
        binStoreURL: URL? = nil,
        reporter: any ErrorReporter = NoOpErrorReporter(),
        analytics: any Analytics = NoOpAnalytics(),
        audioSession: AudioSessionCoordinator? = nil,
        nowPlaying: NowPlayingInfoCenterManager? = nil,
        engine: any PlaybackEngine = InertPlaybackEngine(),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.errorReporter = reporter
        self.analytics = analytics
        self.now = now
        let connectivity = ConnectivityMonitor()
        self.connectivity = connectivity
        let (configuration, authService, api) = Self.makeCore(onOutcome: Self.outcomeHandler(for: connectivity))
        self.configuration = configuration
        self.authService = authService
        self.api = api

        // Catalog clone + Spotlight index. Store construction can fail (disk
        // unwritable); degrade to no catalog features rather than crash. One
        // CatalogRefreshService wraps the store + a live named CSSearchableIndex.
        if let catalogStoreURL {
            do {
                let store = try SQLiteCatalogStore(url: catalogStoreURL)
                self.catalogStore = store
                // The on-device Spotlight thumbnail cache (issue #44). nil (-> no
                // artwork feature) if the cache dir can't be located; production
                // uses URLSession.shared so it reuses the AsyncImage/URLCache the
                // in-app cover loads already populated.
                let thumbnailProvider = Self.defaultThumbnailDirectoryURL().map {
                    DiskThumbnailProvider(directory: $0)
                }
                // A fresh indexer per run (CatalogRefreshService builds one from
                // this factory) so an in-process reindex retry never reuses a
                // poisoned Core Spotlight batch.
                self.catalogRefreshService = CatalogRefreshService(
                    client: api,
                    store: store,
                    makeIndexer: { SpotlightCatalogIndexer() },
                    thumbnailProvider: thumbnailProvider
                )
            } catch {
                catalogLog.error("Catalog store unavailable at \(catalogStoreURL.path, privacy: .public): \(error.localizedDescription, privacy: .public). Falling back to in-app-only search.")
                // A silent-degrade path (issue #106): the DJ never sees this —
                // catalog features just go inert — so crash reporting is the
                // only way it's ever visible. `NSError`'s domain/code is the
                // same identity `catalogErrorDetail` builds for the os_log
                // line above; reused here as `.errorIdentity` rather than
                // re-derived a second way.
                let ns = error as NSError
                reporter.report(
                    error,
                    context: "AppDependencies.init.catalogStore",
                    extra: ["storeError": .errorIdentity(domain: ns.domain, code: ns.code)]
                )
                self.catalogStore = nil
                self.catalogRefreshService = nil
            }
        } else {
            self.catalogStore = nil
            self.catalogRefreshService = nil
        }

        // The bin snapshot store (issue #60). Opened independently of the catalog
        // store — its own DB + actor — so an offline bin read never waits behind a
        // catalog replace. Degrades to online-only (nil) if the file can't open.
        self.binStore = Self.openBinStore(at: binStoreURL, reporter: reporter)
        self.librarySearch = LibrarySearch(api: api, catalogStore: catalogStore, connectivity: connectivity)
        self.playbackController = PlaybackController(
            engine: engine,
            api: api,
            audioSession: audioSession,
            nowPlaying: nowPlaying,
            reporter: reporter
        )
    }

    /// Open the bin snapshot store at `url`, logging and degrading to `nil` on
    /// failure (disk unwritable) so the composition root never crashes.
    ///
    /// Reports the failure (issue #106): a bin-store-open failure is a silent
    /// field defect exactly like the catalog-store one above — the DJ just
    /// sees an online-only bin, with nothing on screen to say why.
    private static func openBinStore(at url: URL?, reporter: any ErrorReporter) -> (any BinStore)? {
        guard let url else { return nil }
        do {
            return try SQLiteBinStore(url: url)
        } catch {
            catalogLog.error("Bin store unavailable at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public). Falling back to online-only bin.")
            let ns = error as NSError
            reporter.report(
                error,
                context: "AppDependencies.openBinStore",
                extra: ["storeError": .errorIdentity(domain: ns.domain, code: ns.code)]
            )
            return nil
        }
    }

    /// Test seam: build the composition root around an injected catalog store,
    /// defaulting to no refresh service. The deep-link resolution path
    /// (``handleDeepLink(albumID:isSignedIn:source:)``, ``handleAuthChange``, ``present(_:parked:)``) reads
    /// only ``catalogStore``, so a unit test can supply a store whose `row(id:)`
    /// suspends on demand to drive `present`'s most-recent-wins token latch across
    /// the `await` — the one branch the sequential-await tests can't reach.
    /// `reporter` defaults to ``NoOpErrorReporter``, same rationale as the
    /// designated initializer.
    ///
    /// `catalogRefreshService` is `nil` by default (unchanged from before), but
    /// **can** be supplied — issue #106's ``refreshCatalog()``/
    /// ``handleBackgroundPoll()`` capture-site tests need to drive a real
    /// `CatalogRefreshService.refresh()`/`.poll()` failure (or `.notSignedIn`
    /// skip) without touching the network via `self.api`, which this initializer
    /// still builds from `Bundle.main` and would otherwise hit production. A test
    /// builds its own service over a `StubRequestSession`-backed `APIClient` —
    /// `refreshCatalog()`/`handleBackgroundPoll()` only ever call the injected
    /// service, never `self.api` — and hands it in here.
    init(
        catalogStore: any CatalogStore,
        catalogRefreshService: CatalogRefreshService? = nil,
        reporter: any ErrorReporter = NoOpErrorReporter(),
        analytics: any Analytics = NoOpAnalytics(),
        audioSession: AudioSessionCoordinator? = nil,
        nowPlaying: NowPlayingInfoCenterManager? = nil,
        engine: any PlaybackEngine = InertPlaybackEngine(),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.errorReporter = reporter
        self.analytics = analytics
        self.now = now
        let connectivity = ConnectivityMonitor()
        self.connectivity = connectivity
        let (configuration, authService, api) = Self.makeCore(onOutcome: Self.outcomeHandler(for: connectivity))
        self.configuration = configuration
        self.authService = authService
        self.api = api
        self.catalogStore = catalogStore
        self.catalogRefreshService = catalogRefreshService
        self.binStore = nil
        self.librarySearch = LibrarySearch(api: api, catalogStore: catalogStore, connectivity: connectivity)
        self.playbackController = PlaybackController(
            engine: engine,
            api: api,
            audioSession: audioSession,
            nowPlaying: nowPlaying,
            reporter: reporter
        )
    }

    /// Build the configuration + auth + API client shared by every initializer.
    /// `onOutcome` is the connectivity correction hook: each transport result
    /// feeds ``ConnectivityMonitor/ingest(isOnline:)``. The **same** closure is
    /// handed to both ``APIClient`` (issue #56 — data-endpoint requests) and
    /// ``AuthService`` (issue #71 — the `/auth/*` transport, incl. the JWT-refresh
    /// leg that resolves *before* `APIClient` ever calls `fire()`). Sharing one
    /// closure keeps every outcome in the monitor's single ordered `ingest` FIFO,
    /// so an auth-transport failure and a data-request outcome can't apply
    /// out-of-order and break last-write-wins.
    private static func makeCore(
        onOutcome: @escaping @Sendable (Bool) -> Void
    ) -> (WXYCAPIConfiguration, AuthService, APIClient) {
        let bundle = Bundle.main
        let configuration = resolveConfiguration(
            authString: bundle.object(forInfoDictionaryKey: "WXYCAuthBaseURL") as? String,
            apiString: bundle.object(forInfoDictionaryKey: "WXYCAPIBaseURL") as? String
        )
        let authService = AuthService(configuration: configuration, onOutcome: onOutcome)
        let api = APIClient(configuration: configuration, authService: authService, onOutcome: onOutcome)
        return (configuration, authService, api)
    }

    /// The `@Sendable` closure the WXYCAPI layer (``APIClient`` for data requests,
    /// ``AuthService`` for the `/auth/*` transport) calls with each transport
    /// result. Feeds the monitor's `nonisolated`, **ordered**
    /// ``ConnectivityMonitor/ingest(isOnline:)`` directly — no `Task { @MainActor }`
    /// wrapper, which would let two near-simultaneous outcomes (or an outcome
    /// racing a path update) apply out of submission order on the main actor and
    /// break last-write-wins. Captures the monitor (not `self`) so it can be built
    /// before the rest of the root; keeps WXYCAPI free of any MainActor coupling.
    private static func outcomeHandler(for connectivity: ConnectivityMonitor) -> @Sendable (Bool) -> Void {
        { success in connectivity.ingest(isOnline: success) }
    }

    /// Begin tracking the live network path. Called once at launch (not from the
    /// initializers) so unit tests don't spin up a real `NWPathMonitor`; until
    /// then the monitor is optimistically online and outcome-corrected only.
    func startConnectivityMonitoring() {
        connectivity.start(pathProvider: RealPathProvider())
    }

    // MARK: Catalog refresh

    /// Best-effort foreground/reindex refresh: poll → `304`/`200` → store-replace
    /// → Spotlight-reindex via the shared service. Logs the outcome. A missing or
    /// expired session (`APIError.notSignedIn`) is a **silent skip** — never an
    /// error banner, never a sign-in prompt. Called from the launch/foreground
    /// `.task`, on scene-activation, and (via the reindex BGTask) in the
    /// background.
    ///
    /// Returns whether the run was "successful" for `BGTask.setTaskCompleted`:
    /// `true` on a real refresh/304 **and** on a clean no-session skip (the task
    /// did its job; we'll retry next cycle), `false` only on a genuine error
    /// (network/decode) so iOS may reschedule sooner.
    ///
    /// `trigger` (issue #108) names which of this method's three call sites
    /// (`WXYCDJApp`'s launch `.task`, its scene-`.active` `.onChange`, and
    /// `CatalogBackgroundTasks`'s reindex handler) is calling, so
    /// `catalog_refresh_completed` can answer "do the background tasks
    /// actually run on real devices?" A fourth trigger, `.backgroundPoll`, is
    /// **not** one of this method's call sites — `handleBackgroundPoll()`
    /// below records its own `catalog_refresh_completed` for the cheap
    /// `BGAppRefreshTask` poll leg, which this method never sees (issue
    /// #118 item 3).
    ///
    /// **Required, not defaulted** -- deliberately, and for the same reason
    /// `AlbumDetailView.origin` is: every candidate default is a *real* case,
    /// so a fourth call site that forgot the argument wouldn't fail, it would
    /// silently file under whichever case the default happened to be and
    /// corrupt the exact dimension this event exists to measure. A compile
    /// error is the cheaper outcome.
    @discardableResult
    func refreshCatalog(trigger: CatalogRefreshTrigger) async -> Bool {
        guard let catalogRefreshService else {
            // Issue #118: previously silent -- a device whose SQLite store
            // never opened (`AppDependencies.init`'s degrade path) looked
            // identical, in this metric, to one that simply never refreshed.
            // `.noStore` names the structural difference: nothing was
            // attempted because there was nothing to attempt it with.
            analytics.capture(CatalogRefreshCompletedEvent.noStore(trigger: trigger))
            await updateLastCatalogSyncText()
            return true
        }
        let success: Bool
        do {
            let outcome = try await catalogRefreshService.refresh()
            catalogLog.info("Catalog refresh: \(String(describing: outcome), privacy: .public)")
            analytics.capture(CatalogRefreshCompletedEvent.from(outcome: outcome, trigger: trigger))
            success = true
        } catch APIError.notSignedIn {
            // Expected state, not a defect: a missing/expired session is a
            // silent skip everywhere else in this method too, so it is never
            // reported (issue #106) or counted as a refresh attempt (issue
            // #108) — nothing was attempted, so there's nothing to log.
            catalogLog.debug("Catalog refresh skipped: not signed in")
            success = true
        } catch APIError.offline {
            // Being offline is a supported mode (issues #58/#81), never a
            // defect (issue #106 review Fix 1) — the app has an on-device
            // catalog clone behind it. Unlike the `.notSignedIn` skip above,
            // a refresh really was attempted and genuinely failed to reach
            // the server, so `success` stays `false` exactly as the generic
            // catch below would set it, and the attempt is still counted as
            // `.failed` for analytics (issue #108) — station network health
            // is exactly the signal `offline_latch_engaged` also answers, and
            // a genuinely offline background task is real product data even
            // though it's never worth a Sentry event.
            catalogLog.debug("Catalog refresh failed: offline")
            analytics.capture(CatalogRefreshCompletedEvent.failed(trigger: trigger))
            success = false
        } catch {
            catalogLog.error("Catalog refresh failed: \(Self.catalogErrorDetail(error), privacy: .public)")
            // A Core Spotlight batch rejection (CSIndexErrorDomain -1001) or a
            // systematic decode failure surfaces here for the first time in
            // the field (issue #106) — the error object itself carries the
            // domain/code `catalogErrorDetail` renders for the log line above.
            errorReporter.report(error, context: "AppDependencies.refreshCatalog")
            analytics.capture(CatalogRefreshCompletedEvent.failed(trigger: trigger))
            success = false
        }
        // Re-derive the "last synced" line from the clone's watermark regardless
        // of outcome (a 304 leaves it unchanged; a 200 advances it).
        await updateLastCatalogSyncText()
        return success
    }

    /// Refresh ``lastCatalogSyncText`` from the catalog watermark. A `nil` store
    /// leaves it `nil`, so the banner shows "Never synced". Parsing/formatting is
    /// the pure ``formatSyncDate(_:)``.
    ///
    /// A *successful* read of a never-populated clone returns `nil` (the store
    /// reports no watermark), which correctly shows "Never synced". A read that
    /// **throws** (a transient SQLite lock / I/O error) preserves the previous
    /// value instead of wiping it — otherwise a single flaky read after a good
    /// sync would regress a live banner to "Never synced".
    private func updateLastCatalogSyncText() async {
        guard let catalogStore else {
            lastCatalogSyncText = nil
            return
        }
        do {
            let watermark = try await catalogStore.lastModified()
            lastCatalogSyncText = watermark.map(Self.formatSyncDate)
        } catch {
            catalogLog.debug("Last-synced watermark read failed; keeping previous value: \(Self.catalogErrorDetail(error), privacy: .public)")
        }
    }

    /// Format the catalog's verbatim RFC 1123 `Last-Modified` watermark
    /// ("Wed, 24 Jun 2026 12:00:00 GMT") into a locale-aware display string for
    /// the offline banner. Falls back to the raw string if it doesn't parse, so
    /// the banner always shows something concrete. `nonisolated` + pure so it's
    /// directly unit-testable.
    nonisolated static func formatSyncDate(_ rfc1123: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "GMT")
        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = parser.date(from: rfc1123) else { return rfc1123 }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Lazily cache + attach `albumID`'s Spotlight cover thumbnail (issue #44).
    /// **Foreground / user-initiated only** — call it when the DJ views an album
    /// (``AlbumDetailView``) or a search row surfaces; never from the background
    /// poll leg, which must stay a cheap conditional probe. All the work — resolve
    /// row + fetch/downscale/cache + the per-cover dedup + non-batch upsert — lives
    /// on ``CatalogRefreshService`` (the dedup is keyed on the cover's cache file
    /// there, so a changed cover re-attaches and a reindex-stripped one self-heals;
    /// an id-keyed skip here couldn't do either).
    func cacheThumbnail(forAlbumID albumID: Int) async {
        await catalogRefreshService?.cacheThumbnail(forAlbumID: albumID)
    }

    /// The `BGAppRefreshTask` poll leg: if there's no catalog store there's
    /// nothing to poll for and re-arming would schedule wake-ups that can never
    /// progress, so bail without rescheduling. Otherwise re-arm the next poll
    /// first (so even a thrown poll or a missing session reschedules), then do the
    /// cheap conditional GET; on a `200` submit the charging-gated reindex
    /// `BGProcessingTask` rather than reindexing on the ~30 s app-refresh budget.
    /// A missing/expired session is a silent skip + reschedule.
    ///
    /// **Issue #118 item 3.** Before this, the poll leg had no analytics
    /// signal of its own — only the reindex `BGProcessingTask` (a
    /// `refreshCatalog(trigger: .background)` call) ever recorded
    /// `catalog_refresh_completed`, and that task is `requiresExternalPower`
    /// *and* only submitted when a poll's conditional GET reports a `200`. A
    /// device whose app-refresh task runs faithfully but whose catalog never
    /// changes, or which is never on a charger, reported **zero**
    /// `.background` events — indistinguishable from "background tasks never
    /// fire." Every reachable outcome here now records under the
    /// `.backgroundPoll` trigger via ``CatalogRefreshCompletedEvent/poll(outcome:trigger:)``
    /// (success) or ``CatalogRefreshCompletedEvent/failed(trigger:)``
    /// (offline / a genuine error) — mirroring `refreshCatalog()`'s identical
    /// `.notSignedIn`-is-not-an-attempt / `.offline`-still-counts split.
    func handleBackgroundPoll() async {
        guard let catalogRefreshService else {
            // Issue #118 review: the no-store degrade is recorded here too, not
            // just in `refreshCatalog()`. Reachable despite
            // `scheduleBackgroundRefreshIfAvailable()`'s store check — a task
            // submitted on a launch that *had* a store fires on a later launch
            // whose store failed to open. Leaving it silent would close the
            // "broken store looks like a device that never refreshed" gap on
            // one leg and leave it open on the other. Still no reschedule:
            // re-arming would queue wake-ups that can never progress.
            analytics.capture(CatalogRefreshCompletedEvent.noStore(trigger: .backgroundPoll))
            return
        }
        CatalogBackgroundTasks.scheduleNextPoll()
        do {
            let outcome = try await catalogRefreshService.poll()
            analytics.capture(CatalogRefreshCompletedEvent.poll(outcome: outcome, trigger: .backgroundPoll))
            if outcome == .changed {
                CatalogBackgroundTasks.scheduleReindex()
            }
        } catch APIError.notSignedIn {
            // Same expected-state carve-out as refreshCatalog() (issue #106):
            // not a refresh attempt at all, so no analytics event either.
            catalogLog.debug("Background catalog poll skipped: not signed in")
        } catch APIError.offline {
            // Same offline carve-out as refreshCatalog() (issue #106 review
            // Fix 1) — a background poll running into a dead network on a
            // system schedule is exactly the spam `enableCaptureFailedRequests
            // = false` exists to prevent. Still a genuine attempt for product
            // analytics, exactly as refreshCatalog()'s offline arm is.
            catalogLog.debug("Background catalog poll skipped: offline")
            analytics.capture(CatalogRefreshCompletedEvent.failed(trigger: .backgroundPoll))
        } catch {
            catalogLog.error("Background catalog poll failed: \(Self.catalogErrorDetail(error), privacy: .public)")
            errorReporter.report(error, context: "AppDependencies.handleBackgroundPoll")
            analytics.capture(CatalogRefreshCompletedEvent.failed(trigger: .backgroundPoll))
        }
    }

    /// Arm the background app-refresh poll on scene-background — but only if
    /// there's a catalog store to refresh, so a device that couldn't open the
    /// store doesn't schedule wake-ups that structurally can't progress.
    func scheduleBackgroundRefreshIfAvailable() {
        guard catalogRefreshService != nil else { return }
        CatalogBackgroundTasks.scheduleNextPoll()
    }

    // MARK: Spotlight deep link (issue #19 step 7)

    /// Route a Core Spotlight **continuation activity** — the `NSUserActivity` of
    /// type `CSSearchableItemActionType` the system hands back when a DJ taps a
    /// catalog item in home-screen Spotlight — to the deep-link surface. Parses
    /// the `"album.<id>"` identifier and forwards to
    /// ``handleDeepLink(albumID:isSignedIn:source:)`` with the live auth state.
    /// A non-continuation or malformed activity is a no-op.
    ///
    /// This is the single entry point ``SceneDelegate`` drives for **both**
    /// cold-launch (`scene(_:willConnectTo:)`, where the launch activity arrives
    /// in `connectionOptions`) and warm (`scene(_:continue:)`) taps. The
    /// `UIWindowSceneDelegate` is the reliable delivery path: SwiftUI's view-level
    /// `onContinueUserActivity` was not firing for this activity in either state,
    /// so the tap never reached the (correct, tested) park/replay/present logic.
    func handleSpotlightContinuation(_ activity: NSUserActivity) async {
        guard let albumID = CatalogSpotlight.albumID(fromActivity: activity) else { return }
        await handleDeepLink(albumID: albumID, isSignedIn: authService.isSignedIn, source: .spotlight)
    }

    /// A Spotlight tap on `album.<id>`: ``handleDeepLink(albumID:isSignedIn:source:)``
    /// with the source filled in. Kept as the tests' shorthand for the
    /// Spotlight source.
    func handleSpotlightTap(albumID: Int, isSignedIn: Bool) async {
        await handleDeepLink(albumID: albumID, isSignedIn: isSignedIn, source: .spotlight)
    }

    // MARK: Listener-app link (issue #186)

    /// Route a `wxycdj://album/<id>` link — opened by the listener app's "Open
    /// in WXYC DJ" button — to the deep-link surface, the URL-scheme peer of
    /// ``handleSpotlightContinuation(_:)``. ``SceneDelegate`` drives it for
    /// cold launch (`connectionOptions.urlContexts`) and warm
    /// (`scene(_:openURLContexts:)`). Any app can open a custom scheme, so the
    /// URL is untrusted: `DJAppLink` accepts exactly one shape, anything else
    /// is a no-op, and the link only ever navigates — it never adds to the bin.
    func handleListenerAppURL(_ url: URL) async {
        guard let albumID = DJAppLink.albumID(from: url) else { return }
        await handleDeepLink(albumID: albumID, isSignedIn: authService.isSignedIn, source: .listenerApp)
    }

    // MARK: User activities (issues #19, #253)

    /// Route any `NSUserActivity` the scene receives. ``SceneDelegate`` drives
    /// this for cold launch (`connectionOptions.userActivities`) and warm
    /// (`scene(_:continue:)`) continuations alike. A browsing-web activity is a
    /// universal link and goes to ``handleUniversalLink(_:)``; anything else is
    /// treated as a Spotlight continuation, exactly as before issue #253, and a
    /// malformed one is a no-op either way.
    func handleUserActivity(_ activity: NSUserActivity) async {
        if activity.activityType == NSUserActivityTypeBrowsingWeb {
            guard let url = activity.webpageURL else {
                deepLinkLog.debug("Browsing-web activity with no URL ignored")
                return
            }
            await handleUniversalLink(url)
        } else {
            await handleSpotlightContinuation(activity)
        }
    }

    // MARK: Device-auth universal link (issue #253)

    /// Route a universal link. The only one this app claims is dj-site's
    /// `https://dj.wxyc.org/device-auth?user_code=…`, the URL the browser
    /// sign-in QR encodes, which a Camera-app scan opens. `DeviceCodeParser`
    /// accepts exactly that page with a non-empty code; any other URL is a
    /// no-op. The code is a credential-adjacent value, so it is never logged.
    func handleUniversalLink(_ url: URL) async {
        guard let userCode = DeviceCodeParser.userCode(fromUniversalLink: url) else {
            deepLinkLog.debug("Universal link ignored: not a device-auth link")
            return
        }
        await handleDeviceAuthLink(userCode: userCode, isSignedIn: authService.isSignedIn)
    }

    /// Open the browser sign-in sheet for `userCode`, or park the request until
    /// sign-in, through the same path album links take. `isSignedIn` is passed
    /// in for the same testability reason as
    /// ``handleDeepLink(albumID:isSignedIn:source:)``.
    func handleDeviceAuthLink(userCode: String, isSignedIn: Bool) async {
        await handleDeepLink(.deviceAuth(userCode: userCode), isSignedIn: isSignedIn)
    }

    /// The DJ dismissed the sign-in sheet (a swipe, Close, or Reject's own
    /// dismiss). RootView's sheet binding calls this when SwiftUI writes `nil`
    /// back, the sheet's counterpart of ``closeDeepLinkCover()``: a link that
    /// arrives while the sheet animates out is held for its `onDismiss`.
    func closeDeviceAuthSheet() {
        deepLinkLog.info("Device-auth sheet closed by the DJ")
        router.deviceAuth = nil
        router.dismissal = CoverDismissal()
    }

    // MARK: Which deep-link surface is on screen (PR #254 review)

    /// A deep-link surface's content appeared, so SwiftUI really presented it.
    /// RootView calls this from the cover's and the sheet's `onAppear`.
    func deepLinkSurfaceDidAppear(_ surface: DeepLinkSurface) {
        router.onScreen = surface
    }

    /// A deep-link surface's content disappeared. RootView calls this from the
    /// cover's and the sheet's `onDisappear`. It clears ``Router/onScreen``
    /// only if it still names `surface`, because in a same-kind swap the old
    /// surface's `onDisappear` can come after the new one's `onAppear`.
    func deepLinkSurfaceDidDisappear(_ surface: DeepLinkSurface) {
        if router.onScreen == surface {
            router.onScreen = nil
        }
    }

    /// Clear a deep-link item that SwiftUI never presented. WXYCDJApp calls
    /// this when the scene goes to the background.
    ///
    /// A dropped presentation leaves its item set, and the same link again
    /// then matches it and does nothing: the early return that absorbs a
    /// duplicate delivery would swallow the DJ's rescan for good. Every link
    /// source takes the DJ out of the app first (the Camera app, home-screen
    /// Spotlight, the listener app), so clearing the item on the way out is
    /// enough for that rescan to present. A surface that is on screen is kept.
    /// Clearing an item SwiftUI never presented calls no `onDismiss`.
    func dropDeepLinkSurfacesThatNeverAppeared() {
        if let cover = router.deepLink, router.onScreen != .album(id: cover.id) {
            deepLinkLog.info("Dropping an album cover that never appeared")
            router.deepLink = nil
        }
        if let sheet = router.deviceAuth, router.onScreen != .deviceAuth(userCode: sheet.userCode) {
            deepLinkLog.info("Dropping a device-auth sheet that never appeared")
            router.deviceAuth = nil
        }
    }

    // MARK: Shared deep-link path

    /// The source-neutral body every deep-link entry point funnels through
    /// (issue #185). When signed in, resolve the route (with an O(1) clone
    /// lookup for the instant-header `fallback`) and present it. Otherwise (a
    /// link that landed while signed out or mid-`restoreSession()`) park it in
    /// ``Router/pending`` for ``handleAuthChange(wasSignedIn:isSignedIn:)`` to
    /// replay once auth resolves. Never flips auth state or surfaces a sign-in
    /// prompt.
    ///
    /// `isSignedIn` is passed in (rather than read off ``authService``) so the
    /// replay logic is unit-testable without driving a real sign-in. `source`
    /// is **required**, not defaulted — the same rule `refreshCatalog(trigger:)`
    /// and `AlbumDetailView(origin:)` follow: a forgotten argument would
    /// silently file the link under the default source, corrupting the
    /// dimension the analytics event exists to measure.
    func handleDeepLink(albumID: Int, isSignedIn: Bool, source: DeepLinkSource) async {
        deepLinkLog.debug("\(String(describing: source), privacy: .public) link -> album \(albumID, privacy: .public) (signedIn=\(isSignedIn, privacy: .public))")
        await handleDeepLink(DeepLinkRequest(albumID: albumID, source: source), isSignedIn: isSignedIn)
    }

    /// The kind-neutral body under both entry points: park while signed out,
    /// otherwise clear any park and present.
    private func handleDeepLink(_ request: DeepLinkRequest, isSignedIn: Bool) async {
        guard isSignedIn else {
            // One slot for both kinds: a newer link replaces an older park of
            // either kind, and restarts the device-auth window.
            router.pending = request
            pendingParkedAt = now()
            return
        }
        // A fresh signed-in tap supersedes any park: clear it synchronously
        // (before the resolve hop) so a concurrent drain can't replay the stale
        // parked id behind us.
        router.pending = nil
        await present(request, parked: false)
    }

    /// Reconcile the deep-link surface with an auth-state transition — RootView
    /// calls this from `.onChange(of: auth.state)`, passing the old and new
    /// signed-in flags. Three cases:
    ///
    /// - **Now signed in** (cold-launch resolve, or a fresh sign-in): replay a
    ///   parked request, unless it is a device-auth code parked at least
    ///   ``parkedDeviceAuthLifetime`` ago, which is dropped.
    /// - **Genuine sign-out** (was signed in, now isn't): tear down — dismiss any
    ///   presented cover and drop any park via ``invalidateDeepLink()`` — so a
    ///   deep-link detail can't strand over `LoginView` issuing 401s, **and
    ///   stop playback**. The archive is role-gated (`digital_archive` denies
    ///   `member`), but a presigned manifest URL stays valid for up to four
    ///   hours after it is minted, so `AVQueuePlayer` would happily keep
    ///   streaming a signed-out DJ's album — with `RootView` having swapped
    ///   `MainView` for `LoginView`, taking the mini-player and the detail
    ///   screen's Play section with it, so there is no transport left in the
    ///   app to reach `stop()` with. Lock-screen transport would still be
    ///   live, which makes it worse rather than better.
    /// - **Still signed out** (cold-launch `.unknown` → `.signedOut`, no
    ///   session): do nothing, so a tap parked before sign-in survives for a
    ///   later manual sign-in to replay.
    func handleAuthChange(wasSignedIn: Bool, isSignedIn: Bool) async {
        if isSignedIn {
            guard let request = router.pending else { return }
            // Capture-and-clear synchronously: the resolve below suspends, and
            // clearing now stops a second replay from re-reading the same park.
            router.pending = nil
            if isTooOldToReplay(request) {
                deepLinkLog.info("Parked device-auth link dropped: older than the device code lifetime")
                return
            }
            await present(request, parked: true)
        } else if wasSignedIn {
            invalidateDeepLink()
            playbackController.stop()
        }
    }

    /// Whether a parked `request` has outlived what it asks for. Only a
    /// device-auth code expires (``parkedDeviceAuthLifetime``); an album link
    /// replays however late the sign-in comes.
    private func isTooOldToReplay(_ request: DeepLinkRequest) -> Bool {
        switch request {
        case .album:
            return false
        case .deviceAuth:
            guard let parkedAt = pendingParkedAt else {
                return false
            }
            return parkedAt.duration(to: now()) >= Self.parkedDeviceAuthLifetime
        }
    }

    /// Tear down the deep-link surface on sign-out: dismiss the cover, drop any
    /// park **and any link held behind a Close**, and bump
    /// ``presentationToken`` so an in-flight ``present(_:parked:)`` — one whose
    /// `resolveRoute` was still suspended when sign-out landed — bows out
    /// instead of re-presenting an album over `LoginView`. The held link is
    /// dropped synchronously, so the `onDismiss` this dismissal triggers finds
    /// nothing to present (issue #126).
    private func invalidateDeepLink() {
        presentationToken += 1
        router.dismissal = nil
        router.deepLink = nil
        router.deviceAuth = nil
        router.pending = nil
    }

    /// The DJ closed the deep-link cover. RootView's cover binding calls this
    /// when SwiftUI writes `nil` back, which it does only for a dismissal of a
    /// presented cover (the Close button's `dismiss()`), never for a swap or a
    /// programmatic `deepLink = nil`. So ``Router/dismissal`` is set only for a
    /// cover that is on screen, whose `onDismiss` will fire and clear it.
    func closeDeepLinkCover() {
        deepLinkLog.info("Deep-link cover closed by the DJ")
        router.deepLink = nil
        router.dismissal = CoverDismissal()
    }

    /// A deep-link surface finished dismissing (issue #126). RootView calls this
    /// from both the cover's and the sign-in sheet's `onDismiss` (issue #253).
    /// When a dismissal is in progress (the DJ closed the surface, or a link of
    /// the other kind closed one that was on screen) it ends the dismissal and presents a link held
    /// during the animation, keeping that link's `parked` flag. After a
    /// same-kind swap or a sign-out there is no dismissal in progress, so it
    /// does nothing.
    func deepLinkCoverDidDismiss() async {
        guard let dismissal = router.dismissal else { return }
        router.dismissal = nil
        guard let next = dismissal.next else { return }
        await present(next, parked: dismissal.nextParked)
    }

    /// Resolve `albumID` to a route and present it — the single resolve→present
    /// step every deep-link path funnels through: an immediate signed-in link,
    /// a parked replay, and a link held behind the DJ's Close. `resolveRoute`'s `await`
    /// releases the main actor (a clone lookup can queue behind a multi-second
    /// `CatalogRefreshService` store replace), so two presentations can be in
    /// flight at once: a parked replay racing a fresh tap, or a sign-out landing
    /// mid-resolve. A monotonic token makes the **most-recently-requested**
    /// outcome win deterministically — rather than whichever store read resumes
    /// last — so a stale parked id (or a route resolved before sign-out) can't
    /// clobber a just-tapped one (or strand over `LoginView`).
    ///
    /// `parked` (issue #108) is passed through from the caller rather than
    /// inferred here, because each caller already knows whether its link
    /// waited on sign-in. The event is recorded when a route is presented, and
    /// for a link from a different source landing on the album already showing
    /// (the button worked; the DJ is on its album). A same-source repeat of the
    /// album showing, a link held behind a Close, and a token bow-out from a
    /// superseded resolve record nothing; the held link records when the
    /// dismissal presents it.
    private func present(_ request: DeepLinkRequest, parked: Bool) async {
        switch request {
        case .album(let albumID, let source):
            await presentAlbum(id: albumID, source: source, request: request, parked: parked)
        case .deviceAuth(let userCode):
            presentDeviceAuth(userCode: userCode, request: request, parked: parked)
        }
    }

    /// The album arm of ``present(_:parked:)``: resolve the route, then present
    /// it in the cover.
    private func presentAlbum(id albumID: Int, source: DeepLinkSource, request: DeepLinkRequest, parked: Bool) async {
        if let current = router.deepLink, current.id == albumID {
            // A duplicate delivery or re-tap changes nothing. A different
            // source reaching the album already open still counts as its open.
            if current.source != source {
                analytics.capture(source.openedEvent(cloneHit: current.route.fallback != nil, parked: parked))
            }
            return
        }
        presentationToken += 1
        let token = presentationToken
        let route = await resolveRoute(albumID: albumID)
        // A newer tap/sign-out bumped the token while we were resolving; bow out
        // so its fresher outcome is the one that lands.
        guard token == presentationToken else { return }
        // A surface is animating out: hold the link for its `onDismiss` rather
        // than presenting into the dismissal. A newer link replaces an older
        // held one.
        if router.dismissal != nil {
            router.dismissal = CoverDismissal(next: request, nextParked: parked)
            return
        }
        // Issue #253: RootView presents one surface at a time, so close the
        // sign-in sheet. If it is on screen, present from its `onDismiss`. If
        // it never appeared, no `onDismiss` will come, so present now.
        if let sheet = router.deviceAuth {
            router.deviceAuth = nil
            if router.onScreen == .deviceAuth(userCode: sheet.userCode) {
                router.dismissal = CoverDismissal(next: request, nextParked: parked)
                return
            }
        }
        // Issue #126: a different album while a cover is showing is written
        // straight over it. `fullScreenCover(item:)` dismisses the current
        // cover and presents the new one when the item's identity changes, so
        // there is no queue to strand.
        router.deepLink = PresentedDeepLink(route: route, source: source)
        analytics.capture(source.openedEvent(cloneHit: route.fallback != nil, parked: parked))
    }

    /// The device-auth arm of ``present(_:parked:)`` (issue #253). Nothing to
    /// resolve, so it is synchronous, but it still bumps ``presentationToken``:
    /// an album resolve in flight is older than this link and must bow out
    /// rather than present its cover over the sheet afterwards.
    private func presentDeviceAuth(userCode: String, request: DeepLinkRequest, parked: Bool) {
        if router.deviceAuth?.userCode == userCode {
            // The same QR delivered or scanned again: the sheet is already on
            // it. If SwiftUI dropped that sheet instead, the DJ's rescan still
            // recovers, because leaving the app for the Camera app cleared the
            // item (``dropDeepLinkSurfacesThatNeverAppeared()``).
            return
        }
        presentationToken += 1
        if router.dismissal != nil {
            router.dismissal = CoverDismissal(next: request, nextParked: parked)
            return
        }
        // RootView presents one surface at a time, so close the album cover.
        // If it is on screen, present from its `onDismiss`. If it never
        // appeared, no `onDismiss` will come, so present now.
        if let cover = router.deepLink {
            router.deepLink = nil
            if router.onScreen == .album(id: cover.id) {
                router.dismissal = CoverDismissal(next: request, nextParked: parked)
                return
            }
        }
        // A different code while the sheet is showing is written straight over
        // it; `sheet(item:)` dismisses and re-presents on the identity change.
        router.deviceAuth = PresentedDeviceAuth(userCode: userCode)
        analytics.capture(DeviceAuthLinkOpenedEvent(parked: parked))
    }

    /// Build the route for `albumID`, looking up the cloned row for an instant
    /// header render. A clone hit carries the row's ``CatalogRow/detailFallback``
    /// so `AlbumDetailView` renders before `/library/info` resolves; a clone miss
    /// (no store, absent row, or a store read error) falls through to
    /// `fallback: nil`, which the detail view resolves by awaiting `/library/info`.
    private func resolveRoute(albumID: Int) async -> AlbumRoute {
        guard let catalogStore else { return AlbumRoute(id: albumID, fallback: nil) }
        // A thrown read and an absent row both collapse to "no fallback" — `try?`
        // already flattens the optional-returning call (SE-0230), so no `?? nil`.
        let row = try? await catalogStore.row(id: albumID)
        return AlbumRoute(id: albumID, fallback: row?.detailFallback)
    }

    /// A verbose, log-safe description of an error for the catalog-refresh failure
    /// path: the `NSError` domain + numeric code (so a Core Spotlight failure such
    /// as `CSIndexErrorDomain` `-1001` `CSIndexErrorCodeInvalidItemError` stays
    /// legible and greppable) plus any nested `underlyingErrors`.
    /// `localizedDescription` alone collapses all of that to "The operation
    /// couldn't be completed", which hides *which* attribute Core Spotlight
    /// rejected — exactly the detail we need when an index batch fails. `nonisolated`
    /// (it's pure) so the background catch and the unit tests can call it directly.
    nonisolated static func catalogErrorDetail(_ error: Error) -> String {
        let ns = error as NSError
        var detail = "\(ns.domain) code=\(ns.code): \(ns.localizedDescription)"
        if !ns.underlyingErrors.isEmpty {
            let nested = ns.underlyingErrors.map { underlying -> String in
                let u = underlying as NSError
                return "\(u.domain) code=\(u.code): \(u.localizedDescription)"
            }
            detail += " [underlying: \(nested.joined(separator: "; "))]"
        }
        return detail
    }

    /// Locate (creating if needed) `<Application Support>/<relativePath>/`.
    /// Application Support is the home for regenerable, app-managed data (in
    /// `Library`, excluded from the user's Documents and from iCloud backup of user
    /// content). Returns `nil` if the directory can't be located or created.
    static func appSupportSubdirectory(_ relativePath: String) -> URL? {
        let fileManager = FileManager.default
        guard let appSupport = try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return nil
        }
        let directory = appSupport.appending(path: relativePath, directoryHint: .isDirectory)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            catalogLog.error("Could not create directory at \(directory.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return directory
    }

    /// The on-device catalog clone's SQLite file:
    /// `<Application Support>/Catalog/catalog.sqlite`. Returns `nil` (leaving the
    /// catalog features inert) if the directory can't be located or created.
    static func defaultCatalogStoreURL() -> URL? {
        appSupportSubdirectory("Catalog")?.appending(path: "catalog.sqlite", directoryHint: .notDirectory)
    }

    /// The on-device bin snapshot's SQLite file (issue #60):
    /// `<Application Support>/Bin/bin.sqlite`. A **separate** directory + DB from
    /// `Catalog/` — the bin store is its own independent actor. Returns `nil`
    /// (leaving the bin online-only) if the directory can't be located or created.
    static func defaultBinStoreURL() -> URL? {
        appSupportSubdirectory("Bin")?.appending(path: "bin.sqlite", directoryHint: .notDirectory)
    }

    /// The on-device Spotlight thumbnail cache directory (issue #44):
    /// `<Application Support>/Catalog/Thumbnails/`. Returns `nil` (-> no thumbnail
    /// provider, inert artwork feature) if it can't be located or created.
    static func defaultThumbnailDirectoryURL() -> URL? {
        appSupportSubdirectory("Catalog/Thumbnails")
    }

    static func resolveConfiguration(
        authString: String?,
        apiString: String?
    ) -> WXYCAPIConfiguration {
        // Neither key set — production is the intended default.
        if authString == nil && apiString == nil {
            return .production
        }

        // At least one key was provided; a misconfiguration here used to
        // silently fall back to production and hit the real backend during
        // local dev. Log loudly instead.
        guard let authString, let apiString else {
            configLog.warning(
                "Partial WXYCAPIConfiguration override: WXYCAuthBaseURL=\(authString ?? "<missing>", privacy: .public), WXYCAPIBaseURL=\(apiString ?? "<missing>", privacy: .public). Both keys must be set to override .production; falling back."
            )
            return .production
        }
        guard let authURL = URL(string: authString), let apiURL = URL(string: apiString) else {
            configLog.warning(
                "WXYCAPIConfiguration override has unparseable URL(s): WXYCAuthBaseURL=\(authString, privacy: .public), WXYCAPIBaseURL=\(apiString, privacy: .public). Falling back to .production."
            )
            return .production
        }
        return WXYCAPIConfiguration(authBaseURL: authURL, apiBaseURL: apiURL)
    }
}
