import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Member: Codable {let id:Int;let name:String;let team:Int;let pending:Bool}
struct Roster: Codable {let updated:Date;let projected:[Int:Member]}
struct Row: Codable {let player:Int;let season:Int;let sport:Int;let group:String;let position:String?;let metrics:[String:Double]}
struct Profile: Codable {let member:Member;let rows:[Row];let evidenceScore:Double?;let confidence:Double}
struct Output: Codable {let updated:Date;let rosterUpdated:Date;let profiles:[Int:Profile];let warnings:[String];let evidenceSeasons:[Int]?}
struct Stats: Codable {let rosterUpdated:Date;let seasons:[Int]}
typealias Obj = [String:Any]
func parse(_ obj:Obj,_ year:Int,_ sport:Int,_ group:String)->[Row] {
 (obj["stats"] as? [Obj] ?? []).flatMap{$0["splits"] as? [Obj] ?? []}.compactMap {r in
 guard let id=(r["player"] as? Obj)?["id"] as? Int,let stat=r["stat"] as? Obj else{return nil}
 if let actual=(r["sport"] as? Obj)?["id"] as? Int,actual != sport{return nil}
 var m=stat.compactMapValues {v -> Double? in let n=(v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init);return n.flatMap{$0.isFinite ? $0:nil}}
 if let ip=stat["inningsPitched"] as? String {let p=ip.split(separator:".");if let a=p.first.flatMap({Int($0)}),p.count<=2,let b=(p.count==2 ? Int(p[1]):0),(0...2).contains(b){m["inningsOuts"]=Double(a*3+b)}}
 return Row(player:id,season:year,sport:sport,group:group,position:(r["position"] as? Obj)?["abbreviation"] as? String,metrics:m)
 }
}
func clamp(_ x:Double)->Double{max(0,min(100,x))}
func evaluate(_ rows:[Row],_ year:Int)->(Double?,Double){
 var total=0.0,weight=0.0
 for group in ["hitting","pitching"] {for age in 0...2 {for sport in 11...14 {
 let key=group=="hitting" ? "plateAppearances":"inningsOuts"
 guard let r=rows.filter({$0.group==group && $0.season==year-age && $0.sport==sport}).max(by:{($0.metrics[key] ?? 0)<($1.metrics[key] ?? 0)}),let n=r.metrics[key],n>0 else{continue}
 guard let value=r.metrics[group=="hitting" ? "ops":"era"] else{continue}
 let perf=group=="hitting" ? clamp((value-0.5)*200):clamp((6-value)*25)
 let level=[11:1.0,12:0.8,13:0.6,14:0.45][sport]!
 let w=[1.0,0.65,0.4][age]*level*min(1,n/(group=="hitting" ? 300:240))
 total += (perf*0.7+level*100*0.3)*w;weight += w
 }}}
 return weight>0 ? (35+(total/weight-35)*min(1,weight),min(1,weight/2)): (nil,0)
}
let fixture=parse(["stats":[["splits":[["player":["id":7],"stat":["ops":".900","plateAppearances":300]]]]]],2026,11,"hitting")
precondition(fixture.count==1 && evaluate(fixture,2026).0!>60 && evaluate([],2026).0==nil)
let tiny=Row(player:7,season:2026,sport:14,group:"hitting",position:nil,metrics:["ops":1.2,"plateAppearances":5]);precondition(evaluate([tiny],2026).0!<40)
print("PASS minor league parsing, level weighting, sample shrinkage and missing evidence")
if !CommandLine.arguments.contains("--live"){exit(0)}
do {
 let root=URL(fileURLWithPath:"refresh-cache");let id=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8);guard UUID(uuidString:id) != nil else{throw NSError(domain:"Invalid cache pointer",code:1)}
 let dir=root.appendingPathComponent("generations").appendingPathComponent(id)
 let roster=try JSONDecoder().decode(Roster.self,from:Data(contentsOf:dir.appendingPathComponent("roster-snapshot.json")))
 let statURL=dir.appendingPathComponent(FileManager.default.fileExists(atPath:dir.appendingPathComponent("statistics-snapshot.json").path) ? "statistics-snapshot.json":"statistics-partial.json")
 let stats=try JSONDecoder().decode(Stats.self,from:Data(contentsOf:statURL));guard stats.rosterUpdated==roster.updated,let year=stats.seasons.max() else{throw NSError(domain:"Mismatched roster and statistics",code:2)}
 var all:[Row]=[];var warnings:[String]=[]
 var collected=Date()
 let prior = try? JSONDecoder().decode(Output.self,from:Data(contentsOf:URL(fileURLWithPath:"prospect-evidence-input.json")))
 let reusable = prior.flatMap { old -> Output? in
  let age=Date().timeIntervalSince(old.updated)
  guard age >= 0, age < 86400, old.warnings.isEmpty, old.evidenceSeasons == stats.seasons,
    Set(old.profiles.keys)==Set(roster.projected.keys),
    old.profiles.allSatisfy({ key, profile in
      profile.member.id == key && profile.member.team == roster.projected[key]?.team && profile.member.pending == roster.projected[key]?.pending && profile.rows.allSatisfy { $0.player == key && stats.seasons.contains($0.season) && (11...14).contains($0.sport) && ["hitting","pitching","fielding"].contains($0.group) }
    }), old.profiles.values.contains(where:{ !$0.rows.isEmpty }) else { return nil }
  return old
 }
 if let old=reusable {
  collected=old.updated;all=old.profiles.values.flatMap{$0.rows}
  print("PROSPECT CACHE HIT: reuse evidence and rebuild current roster profiles")
 } else {
 print("PROSPECT CACHE REFRESH: missing, expired or incompatible evidence")
 for y in stats.seasons {for sport in 11...14 {for group in ["hitting","pitching","fielding"] {do {
 var c=URLComponents(string:"https://statsapi.mlb.com/api/v1/stats")!;c.queryItems=["stats":"season","group":group,"season":String(y),"sportIds":String(sport),"playerPool":"ALL","limit":"10000"].map{URLQueryItem(name:$0.key,value:$0.value)}
 var req=URLRequest(url:c.url!);req.timeoutInterval=35;let(d,r)=try await NetworkRetry.data(for:req);guard (r as? HTTPURLResponse)?.statusCode==200 else{throw NSError(domain:"HTTP failure",code:3)}
 let obj=try JSONSerialization.jsonObject(with:d) as? Obj ?? [:];let rows=parse(obj,y,sport,group);guard !rows.isEmpty else{throw NSError(domain:"Empty feed",code:4)}
 if rows.count>=10000{warnings.append("Possible truncated feed \(y) \(sport) \(group)")}
 all += rows.filter{roster.projected[$0.player] != nil};print("PASS \(y) sport \(sport) \(group): \(rows.count)")
 }catch{warnings.append("\(y) sport \(sport) \(group): \(error)")}}}}
 }
 let grouped=Dictionary(grouping:all,by:{$0.player});guard !grouped.isEmpty else{throw NSError(domain:"No matched minor league data",code:5)}
 let profiles=roster.projected.mapValues{m in let rows=grouped[m.id] ?? [];let (score,confidence)=evaluate(rows,year);return Profile(member:m,rows:rows,evidenceScore:score,confidence:confidence)}
 for p in profiles.values.filter({$0.member.team==147 && $0.evidenceScore != nil}).sorted(by:{($0.evidenceScore ?? 0)>($1.evidenceScore ?? 0)}).prefix(15){print("YANKEES \(p.member.name): evidence \(String(format:"%.1f",p.evidenceScore!)), confidence \(String(format:"%.0f",p.confidence*100))%")}
 for w in warnings{print("REVIEW \(w)")};let path=warnings.isEmpty ? "prospect-snapshot.json":"prospect-partial.json"
 try JSONEncoder().encode(Output(updated:collected,rosterUpdated:roster.updated,profiles:profiles,warnings:warnings,evidenceSeasons:stats.seasons)).write(to:URL(fileURLWithPath:path),options:.atomic)
 print("Saved \(path): \(grouped.count)/\(profiles.count) with minor league rows; \(warnings.count) warnings")
}catch{print("FAIL \(error)");exit(1)}
