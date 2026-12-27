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
    /// Strips hyphens and whitespace and groups an eight-character code 4 + 4
    /// (`ABCD 2345`). Any other length comes back stripped and ungrouped.
    public static func display(_ userCode: String) -> String {
        let code = stripped(userCode)
        guard code.count == 8 else { return code }
        return "\(code.prefix(4)) \(code.suffix(4))"
    }

    /// The VoiceOver reading: "Sign-in code", then each character on its own.
    public static func accessibilityLabel(_ userCode: String) -> String {
        (["Sign-in code"] + stripped(userCode).map(String.init)).joined(separator: ", ")
    }

    private static func stripped(_ userCode: String) -> String {
        userCode.filter { $0 != "-" && !$0.isWhitespace }
    }
}
