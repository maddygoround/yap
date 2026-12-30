import NIOHTTP1

public enum SecurityGuard {
    public static func validateLoopbackRequest(headers: HTTPHeaders, boundPort: Int) -> Bool {
        if headers.contains(name: "Origin") {
            return false
        }

        let hosts = headers["Host"]
        guard hosts.count == 1 else {
            return false
        }

        let host = hosts[0].lowercased()
        let allowedHosts: Set<String> = [
            "127.0.0.1",
            "127.0.0.1:\(boundPort)",
            "localhost",
            "localhost:\(boundPort)",
        ]
        return allowedHosts.contains(host)
    }
}
