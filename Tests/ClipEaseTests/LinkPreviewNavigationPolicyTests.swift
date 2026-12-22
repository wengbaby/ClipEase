import Carbon
import Foundation
import Testing
@testable import ClipEase

@Test func linkPreviewNavigationPolicyBlocksLocalPrivateAndCredentialURLs() {
    let blockedURLs = [
        "file:///etc/passwd",
        "javascript:alert(1)",
        "applescript://com.apple.scripteditor",
        "smb://192.168.1.10/share",
        "http://localhost:8080/admin",
        "https://sub.localhost/test",
        "http://printer.local/",
        "http://router.home.arpa/",
        "http://127.0.0.1:8080/",
        "http://169.254.169.254/latest/meta-data/",
        "http://10.0.0.1/",
        "http://172.16.0.1/",
        "http://192.168.1.1/",
        "http://[::1]/",
        "https://user:secret@example.com/path"
    ]

    for raw in blockedURLs {
        let url = URL(string: raw)
        #expect(LinkPreviewNavigationPolicy.decision(for: url) == .cancel, "Expected blocked: \(raw)")
    }

    #expect(LinkPreviewNavigationPolicy.decision(for: URL(string: "https://example.com/docs")) == .allow)
    #expect(LinkPreviewNavigationPolicy.decision(for: URL(string: "http://93.184.216.34/")) == .allow)
}

@Test func urlParserSafeExternalHTTPURLBlocksDangerousSchemes() {
    #expect(URLParser.safeExternalHTTPURL(from: "https://example.com/path?a=1")?.absoluteString == "https://example.com/path?a=1")
    #expect(URLParser.safeExternalHTTPURL(from: "http://example.com") != nil)

    let unsafe = [
        "file:///System/Applications/Calculator.app",
        "applescript://com.apple.scripteditor?action=new&script=do",
        "smb://server/share",
        "ssh://user@host",
        "javascript:alert(1)",
        "data:text/html,<h1>hi</h1>",
        "https://",
        "   ",
        "https://example.com/\nnewline"
    ]
    for raw in unsafe {
        #expect(URLParser.safeExternalHTTPURL(from: raw) == nil, "Expected rejected: \(raw)")
    }
}

@MainActor
@Test func globalHotKeyControllerValidatesSignatureAndID() {
    let validSignature: OSType = "CLPE".utf8.reduce(0) { ($0 << 8) + OSType($1) }
    let wrongSignature: OSType = "OTHR".utf8.reduce(0) { ($0 << 8) + OSType($1) }

    #expect(GlobalHotKeyController.matchesRegisteredHotKey(EventHotKeyID(signature: validSignature, id: 1)))
    #expect(!GlobalHotKeyController.matchesRegisteredHotKey(EventHotKeyID(signature: wrongSignature, id: 1)))
    #expect(!GlobalHotKeyController.matchesRegisteredHotKey(EventHotKeyID(signature: validSignature, id: 2)))
}
