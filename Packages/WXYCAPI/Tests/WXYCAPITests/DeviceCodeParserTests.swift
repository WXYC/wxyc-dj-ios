//
//  DeviceCodeParserTests.swift
//  WXYCAPI
//
//  Created by Meira Volk on 8/7/26.
//

import Foundation
import Testing
@testable import WXYCAPI


@Suite("DeviceCodeParser")
struct DeviceCodeParserTests {
    //don't need async throws in function declaration like in APICLientTests since these stay within swift (I think)
    @Test func deviceParserUserCodeInURL() throws {
        //sample scanned URL
        let scanned = "https://dj.wxyc.org/device?user_code=ABCD-1234"
        
        let code = DeviceCodeParser.userCode(fromScanned: scanned)
        
        #expect(code == "ABCD-1234")
    }
    
    @Test func deviceParserScannedIsBareCode() throws {
        //sample scanned URL
        let scanned = "ABCD-1234"
        
        let code = DeviceCodeParser.userCode(fromScanned: scanned)
        
        // A bare code passes through as-is.
        #expect(code == "ABCD-1234")
    }
    @Test func deviceParserScannedIsURLWithNoUserCode() throws {
        //sample scanned URL
        let scanned = "https://dj.wxyc.org"
        
        let code = DeviceCodeParser.userCode(fromScanned: scanned)
        
        // No `user_code` item: falls back to the raw string; verify rejects it
        // server-side as an invalid code.
        #expect(code == "https://dj.wxyc.org")
    }
    @Test func deviceParserScannedIsWhiteSpace() throws {
        //sample scanned URL
        let scanned = "     "
        
        let code = DeviceCodeParser.userCode(fromScanned: scanned)
        
        #expect(code == nil)
    }
}

/// The `https://dj.wxyc.org/device-auth?user_code=…` universal link a Camera-app
/// scan of the sign-in QR opens (issue #253). Unlike a scan, a link with no
/// usable code yields `nil` rather than a raw-string fallback: the link only
/// reaches the app because iOS matched `/device-auth`, so anything else is not
/// a sign-in request at all.
@Suite("DeviceCodeParser universal link")
struct DeviceCodeParserUniversalLinkTests {
    @Test("A /device-auth link yields its user_code", arguments: [
        ("https://dj.wxyc.org/device-auth?user_code=ABCD-1234", "ABCD-1234"),
        ("HTTPS://DJ.WXYC.ORG/device-auth?user_code=ABCD-1234", "ABCD-1234"),
        ("https://dj.wxyc.org/device-auth?foo=1&user_code=WXYZ-9876", "WXYZ-9876"),
        ("https://dj.wxyc.org/device-auth?user_code=%20ABCD-1234%20", "ABCD-1234"),
    ])
    func validLink(urlString: String, expected: String) throws {
        let url = try #require(URL(string: urlString))
        #expect(DeviceCodeParser.userCode(fromUniversalLink: url) == expected)
    }

    @Test("Anything else is not a device-auth link", arguments: [
        "https://dj.wxyc.org/device-auth",                       // no user_code
        "https://dj.wxyc.org/device-auth?user_code=",            // empty user_code
        "https://dj.wxyc.org/device-auth?user_code=%20%20",      // whitespace-only user_code
        "https://dj.wxyc.org/device-auth?code=ABCD-1234",        // wrong query name
        "https://dj.wxyc.org/device?user_code=ABCD-1234",        // other path
        "https://dj.wxyc.org/device-auth/extra?user_code=ABCD-1234",
        "https://dj.wxyc.org/?user_code=ABCD-1234",
        "https://example.org/device-auth?user_code=ABCD-1234",   // other host
        "http://dj.wxyc.org/device-auth?user_code=ABCD-1234",    // not https
        "wxycdj://device-auth?user_code=ABCD-1234",              // custom scheme
    ])
    func rejected(urlString: String) throws {
        let url = try #require(URL(string: urlString))
        #expect(DeviceCodeParser.userCode(fromUniversalLink: url) == nil)
    }
}
