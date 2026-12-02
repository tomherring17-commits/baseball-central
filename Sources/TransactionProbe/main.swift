import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Club: Decodable { let id: Int; let name: String }
struct Person: Decodable { let id: Int; let fullName: String? }
struct Move: Decodable { let id: Int; let person: Person?; let fromTeam: Club?; let toTeam: Club?; let date: String?; let typeDesc: String?; let description: String? }
struct Moves: Decodable { let transactions: [Move] }
func get(_ address: String) async throws -> Data {
 var r = URLRequest(url: URL(string: address)!); r.timeoutInterval = 25
 let (data,response) = try await NetworkRetry.data(for:r)
 guard let h = response as? HTTPURLResponse, h.statusCode == 200 else { throw NSError(domain:"HTTP",code:(response as? HTTPURLResponse)?.statusCode ?? -1) }
 return data
}
func inspect(_ name: String,_ address: String) async {
 do {
 let data = try await get(address)
 let body = String(decoding:data,as:UTF8.self)
 print("REVIEW \(name): \(data.count) bytes; not a validated transaction feed")
 if let json = try? JSONSerialization.jsonObject(with:data) as? [String:Any] { print("JSON keys: \(json.keys.sorted().joined(separator:", "))") }
 let plain = body.replacingOccurrences(of:"(?is)<(script|style)\\b[^>]*>.*?</\\1>",with:" ",options:.regularExpression).replacingOccurrences(of:"<[^>]+>",with:" ",options:.regularExpression).replacingOccurrences(of:"\\s+",with:" ",options:.regularExpression)
 print("Sample: \(plain.prefix(1600))")
 } catch { print("FAIL \(name): \(error)") }
}
var cal = Calendar(identifier:.gregorian); cal.timeZone = TimeZone(identifier:"America/New_York")!
let fmt = DateFormatter(); fmt.calendar = cal; fmt.timeZone = cal.timeZone; fmt.locale = Locale(identifier:"en_US_POSIX"); fmt.dateFormat = "yyyy-MM-dd"
let end = fmt.string(from:Date()); let start = fmt.string(from:cal.date(byAdding:.day,value:-30,to:Date())!)
let team = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 147
let url = "https://statsapi.mlb.com/api/v1/transactions?sportId=1&startDate=\(start)&endDate=\(end)"
do {
 let moves = try JSONDecoder().decode(Moves.self,from:await get(url)).transactions
 let usable = moves.filter { $0.person != nil && $0.date != nil && $0.typeDesc != nil && ($0.fromTeam != nil || $0.toTeam != nil) }
 print("\(usable.isEmpty ? "FAIL" : "PASS") MLB structured records: \(usable.count)/\(moves.count); unique IDs: \(Set(usable.map(\.id)).count)")
 print("Types: \(Set(usable.compactMap(\.typeDesc)).sorted().joined(separator:", "))")
 for m in usable.filter({$0.fromTeam?.id == team || $0.toTeam?.id == team}).sorted(by: {($0.date ?? "") > ($1.date ?? "")}).prefix(25) {
 print("\(m.date ?? "?") | \(m.person?.fullName ?? "?") [\(m.person?.id ?? 0)] | \(m.typeDesc ?? "?") | \(m.fromTeam?.name ?? "—") -> \(m.toTeam?.name ?? "—") | \(m.description ?? "")")
 }
} catch { print("FAIL MLB: \(error)") }
// Discovery only: no automated roster mutations or claims of parsing success.
await inspect("ESPN transactions", "https://www.espn.com/mlb/transactions")
await inspect("Spotrac transactions", "https://www.spotrac.com/mlb/transactions")
await inspect("MLB official transactions", "https://www.mlb.com/transactions")
await inspect("Yankees official press releases", "https://www.mlb.com/yankees/news/topic/yankees-press-releases")
print("External sources require schema, completion-status and usage-permission review before integration.")
