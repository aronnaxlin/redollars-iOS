import Foundation
import Testing
@testable import ReDollars

@Suite("Backend token-login")
struct TokenLoginParsingTests {

    @Test func acceptsIssuedToken() throws {
        let body = #"{"status":true,"token":"ab12","user":{"id":1}}"#
        #expect(try RymkAuth.parseTokenLogin(Data(body.utf8)) == "ab12")
    }

    @Test func rejectsFailedOrEmpty() throws {
        #expect(try RymkAuth.parseTokenLogin(Data(#"{"status":false,"message":"Invalid"}"#.utf8)) == nil)
        #expect(try RymkAuth.parseTokenLogin(Data(#"{"status":true,"token":""}"#.utf8)) == nil)
    }
}
