//
//  DeviceCodeParser.swift
//  WXYCAPI
//
//  Extracts the device-authorization user_code from a scanned QR string, or
//  from the dj.wxyc.org/device-auth universal link a Camera-app scan opens.
//
//  Created by Meira Volk on 08/07/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation

/// Turns the string a QR scan yields into the `user_code` the device-auth
/// endpoints take.
///
/// dj-site renders better-auth's `verification_uri_complete` as the QR — a full
/// URL such as `https://dj.wxyc.org/device-auth?user_code=ABCD-1234` — not the
/// bare code. The same URL reaches the app a second way: a Camera-app scan opens
/// it as a universal link (issue #253), parsed by ``userCode(fromUniversalLink:)``.
/// Pure Foundation and in the package so it is host-testable under `swift test`
/// (`DeviceCodeParserTests`).
public enum DeviceCodeParser {
    /// The host whose `/device-auth` page the sign-in QR encodes. The app's
    /// `applinks:` associated domain must name the same host.
    public static let universalLinkHost = "dj.wxyc.org"

    /// The path of dj-site's device-authorization page, and the only path the
    /// site's AASA claims for this app.
    public static let universalLinkPath = "/device-auth"

    private static let userCodeQueryName = "user_code"

    /// Extracts `user_code` from a scanned `verification_uri_complete` URL,
    /// falling back to the trimmed raw string if it isn't such a URL.
    ///
    /// - A URL carrying a non-empty `user_code` query item yields that value.
    /// - Anything else non-empty — a bare code, or a URL with no `user_code` —
    ///   yields the trimmed string itself. It is not validated here: a string that
    ///   isn't a real code is rejected by `GET /auth/device` with `400`, and the
    ///   sheet shows that as "invalid or expired".
    /// - Empty or whitespace-only input yields `nil`.
    public static func userCode(fromScanned scanned: String) -> String? {
        let trimmed = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let components = URLComponents(string: trimmed),
           let code = userCode(in: components) {
            return code
        }
        return trimmed  // QR was a bare code, not a URL
    }

    /// Extracts `user_code` from a `https://dj.wxyc.org/device-auth?user_code=…`
    /// universal link, the URL iOS hands the app when a DJ scans the sign-in QR
    /// with the Camera app.
    ///
    /// Stricter than ``userCode(fromScanned:)``: there is no raw-string
    /// fallback, because a link is only a sign-in request when it is exactly
    /// that page. Returns `nil` unless the scheme is `https`, the host is
    /// ``universalLinkHost`` (both case-insensitive), the path is exactly
    /// ``universalLinkPath``, and a `user_code` query item is non-empty after
    /// trimming whitespace. The code itself is not validated here; `GET
    /// /auth/device` rejects a bad one and the sheet says so.
    public static func userCode(fromUniversalLink url: URL) -> String? {
        guard url.scheme?.lowercased() == "https",
              url.host()?.lowercased() == universalLinkHost,
              url.path(percentEncoded: false) == universalLinkPath,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            return nil
        }
        return userCode(in: components)
    }

    /// The first `user_code` query item's value, trimmed, or `nil` when it is
    /// missing, empty, or whitespace-only.
    private static func userCode(in components: URLComponents) -> String? {
        guard let raw = components.queryItems?.first(where: { $0.name == userCodeQueryName })?.value else {
            return nil
        }
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            return nil
        }
        return code
    }
}
