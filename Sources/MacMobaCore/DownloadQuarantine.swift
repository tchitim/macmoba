// Marking files that came from a server as downloaded.
//
// Safari, Mail and AirDrop tag what they save with the quarantine attribute,
// and that tag is what makes macOS check an app, a script or a disk image the
// first time it is opened from the Finder. A file fetched over SFTP, FTP,
// ZMODEM or an RDP clipboard is exactly as untrusted as one fetched over HTTP;
// without the tag it opens with no check at all.
//
// The tag does not get in the way of ordinary use: documents open as usual,
// and anything run from a shell is unaffected. It only matters for the things
// Gatekeeper exists to look at.

import CoreServices
import Foundation

public enum DownloadQuarantine {
    /// Best effort: a volume that cannot hold the attribute is not a reason to
    /// fail a transfer.
    public static func mark(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: "MacMoba",
        ]
        try? target.setResourceValues(values)
    }

    public static func isMarked(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]))?
            .quarantineProperties != nil
    }
}
