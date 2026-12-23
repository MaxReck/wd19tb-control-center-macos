import Foundation

/// On-demand, strictly read-only check against the Linux Vendor Firmware Service (LVFS)
/// for Dell WD19TB firmware metadata. Never called automatically; only runs on explicit user click.
public final class LVFSUpdateChecker: Sendable {
    public init() {}

    public func checkLatestWD19TBFirmware(installedECVersion: String) async -> LVFSCheckResult {
        let searchURL = URL(string: "https://fwupd.org/lvfs/devices/com.dell.wd19.firmware")!
        let apiURL = URL(string: "https://fwupd.org/lvfs/search?value=WD19TB")!

        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 12
        request.setValue("WD19TB-Control-Center-macOS/2.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return LVFSCheckResult(
                    checkedAt: Date(),
                    latestVersion: "Unknown",
                    summary: "Could not reach LVFS catalog. Check manually on Dell Support or fwupd.org.",
                    releaseURL: searchURL.absoluteString,
                    errorMessage: "HTTP status \((response as? HTTPURLResponse)?.statusCode ?? 0)"
                )
            }

            let html = String(data: data, encoding: .utf8) ?? ""
            // Extract Dell WD19 package / EC version patterns like 01.01.xx.xx or 01.00.xx.xx
            let regex = try? NSRegularExpression(pattern: #"\b01\.0[0-9]\.[0-9]{2}\.[0-9]{2}\b"#)
            let range = NSRange(html.startIndex..., in: html)
            let matches = regex?.matches(in: html, range: range).compactMap { m -> String? in
                Range(m.range, in: html).map { String(html[$0]) }
            } ?? []

            let uniqueSorted = Array(Set(matches)).sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending })
            let latest = uniqueSorted.first ?? installedECVersion

            let summary: String
            if latest.compare(installedECVersion, options: .numeric) == .orderedDescending {
                summary = "Newer Dell WD19 firmware (\(latest)) appears on LVFS vs installed EC \(installedECVersion). Updating requires Windows or Linux fwupd."
            } else {
                summary = "Your installed EC firmware (\(installedECVersion)) matches or exceeds the latest LVFS listing (\(latest))."
            }

            return LVFSCheckResult(
                checkedAt: Date(),
                latestVersion: latest,
                summary: summary,
                releaseURL: "https://fwupd.org/lvfs/search?value=WD19TB",
                errorMessage: nil
            )
        } catch {
            return LVFSCheckResult(
                checkedAt: Date(),
                latestVersion: "Offline",
                summary: "Network check failed (offline or blocked). Installed EC: \(installedECVersion).",
                releaseURL: "https://fwupd.org/lvfs/search?value=WD19TB",
                errorMessage: error.localizedDescription
            )
        }
    }
}
