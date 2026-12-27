//
//  DeviceAuthCopy.swift
//  WXYCDJ
//
//  The approved wording on the QR sign-in request card.
//
//  Created by Jake Bromberg on 12/26/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

/// The request card's copy, settled on #257.
enum DeviceAuthCopy {
    static let title = "Sign in the computer in front of you?"
    static let instruction = "Check that the computer shows this same code."
    static let warning = "If someone sent you this as a link, tap Reject. WXYC never sends sign-in links."
    static let approveLabel = "The codes match — sign in"
    static let rejectLabel = "Reject"
    /// Read before the code's characters, each spelled out (A-7).
    static let codeAccessibilityPrefix = "Sign-in code"
}
