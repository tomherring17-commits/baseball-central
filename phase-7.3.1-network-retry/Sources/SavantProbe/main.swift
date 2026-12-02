import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct ProbeError: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }
// CSV parser supports quoted commas, escaped quotes, CRLF and embedded newlines.
func csv(_ input: String) throws -> [[String]] {
 let chars = Array(input.replacingOccurrences(of: "\u{FEFF}", with: "")); var rows: [[String]] = []; var row: [String] = []; var field = ""; var quoted = false; var i = 0
 while i < chars.count {
  let c = chars[i]
  if c == "\"" { if quoted && i+1 < chars.count && chars[i+1] == "\"" { field.append(c); i += 1 } else { quoted.toggle() } }
  else if !quoted && c == "," { row.append(field); field = "" }
  else if !quoted && (c == "\n" || c == "\r\n" || c == "\r") { row.append(field); if row.contains(where: {!$0.isEmpty}) { rows.append(row) }; row = []; field = "" }
  else { field.append(c) }; i += 1
 }
 guard !quoted else { throw ProbeError("Unclosed CSV quote") }; if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }; return rows
}
struct Feed { let name: String; let path: String; let query: [String:String]; let metrics: [String] }
func probe(_ feed: Feed, year: Int) async throws {
 var url = URLComponents(string: "https://baseballsavant.mlb.com/leaderboard/\(feed.path)")!; var q = feed.query; q["year"] = String(year); q["csv"] = "true"; url.queryItems = q.sorted{$0.key < $1.key}.map{URLQueryItem(name:$0.key,value:$0.value)}
 var req = URLRequest(url:url.url!); req.timeoutInterval = 35; req.setValue("text/csv, */*;q=0.5", forHTTPHeaderField:"Accept")
 let (data,response) = try await NetworkRetry.data(for:req)
 guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw ProbeError("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
 guard let body = String(data:data,encoding:.utf8), !body.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("<") else { throw ProbeError("Not CSV") }
 let rows = try csv(body); guard let header = rows.first else { throw ProbeError("Empty CSV") }
 let columns = header.map{$0.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()}; guard let id = columns.firstIndex(where:{["player_id","playerid","id","entity_id"].contains($0)}) else { throw ProbeError("Missing player ID; columns: \(header.joined(separator:", "))") }
 let found = feed.metrics.filter{columns.contains($0)}; guard !found.isEmpty else { throw ProbeError("Missing expected metrics; columns: \(header.joined(separator:", "))") }
 let valid = rows.dropFirst().filter{r in r.count == header.count && Int(r[id]) != nil && found.contains{m in columns.firstIndex(of:m).map{Double(r[$0]) != nil} ?? false}}
 guard !valid.isEmpty else { throw ProbeError("No valid player metric rows") }
 print("PASS \(feed.name): \(valid.count) rows; \(Set(valid.map{$0[id]}).count) players; metrics: \(found.joined(separator:", "))")
 print("  Columns: \(header.joined(separator:", "))")
}
let year = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? Calendar.current.component(.year,from:Date())
let feeds = [Feed(name:"Expected hitting",path:"expected_statistics",query:["type":"batter","filter":"","min":"1"],metrics:["est_woba","est_ba","est_slg","xwoba","xba","xslg"]),Feed(name:"Expected pitching",path:"expected_statistics",query:["type":"pitcher","filter":"","min":"1"],metrics:["est_woba","est_era","xera","xwoba"]),Feed(name:"Hitter contact",path:"statcast",query:["type":"batter","min":"1"],metrics:["avg_hit_speed","brl_percent","hard_hit_percent","max_hit_speed"]),Feed(name:"Pitcher contact",path:"statcast",query:["type":"pitcher","min":"1"],metrics:["avg_hit_speed","brl_percent","hard_hit_percent"]),Feed(name:"Fielding OAA",path:"outs_above_average",query:["type":"Fielder","startYear":String(year),"endYear":String(year),"split":"yes","team":"","range":"year","min":"q","pos":""],metrics:["outs_above_average","oaa","total_oaa"]),Feed(name:"Sprint speed",path:"sprint_speed",query:["min":"10","position":"","team":""],metrics:["sprint_speed"])]
var passed = 0
for feed in feeds { do { try await probe(feed,year:year); passed += 1 } catch { print("FAIL \(feed.name): \(error)") } }
print("\(passed)/\(feeds.count) Savant checks passed for \(year)")
if passed != feeds.count { exit(1) }
