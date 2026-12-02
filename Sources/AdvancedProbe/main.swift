import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

typealias Obj = [String: Any]
func rows(_ obj: Obj) -> [Obj] { (obj["stats"] as? [Obj] ?? []).flatMap { $0["splits"] as? [Obj] ?? [] } }
func number(_ value: Any?) -> Double? { if let n = value as? NSNumber { return n.doubleValue }; if let s = value as? String { return Double(s) }; return nil }
func check(_ condition: Bool) { precondition(condition) }
check(rows(["stats": [["splits": [["stat": ["gamesStarted": 12]]]]]]).count == 1)
check(number(nil) == nil && number(".280") == 0.28)
print("PASS response extraction and missing value handling (synthetic)")
func fetch(_ path: String) async throws -> Obj {
 let url = URL(string: "https://statsapi.mlb.com/api/v1/" + path)!
 var request = URLRequest(url: url); request.timeoutInterval = 25
 let (data, response) = try await NetworkRetry.data(for: request)
 guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
 guard let obj = try JSONSerialization.jsonObject(with: data) as? Obj else { throw URLError(.cannotParseResponse) }; return obj
}
func probe(_ name: String, _ path: String, _ extract: (Obj) -> [Obj]) async {
 do { let result = extract(try await fetch(path)); print("\(result.isEmpty ? "REVIEW" : "PASS") \(name): \(result.count) rows")
 if let first = result.first { print("  keys: \(first.keys.sorted().joined(separator: ", "))"); if let stat = first["stat"] as? Obj { print("  stat keys: \(stat.keys.sorted().joined(separator: ", "))") } }
 } catch { print("REVIEW \(name): \(error)") }
}
if CommandLine.arguments.contains("--live") {
 var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
 let now = Date(); let year = cal.component(.year, from: now) - (cal.component(.month, from: now) < 3 ? 1 : 0)
 for y in (year-2)...year { for group in ["hitting", "pitching", "fielding"] { await probe("\(y) \(group) Yankees", "stats?stats=season&group=\(group)&season=\(y)&sportIds=1&teamId=147&playerPool=ALL&limit=1000", rows) } }
 await probe("hitter platoon splits", "people/592450/stats?stats=statSplits&group=hitting&season=\(year)&sitCodes=vl,vr", rows)
 await probe("pitcher usage game logs", "people/543037/stats?stats=gameLog&group=pitching&season=\(year)", rows)
 await probe("player handedness", "people/592450", { $0["people"] as? [Obj] ?? [] })
 await probe("40-man roster status", "teams/147/roster?rosterType=40Man", { $0["roster"] as? [Obj] ?? [] })
 await probe("minor league hitting sample", "people/592450/stats?stats=yearByYear&group=hitting&sportIds=11,12,13,14", rows)
 do { let schedule = try await fetch("schedule?sportId=1&teamId=147&season=\(year)&gameType=R"); let games = (schedule["dates"] as? [Obj] ?? []).flatMap { $0["games"] as? [Obj] ?? [] }; if let id = games.last(where: { ($0["status"] as? Obj)?["abstractGameState"] as? String == "Final" })?["gamePk"] as? Int { await probe("completed game batting orders", "game/\(id)/boxscore", { obj in let teams = obj["teams"] as? Obj ?? [:]; return ["home","away"].compactMap { teams[$0] as? Obj }.filter { !($0["battingOrder"] as? [Int] ?? []).isEmpty } }) } else { print("REVIEW no completed game") } } catch { print("REVIEW schedule: \(error)") }
} else { print("Run --live to test MLB endpoints. No network requests made.") }
