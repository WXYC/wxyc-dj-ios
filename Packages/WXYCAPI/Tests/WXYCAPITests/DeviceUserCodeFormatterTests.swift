//
//  DeviceUserCodeFormatterTests.swift
//  WXYCAPITests
//
//  Pins how the device-authorization user_code is grouped on screen and read by VoiceOver.
//
//  Created by Jake Bromberg on 12/26/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Testing
@testable import WXYCAPI

@Suite("DeviceUserCodeFormatter")
struct DeviceUserCodeFormatterTests {
    @Test(arguments: [
        ("ABCD2345", "ABCD 2345"),
        ("ABCD-2345", "ABCD 2345"),
        (" abcd2345 ", "abcd 2345"),
        ("AbCd 23-45", "AbCd 2345"),
        ("AB-CD-23-45\n", "ABCD 2345"),
    ])
    func eightCharactersGroupAsFourAndFour(raw: String, expected: String) {
        #expect(DeviceUserCodeFormatter.display(raw) == expected)
    }

    /// Only an eight-character code has a 4 + 4 grouping; anything else is
    /// shown stripped but whole rather than split at a guessed point.
    @Test(arguments: [
        ("", ""),
        ("ABC", "ABC"),
        ("ABCD234", "ABCD234"),
        ("ABCD-23456", "ABCD23456"),
        ("ABCD23", "ABCD23"),
        ("ABCD234567", "ABCD234567"),
    ])
    func otherLengthsStayUngrouped(raw: String, expected: String) {
        #expect(DeviceUserCodeFormatter.display(raw) == expected)
    }

    @Test(arguments: ["ABCD2345", "ABCD-2345", " ABCD 2345 "])
    func accessibilityLabelSpellsEachCharacter(raw: String) {
        #expect(DeviceUserCodeFormatter.accessibilityLabel(raw) == "Sign-in code, A, B, C, D, 2, 3, 4, 5")
    }
}
