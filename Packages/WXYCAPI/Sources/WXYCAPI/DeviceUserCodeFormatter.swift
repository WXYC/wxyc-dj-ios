//
//  DeviceUserCodeFormatter.swift
//  WXYCAPI
//
//  Formats the device-authorization user_code for the DJ to compare against the browser.
//
//  Created by Jake Bromberg on 12/26/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation

/// Presents a `user_code` the way dj.wxyc.org shows it beside the QR, so the DJ
/// can check the two match before approving (RFC 8628 §5.4).
///
/// Display only: approve and deny send the parsed code, never this output.
/// Letter case is left alone because better-auth strips hyphens from a code but
/// compares it case-sensitively.
public enum DeviceUserCodeFormatter {
    /// Strips hyphens and whitespace and splits an even-length code into two
    /// halves (`ABCD 2345`). An odd-length code comes back stripped and whole.
    /// This is the rule dj.wxyc.org's `formatUserCode` applies; keep the two in
    /// step, since the DJ compares them character by character.
    public static func display(_ userCode: String) -> String {
        let code = stripped(userCode)
        guard !code.isEmpty, code.count.isMultiple(of: 2) else { return code }
        let half = code.count / 2
        return "\(code.prefix(half)) \(code.suffix(half))"
    }

    /// The code's characters one by one, hyphens and whitespace dropped, for a
    /// VoiceOver reading that spells the code instead of saying it as a word.
    public static func characters(_ userCode: String) -> [String] {
        stripped(userCode).map(String.init)
    }

    private static func stripped(_ userCode: String) -> String {
        userCode.filter { $0 != "-" && !$0.isWhitespace }
    }
}
