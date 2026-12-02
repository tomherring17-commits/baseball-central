import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
public enum NetworkRetry {
 public static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
  let waits: [Double] = [5,15,30]
  let transient: Set<URLError.Code> = [.timedOut,.networkConnectionLost,.notConnectedToInternet,.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed,.resourceUnavailable]
  guard ["GET","HEAD"].contains(request.httpMethod ?? "GET") else { return try await URLSession.shared.data(for: request) }
  for attempt in 0...waits.count {
   try Task.checkCancellation()
   var delay = attempt < waits.count ? waits[attempt] : 0
   do {
    let result = try await URLSession.shared.data(for: request)
    guard let http = result.1 as? HTTPURLResponse, [408,429,500,502,503,504].contains(http.statusCode), attempt < waits.count else { return result }
    if let header = http.value(forHTTPHeaderField: "Retry-After") {
     let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
     if let seconds = Double(header), seconds.isFinite, seconds >= 0 { delay = max(delay,seconds) }
     else if let date = formatter.date(from: header) { delay = max(delay,date.timeIntervalSinceNow) }
     if delay > 60 { return result }
    }
   } catch {
    try Task.checkCancellation()
    guard attempt < waits.count, let e = error as? URLError, transient.contains(e.code) else { throw error }
   }
   print("NETWORK RETRY: \(request.url?.host ?? "unknown") attempt \(attempt+2)/4 in \(Int(delay))s")
   try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
  }
  throw URLError(.unknown)
 }
}
