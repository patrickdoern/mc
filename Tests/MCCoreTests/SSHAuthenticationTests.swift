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

    @Test func readsPublicKeyFromPrivateKeyWithoutPubFile() throws {
        let root = NSTemporaryDirectory() + "nc-ssh-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(try ProcessRunner.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "geheim", "-f", root + "/key"]).succeeded)
        let line = try String(contentsOfFile: root + "/key.pub", encoding: .utf8).split(separator: " ")
        try FileManager.default.removeItem(atPath: root + "/key.pub")
        #expect(SSHSession.publicKeyBlobs([root + "/key", root + "/fehlt"]) == [Data(base64Encoded: String(line[1]))!])
        try "-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----\n".write(toFile: root + "/alt", atomically: true, encoding: .utf8)
        #expect(SSHSession.publicKeyBlobs([root + "/key", root + "/alt"]) == nil)
    }

    @Test func distinguishesLostConnectionFromRejectedLogin() {
        #expect(SSHSession.isConnectionLost(LIBSSH2_ERROR_SOCKET_DISCONNECT))
        #expect(SSHSession.isConnectionLost(LIBSSH2_ERROR_SOCKET_RECV))
        #expect(!SSHSession.isConnectionLost(LIBSSH2_ERROR_AUTHENTICATION_FAILED))
        #expect(!SSHSession.isConnectionLost(LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED))
        #expect(!SSHSession.isConnectionLost(LIBSSH2_ERROR_TIMEOUT))
        #expect(!SSHSession.isConnectionLost(LIBSSH2_ERROR_SOCKET_TIMEOUT))
    }

    @Test func passesIdentitiesOnlyToSsh() {
        var settings = SSHSettings(hostName: "h", user: "u", port: 23, identityFiles: ["/k.pub"], identityAgent: nil, knownHostsFile: "/kh")
        #expect(!settings.sshArguments.contains("IdentitiesOnly=yes"))
        settings.identitiesOnly = true
        #expect(settings.sshArguments.contains("IdentitiesOnly=yes"))
    }
}
