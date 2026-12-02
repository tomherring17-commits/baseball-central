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
struct Member: Codable {let id:Int;let name:String;let team:Int;let pending:Bool}
struct Roster: Codable {let updated:Date;let projected:[Int:Member]}
struct MetricRow: Codable {let player:Int;let season:Int;let source:String;let group:String;let position:String?;let metrics:[String:Double]}
struct Profile: Codable {let member:Member;let rows:[MetricRow]}
struct Output: Codable {let updated:Date;let rosterUpdated:Date;let seasons:[Int];let profiles:[Int:Profile];let warnings:[String];let sourceStatus:[String:DatasetStatus]}
typealias Obj = [String:Any]
func numeric(_ v:Any)->Double? {let n = (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init);return n.flatMap{$0.isFinite ? $0:nil}}
func mlbRows(_ obj:Obj,_ year:Int,_ group:String)->[MetricRow] {
 (obj["stats"] as? [Obj] ?? []).flatMap{$0["splits"] as? [Obj] ?? []}.compactMap {r in
 guard let id=(r["player"] as? Obj)?["id"] as? Int,let stats=r["stat"] as? Obj else{return nil}
 var metrics=stats.compactMapValues(numeric)
 if group == "pitching" || group == "fielding" {let key=group == "pitching" ? "inningsPitched":"innings";if let ip=stats[key] as? String {let parts=ip.split(separator:".");if let whole=parts.first.flatMap({Int($0)}),parts.count<=2 {let fraction=parts.count==2 ? Int(parts[1]) : 0;if let f=fraction,(0...2).contains(f){metrics["inningsOuts"]=Double(whole*3+f)}}};metrics.removeValue(forKey:key)}
 return MetricRow(player:id,season:year,source:"MLB",group:group,position:(r["position"] as? Obj)?["abbreviation"] as? String,metrics:metrics)
 }
}
func savantRows(_ body:String,_ year:Int,_ group:String)throws->[MetricRow] {
 let rows=try csv(body);guard let h=rows.first,let idx=h.firstIndex(of:"player_id") else{throw ProbeError("Missing player_id")}
 return rows.dropFirst().compactMap{r in guard r.count==h.count,let id=Int(r[idx]) else{return nil};var m:[String:Double]=[:];for (k,v) in zip(h,r) where !["player_id","year","team_id"].contains(k) {if let n=Double(v),n.isFinite{m[k]=n}};return MetricRow(player:id,season:year,source:"Savant",group:group,position:h.firstIndex(of:"primary_pos_formatted").map{r[$0]},metrics:m)}
}
func get(_ url:URL) async throws -> Data {var req=URLRequest(url:url);req.timeoutInterval=35;let(d,r)=try await NetworkRetry.data(for:req);guard (r as? HTTPURLResponse)?.statusCode==200 else{throw ProbeError("HTTP failure")};return d}
func endpoint(_ base:String,_ q:[String:String])->URL {var c=URLComponents(string:base)!;c.queryItems=q.sorted{$0.key<$1.key}.map{URLQueryItem(name:$0.key,value:$0.value)};return c.url!}
// Cache complete parsed source datasets, before joining to the current roster.
struct CachedDataset: Codable { let fetched: Date; let rows: [MetricRow] }
struct SourceCache: Codable { var version = 1; var datasets: [String: CachedDataset] = [:] }
func cacheKey(_ source:String,_ year:Int,_ group:String)->String { "\(source)|\(year)|\(group)" }
func reusable(_ entry:CachedDataset?, source:String, year:Int, group:String, activeYear:Int, now:Date)->Bool {
 guard year < activeYear, let entry, !entry.rows.isEmpty else{return false}
 let age=now.timeIntervalSince(entry.fetched)
 let ttl:Double = year == activeYear-1 ? 7*86400 : 30*86400
 return age >= 0 && age < ttl && entry.rows.allSatisfy{$0.player > 0 && $0.source == source && $0.season == year && $0.group == group}
}
struct DatasetStatus: Codable { let fetched: Date; let mode: String }
func compatible(_ entry:CachedDataset?, source:String, year:Int, group:String, activeYear:Int, now:Date)->Bool {
 guard let entry, year <= activeYear, !entry.rows.isEmpty else{return false}
 let age=now.timeIntervalSince(entry.fetched)
 let limit:Double = year == activeYear ? 48*3600 : 90*86400
 return age >= 0 && age < limit && entry.rows.contains{!$0.metrics.isEmpty} && entry.rows.allSatisfy{$0.player > 0 && $0.source == source && $0.season == year && $0.group == group}
}
// Conservative calendar approximation; March through October use the shorter interval.
func activeTTL(_ now:Date)->Double {
 var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"America/New_York")!
 return (3...10).contains(cal.component(.month,from:now)) ? 3*3600 : 24*3600
}
func activeReusable(_ entry:CachedDataset?,source:String,year:Int,group:String,activeYear:Int,now:Date,force:Bool)->Bool {
 guard !force,year == activeYear,let entry,compatible(entry,source:source,year:year,group:group,activeYear:activeYear,now:now) else{return false}
 return now.timeIntervalSince(entry.fetched) < activeTTL(now)
}
func dataset(_ cache:inout SourceCache, status:inout [String:DatasetStatus], source:String, year:Int, group:String, activeYear:Int, forceActive:Bool = true, fetch:() async throws -> [MetricRow]) async throws -> [MetricRow] {
 let key=cacheKey(source,year,group)
 if reusable(cache.datasets[key],source:source,year:year,group:group,activeYear:activeYear,now:Date()),let entry=cache.datasets[key] {
  status[key]=DatasetStatus(fetched:entry.fetched,mode:"historical-cache")
  print("HISTORICAL CACHE HIT: \(source) \(year) \(group): \(entry.rows.count) rows");return entry.rows
 }
 if activeReusable(cache.datasets[key],source:source,year:year,group:group,activeYear:activeYear,now:Date(),force:forceActive),let entry=cache.datasets[key] {
  status[key]=DatasetStatus(fetched:entry.fetched,mode:"active-cache")
  print("ACTIVE CACHE HIT: \(source) \(year) \(group): \(entry.rows.count) rows");return entry.rows
 }
 do {
  let rows=try await fetch()
  let entry=CachedDataset(fetched:Date(),rows:rows)
  guard compatible(entry,source:source,year:year,group:group,activeYear:activeYear,now:Date()) else{throw ProbeError("Invalid source rows")}
  cache.datasets[key]=entry;status[key]=DatasetStatus(fetched:entry.fetched,mode:"fresh")
  print("\(year < activeYear ? "HISTORICAL CACHE UPDATED" : "ACTIVE CACHE UPDATED"): \(source) \(year) \(group)")
  return rows
 } catch {
  guard compatible(cache.datasets[key],source:source,year:year,group:group,activeYear:activeYear,now:Date()),let entry=cache.datasets[key] else{throw error}
  status[key]=DatasetStatus(fetched:entry.fetched,mode:"fallback")
  print("VERIFIED FALLBACK: \(source) \(year) \(group); fetched \(entry.fetched); reason: \(error)")
  return entry.rows
 }
}
let fixture=mlbRows(["stats":[["splits":[["player":["id":7],"stat":["era":"3.20","inningsPitched":"12.2","whip":"--","wins":0]]]]]],2026,"pitching")
precondition(fixture.count==1 && fixture[0].metrics["inningsOuts"]==38 && fixture[0].metrics["whip"]==nil && fixture[0].metrics["wins"]==0)
let sample=try savantRows("player_id,est_woba,year\n7,.350,2026\n8,,2026",2026,"expected hitting")
precondition(sample.count==2 && sample[1].metrics["est_woba"]==nil)
let member=Member(id:7,name:"Fixture",team:136,pending:true);let profile=Profile(member:member,rows:fixture+sample.filter{$0.player==member.id});precondition(profile.rows.count==2 && profile.member.team==136)
print("PASS player-ID joins, missing vs zero, innings conversion and CSV fixtures")
let cacheNow=Date();let cached=CachedDataset(fetched:cacheNow,rows:fixture)
precondition(reusable(cached,source:"MLB",year:2026,group:"pitching",activeYear:2027,now:cacheNow))
precondition(!reusable(cached,source:"MLB",year:2026,group:"pitching",activeYear:2026,now:cacheNow))
precondition(!reusable(cached,source:"MLB",year:2026,group:"pitching",activeYear:2027,now:cacheNow.addingTimeInterval(7*86400)))
precondition(reusable(cached,source:"MLB",year:2026,group:"pitching",activeYear:2028,now:cacheNow.addingTimeInterval(8*86400)))
precondition(!reusable(cached,source:"MLB",year:2026,group:"pitching",activeYear:2028,now:cacheNow.addingTimeInterval(30*86400)))
precondition(!reusable(cached,source:"Savant",year:2026,group:"pitching",activeYear:2027,now:cacheNow))
precondition(activeReusable(cached,source:"MLB",year:2026,group:"pitching",activeYear:2026,now:cacheNow,force:false))
precondition(!activeReusable(cached,source:"MLB",year:2026,group:"pitching",activeYear:2026,now:cacheNow,force:true))
precondition(!activeReusable(cached,source:"MLB",year:2026,group:"pitching",activeYear:2026,now:cacheNow.addingTimeInterval(86400),force:false))
print("PASS active cache scheduling fixtures")
print("PASS historical cache age, season and source fixtures")
if !CommandLine.arguments.contains("--live") {
var testCache=SourceCache();var testStatus:[String:DatasetStatus]=[:]
let testKey=cacheKey("MLB",2026,"pitching")
let oldDate=Date().addingTimeInterval(-3600)
testCache.datasets[testKey]=CachedDataset(fetched:oldDate,rows:fixture)
let fallback=try await dataset(&testCache,status:&testStatus,source:"MLB",year:2026,group:"pitching",activeYear:2026){throw ProbeError("Simulated outage")}
precondition(fallback.count==1 && testStatus[testKey]?.mode=="fallback" && testCache.datasets[testKey]?.fetched==oldDate)
_ = try await dataset(&testCache,status:&testStatus,source:"MLB",year:2026,group:"pitching",activeYear:2026){fixture}
precondition(testStatus[testKey]?.mode=="fresh")
for bad in [nil,CachedDataset(fetched:Date().addingTimeInterval(-49*3600),rows:fixture),CachedDataset(fetched:Date(),rows:sample)] as [CachedDataset?] {
 testCache.datasets[testKey]=bad
 do {_ = try await dataset(&testCache,status:&testStatus,source:"MLB",year:2026,group:"pitching",activeYear:2026){throw ProbeError("Simulated outage")};fatalError("Unsafe fallback")}catch{}
}
print("PASS fallback timestamp, recovery, missing, expired and incompatible cache fixtures")
}
if !CommandLine.arguments.contains("--live") {print("Run --live after RosterProbe --live; optionally --savant where permitted.");exit(0)}
do {
 let roster=try JSONDecoder().decode(Roster.self,from:Data(contentsOf:URL(fileURLWithPath:"roster-snapshot.json")))
 var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"America/New_York")!;let now=Date();let year=cal.component(.year,from:now)-(cal.component(.month,from:now)<3 ? 1:0);let seasons=Array((year-2)...year)
 let cacheURL=URL(fileURLWithPath:"historical-statistics-cache.json")
 var cache=(try? JSONDecoder().decode(SourceCache.self,from:Data(contentsOf:cacheURL))) ?? SourceCache()
 if cache.version != 1 {cache=SourceCache()}
 cache.datasets=cache.datasets.filter{_,entry in entry.rows.first.map{seasons.contains($0.season) && $0.season <= year} ?? false}
 var status:[String:DatasetStatus]=[:];var all:[MetricRow]=[];var warnings:[String]=[]
 for y in seasons {for group in ["hitting","pitching","fielding"] {do {
 let url=endpoint("https://statsapi.mlb.com/api/v1/stats",["stats":"season","group":group,"season":String(y),"sportIds":"1","playerPool":"ALL","limit":"10000"])
 let rows=try await dataset(&cache,status:&status,source:"MLB",year:y,group:group,activeYear:year,forceActive:CommandLine.arguments.contains("--retry-degraded")){let obj=try JSONSerialization.jsonObject(with:await get(url)) as? Obj ?? [:];return mlbRows(obj,y,group)};all += rows;print("PASS MLB \(y) \(group): \(rows.count) rows")
 }catch{warnings.append("MLB \(y) \(group): \(error)")}}}
 if CommandLine.arguments.contains("--savant") {for y in seasons {let feeds=[Feed(name:"expected hitting",path:"expected_statistics",query:["type":"batter","filter":"","min":"1"],metrics:[]),Feed(name:"expected pitching",path:"expected_statistics",query:["type":"pitcher","filter":"","min":"1"],metrics:[]),Feed(name:"hitter contact",path:"statcast",query:["type":"batter","min":"1"],metrics:[]),Feed(name:"pitcher contact",path:"statcast",query:["type":"pitcher","min":"1"],metrics:[]),Feed(name:"OAA",path:"outs_above_average",query:["type":"Fielder","startYear":String(y),"endYear":String(y),"split":"yes","team":"","range":"year","min":"q","pos":""],metrics:[]),Feed(name:"sprint",path:"sprint_speed",query:["min":"10","position":"","team":""],metrics:[])]
 for f in feeds {do{var q=f.query;q["year"]=String(y);q["csv"]="true";let rows=try await dataset(&cache,status:&status,source:"Savant",year:y,group:f.name,activeYear:year,forceActive:CommandLine.arguments.contains("--retry-degraded")){let d=try await get(endpoint("https://baseballsavant.mlb.com/leaderboard/"+f.path,q));return try savantRows(String(decoding:d,as:UTF8.self),y,f.name)};all += rows;print("PASS Savant \(y) \(f.name): \(rows.count) rows")}catch{warnings.append("Savant \(y) \(f.name): \(error)")}}}} else {warnings.append("Savant not requested")}
 let grouped=Dictionary(grouping:all,by:{$0.player});let profiles=roster.projected.mapValues{Profile(member:$0,rows:grouped[$0.id] ?? [])};let covered=profiles.values.filter{!$0.rows.isEmpty}.count
 print("COVERAGE \(covered)/\(profiles.count) projected players; \(profiles.count-covered) without statistics")
 for w in warnings{print("REVIEW \(w)")}
 guard covered>0 else{throw ProbeError("No joined statistics")}
 let out=Output(updated:Date(),rosterUpdated:roster.updated,seasons:seasons,profiles:profiles,warnings:warnings,sourceStatus:status)
 if warnings.isEmpty || warnings == ["Savant not requested"] {try JSONEncoder().encode(cache).write(to:cacheURL,options:.atomic)}
 let path=warnings.isEmpty ? "statistics-snapshot.json":"statistics-partial.json";try JSONEncoder().encode(out).write(to:URL(fileURLWithPath:path),options:.atomic);print("Saved \(path)")
}catch{print("FAIL \(error)");exit(1)}
