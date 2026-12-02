import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Club: Decodable { let id: Int; let name: String }
struct Teams: Decodable { let teams: [Club] }
struct Person: Decodable { let id: Int; let fullName: String? }
struct Roster: Decodable { struct Entry: Decodable { let person: Person }; let roster: [Entry] }
struct Transactions: Decodable { struct Entry: Decodable { let id: Int; let person: Person?; let fromTeam: Club?; let toTeam: Club?; let description: String?; let date: String? }; let transactions: [Entry] }
struct Stats: Decodable { struct Block: Decodable { struct Split: Decodable { let player: Person?; let stat: [String: Value] }; let splits: [Split] }; let stats: [Block] }
enum Value: Decodable { case string(String), number(Double), boolean(Bool), other; init(from decoder: Decoder) throws { let c = try decoder.singleValueContainer(); if let v = try? c.decode(String.self) { self = .string(v) } else if let v = try? c.decode(Bool.self) { self = .boolean(v) } else if let v = try? c.decode(Double.self) { self = .number(v) } else { self = .other } } }
struct Schedule: Decodable { struct Day: Decodable { struct Game: Decodable { let gamePk: Int; let gameDate: String }; let games: [Game] }; let dates: [Day] }
struct Standings: Decodable { struct Division: Decodable { struct Record: Decodable { let team: Club; let wins: Int; let losses: Int }; let teamRecords: [Record] }; let records: [Division] }
func fetch<T: Decodable>(_ type: T.Type, _ path: String, _ query: [String:String]) async throws -> T {
 var url = URLComponents(string: "https://statsapi.mlb.com/api/v1/\(path)")!; url.queryItems = query.sorted(by: {$0.key < $1.key}).map { URLQueryItem(name:$0.key,value:$0.value) }; var request = URLRequest(url:url.url!); request.timeoutInterval = 20
 let (data,response) = try await NetworkRetry.data(for:request); guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }; return try JSONDecoder().decode(type,from:data)
}
func check(_ name: String, _ run: () async throws -> Int) async -> Bool { do { let count = try await run(); print("PASS \(name): \(count) records\(count == 0 ? " (empty; investigate if unexpected)" : "")"); return true } catch { print("FAIL \(name): \(error)"); return false } }
let args = CommandLine.arguments
let team = args.count > 1 ? args[1] : "147"
var calendar = Calendar(identifier:.gregorian); calendar.timeZone = TimeZone(identifier:"America/New_York")!
let now = Date(); let year = args.count > 2 ? args[2] : String(calendar.component(.year,from:now))
let fmt = DateFormatter(); fmt.calendar = calendar; fmt.timeZone = calendar.timeZone; fmt.locale = Locale(identifier:"en_US_POSIX"); fmt.dateFormat = "yyyy-MM-dd"
let start = fmt.string(from:calendar.date(byAdding:.day,value:-120,to:now)!)
let end = fmt.string(from:now)
var results: [Bool] = []
results.append(await check("Teams") { try await fetch(Teams.self,"teams",["sportId":"1","season":year]).teams.count })
for kind in ["active","40Man"] { results.append(await check("Roster \(kind)") { try await fetch(Roster.self,"teams/\(team)/roster",["rosterType":kind]).roster.count }) }
results.append(await check("Transactions") { try await fetch(Transactions.self,"transactions",["teamId":team,"startDate":start,"endDate":end]).transactions.count })
for group in ["hitting","pitching","fielding"] { results.append(await check("Stats \(group)") { try await fetch(Stats.self,"stats",["stats":"season","group":group,"season":year,"sportIds":"1","teamId":team,"playerPool":"ALL","limit":"1000","gameType":"R"]).stats.reduce(0){$0+$1.splits.count} }) }
results.append(await check("Schedule") { try await fetch(Schedule.self,"schedule",["sportId":"1","teamId":team,"season":year,"gameType":"R"]).dates.reduce(0){$0+$1.games.count} })
results.append(await check("Standings") { try await fetch(Standings.self,"standings",["leagueId":"103,104","season":year,"standingsTypes":"regularSeason"]).records.reduce(0){$0+$1.teamRecords.count} })
print("\(results.filter{$0}.count)/\(results.count) checks passed")
if results.contains(false) { exit(1) }
