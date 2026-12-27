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

    /// dj.wxyc.org splits any even-length code in half and leaves an odd one
    /// whole; the phone must match it for every length.
    @Test(arguments: [
        ("", ""),
        ("ABC", "ABC"),
        ("ABCD234", "ABCD234"),
        ("ABCD-23456", "ABCD23456"),
        ("ABCD23", "ABC D23"),
        ("ABCD234567", "ABCD2 34567"),
    ])
    func otherLengthsMatchTheBrowser(raw: String, expected: String) {
        #expect(DeviceUserCodeFormatter.display(raw) == expected)
    }

    @Test(arguments: ["ABCD2345", "ABCD-2345", " ABCD 2345 "])
    func charactersSpellsEachCharacter(raw: String) {
        #expect(DeviceUserCodeFormatter.characters(raw) == ["A", "B", "C", "D", "2", "3", "4", "5"])
    }
}
