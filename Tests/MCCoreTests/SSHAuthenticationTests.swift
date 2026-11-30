import Foundation
import Testing
@testable import MCCore
import CLibSSH2

@Suite struct SSHAuthenticationTests {
    private let key = "AAAAC3NzaC1lZDI1NTE5AAAAIBb0p0eDpgr7Y2Np6cXAbn0Uq6gFQ1cR8n0SgqOm4b1x"

    @Test func readsPublicKeyFromPubFileOrNeighbour() throws {
        let root = NSTemporaryDirectory() + "nc-ssh-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try "ssh-ed25519 \(key) kommentar\n".write(toFile: root + "/a.pub", atomically: true, encoding: .utf8)
        try "ssh-ed25519 \(key)\n".write(toFile: root + "/b.pub", atomically: true, encoding: .utf8)
        let blobs = SSHSession.publicKeyBlobs([root + "/a.pub", root + "/b", root + "/fehlt"])
        #expect(blobs == [Data(base64Encoded: key)!, Data(base64Encoded: key)!])
    }

    @Test func distinguishesLostConnectionFromRejectedLogin() {
        #expect(SSHSession.isConnectionLost(LIBSSH2_ERROR_SOCKET_DISCONNECT))
        #expect(SSHSession.isConnectionLost(LIBSSH2_ERROR_SOCKET_RECV))
        #expect(!SSHSession.isConnectionLost(LIBSSH2_ERROR_AUTHENTICATION_FAILED))
        #expect(!SSHSession.isConnectionLost(LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED))
    }

    @Test func passesIdentitiesOnlyToSsh() {
        var settings = SSHSettings(hostName: "h", user: "u", port: 23, identityFiles: ["/k.pub"], identityAgent: nil, knownHostsFile: "/kh")
        #expect(!settings.sshArguments.contains("IdentitiesOnly=yes"))
        settings.identitiesOnly = true
        #expect(settings.sshArguments.contains("IdentitiesOnly=yes"))
    }
}
