import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Rank: Codable {let player:Int;let name:String;let team:Int;let position:String;let pending:Bool;let status:String;let score:Double?;let confidence:Double; var evidence:String? = nil}
struct Rankings: Codable {let rosterUpdated:Date;let rankings:[Rank];let warnings:[String]}
struct Club: Codable {let id:Int;let name:String}
struct Roster: Codable {let updated:Date;let clubs:[Club]}
struct Slot: Codable {let position:String;let starter:Rank?;let backups:[Rank];let alternateStarters:[Rank]}
struct Lineup: Codable {let team:Int;let name:String;let slots:[Slot];let benchCandidates:[Rank];let filled:Int;let totalScore:Double}
struct Output: Codable {let mode:String;let rosterUpdated:Date;let updated:Date;let teams:[Lineup];let warnings:[String]}
let positions=["C","1B","2B","3B","SS","LF","CF","RF","DH"]
struct Choice {var score:Double;var picks:[Int:Rank]}
func better(_ a:Choice,_ b:Choice)->Bool {
 if abs(a.score-b.score)>0.0000001{return a.score>b.score}
 for i in positions.indices {let x=a.picks[i]?.player ?? Int.max;let y=b.picks[i]?.player ?? Int.max;if x != y{return x<y}}
 return false
}
func lineup(_ club:Club,_ input:[Rank])->Lineup {
 let rows=input.filter{$0.team==club.id && positions.contains($0.position)}
 let ranked=rows.filter{$0.score != nil}
 // Dynamic programming over position masks: each player is processed once.
 var dp=[0:Choice(score:0,picks:[:])]
 for id in Set(ranked.map{$0.player}).sorted(){
  var next=dp
  for (mask,choice) in dp {for r in ranked where r.player==id {
   let i=positions.firstIndex(of:r.position)!;let bit=1<<i
   if mask & bit != 0 {continue}
   var c=choice;c.score += r.score!;c.picks[i]=r
   let key=mask|bit
   if next[key].map({better(c,$0)}) ?? true {next[key]=c}
  }}
  dp=next
 }
 let best=dp.values.reduce(Choice(score:0,picks:[:])){a,b in b.picks.count>a.picks.count || (b.picks.count==a.picks.count && better(b,a)) ? b:a}
 let used=Set(best.picks.values.map{$0.player})
 func sorted(_ r:[Rank])->[Rank]{r.sorted{if ($0.score ?? -1) != ($1.score ?? -1){return ($0.score ?? -1)>($1.score ?? -1)};return $0.player<$1.player}}
 let slots=positions.enumerated().map{i,p in Slot(position:p,starter:best.picks[i],backups:sorted(rows.filter{$0.position==p && !used.contains($0.player)}),alternateStarters:sorted(rows.filter{$0.position==p && used.contains($0.player) && $0.player != best.picks[i]?.player}))}
 var seen=Set<Int>();let bench=sorted(rows.filter{!used.contains($0.player)}).filter{seen.insert($0.player).inserted}
 return Lineup(team:club.id,name:club.name,slots:slots,benchCandidates:bench,filled:used.count,totalScore:best.score)
}

struct Start: Codable {let player:Int;let position:String;let order:Int}
struct Observation: Codable {let game:Int;let date:String;let team:Int;let starts:[Start]}
struct Usage: Codable {let player:Int;let team:Int;let position:String;let last7:Int;let last15:Int;let last30:Int;let observed7:Int;let observed15:Int;let observed30:Int;let previousClubStarts:Int}
struct UsageSnapshot: Codable {let rosterUpdated:Date;let season:Int;let observations:[Observation];let usage:[Usage];let warnings:[String]}
struct MetricRow: Codable {let season:Int;let source:String;let group:String;let position:String?;let metrics:[String:Double]}
struct Profile: Codable {let rows:[MetricRow]}
struct Stats: Codable {let rosterUpdated:Date;let profiles:[Int:Profile]}
func role(_ rows:[MetricRow],_ pos:String,_ year:Int)->Double? {
 var sum=0.0, weight=0.0
 for (age,w) in [0.55,0.30,0.15].enumerated(){
  let season=rows.filter{$0.source=="MLB" && $0.season==year-age}
  let field=season.filter{$0.group=="fielding" && $0.position?.uppercased()==pos}
  let starts=field.compactMap{$0.metrics["gamesStarted"] ?? $0.metrics["inningsOuts"].map{$0/27}}.max()
  let value:Double?
  if pos=="DH" {value=starts} else {value=starts}
  if let v=value {sum += w*min(100,max(0,v/130*100));weight += w}
 }
 return weight>0 ? sum/weight:nil
}
func likely(_ r:Rank,_ u:Usage?,_ observations:[Observation],_ history:Double? = nil)->Rank {
 let own=observations.filter{$0.team==r.team};let other=observations.filter{$0.team != r.team && $0.starts.contains{$0.player==r.player}}
 var parts=[(Double,Double)]();var evidence=[String]()
 if let s=r.score {parts.append((s,30));evidence.append("performance")}
 if let h=history {parts.append((h,40));evidence.append("multi-season positional workload \(Int(h))")}
 if let u=u,u.last30>0 {
 let windows=[(u.last7,u.observed7,0.4),(u.last15,u.observed15,0.3),(u.last30,u.observed30,0.3)].filter{$0.1>0}
 let w=windows.reduce(0.0){$0+$1.2};if w>0 {parts.append((100*windows.reduce(0.0){$0+Double($1.0)/Double($1.1)*$1.2}/w,25))}
 evidence.append("current club starts \(u.last30)/\(u.observed30)")
 } else if own.contains(where:{$0.starts.contains{$0.player==r.player}}) {parts.append((0,25));evidence.append("observed at other positions only")}
 if let u=u,u.previousClubStarts>0,other.count>0 {let rate=min(1,Double(u.previousClubStarts)/Double(other.count));parts.append((100*rate,15));evidence.append("previous club starts \(u.previousClubStarts)/\(other.count) player starts")}
 let weight=parts.reduce(0.0){$0+$1.1};let raw=weight>0 ? parts.reduce(0.0){$0+$1.0*$1.1}/weight:nil
 let score=raw.map{35+($0-35)*min(1,weight/75)}
 return Rank(player:r.player,name:r.name,team:r.team,position:r.position,pending:r.pending,status:r.status,score:score,confidence:min(1,weight/100),evidence:evidence.joined(separator:"; "))
}
struct Split: Codable {let player:Int;let season:Int;let hand:String;let pa:Double;let ops:Double}
struct FeedCache: Codable {let fetched:Date;let rows:[Split]}
struct PlatoonOutput: Codable {let rosterUpdated:Date;let updated:Date;let projections:[Output];let warnings:[String]}
typealias Obj = [String:Any]
func number(_ v:Any?)->Double? {let n=(v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init);return n.flatMap{$0.isFinite ? $0:nil}}
func parse(_ obj:Obj,_ year:Int,_ hand:String)->[Split] {
 let rows=(obj["stats"] as? [Obj] ?? []).flatMap{$0["splits"] as? [Obj] ?? []}
 var byID=[Int:Split]()
 for row in rows {guard let id=(row["player"] as? Obj)?["id"] as? Int,let stat=row["stat"] as? Obj,let pa=number(stat["plateAppearances"]),pa>0,let ops=number(stat["ops"]),ops>=0,ops<=5 else{continue}
 if let code=(row["split"] as? Obj)?["code"] as? String,code.lowercased() != hand {continue}
 let r=Split(player:id,season:year,hand:hand,pa:pa,ops:ops);if pa>(byID[id]?.pa ?? 0){byID[id]=r}
 };return Array(byID.values)
}
func adjustment(_ splits:[Split],_ year:Int,_ hand:String)->(Double,Double) {
 var target=0.0,other=0.0,tp=0.0,op=0.0
 for r in splits {let age=year-r.season;guard (0...2).contains(age) else{continue};let w=[1.0,0.65,0.4][age]*r.pa;if r.hand==hand{target += w*r.ops;tp += w}else{other += w*r.ops;op += w}}
 guard tp>0,op>0 else{return (0,0)}
 let confidence=min(tp/(tp+150),op/(op+150));return (max(-12,min(12,(target/tp-other/op)*40*confidence)),confidence)
}
func adjusted(_ r:Rank,_ delta:Double,_ confidence:Double,_ mode:String)->Rank {
 var result=Rank(player:r.player,name:r.name,team:r.team,position:r.position,pending:r.pending,status:r.status,score:r.score.map{max(0,min(100,$0+delta*(mode=="mostLikely" ? 0.6:1)))},confidence:r.confidence,evidence:r.evidence)
 result.evidence=[r.evidence ?? "",confidence>0 ? String(format:"platoon adjustment %+.1f (split reliability %.0f%%)",delta*(mode=="mostLikely" ? 0.6:1),confidence*100):"no paired split evidence"].filter{ !$0.isEmpty }.joined(separator:"; ");return result
}
func fetch(_ year:Int,_ hand:String) async throws -> [Split] {
 var c=URLComponents(string:"https://statsapi.mlb.com/api/v1/stats")!;c.queryItems=["stats":"statSplits","group":"hitting","season":"\(year)","sitCodes":hand,"sportIds":"1","gameType":"R","playerPool":"ALL","limit":"10000"].map{URLQueryItem(name:$0.key,value:$0.value)}
 var req=URLRequest(url:c.url!);req.timeoutInterval=35
 let (data,response)=try await NetworkRetry.data(for:req);guard (response as? HTTPURLResponse)?.statusCode==200,let obj=try JSONSerialization.jsonObject(with:data) as? Obj else{throw URLError(.badServerResponse)}
 let rows=parse(obj,year,hand);guard !rows.isEmpty else{throw URLError(.cannotParseResponse)};return rows
}
let sample=[Split(player:1,season:2026,hand:"vl",pa:200,ops:0.95),Split(player:1,season:2026,hand:"vr",pa:400,ops:0.7)]
precondition(adjustment(sample,2026,"vl").0>0 && adjustment(sample,2026,"vr").0<0 && adjustment([],2026,"vl").0==0)
precondition(adjustment([Split(player:1,season:2026,hand:"vl",pa:2,ops:2),sample[1]],2026,"vl").0 < adjustment(sample,2026,"vl").0)
precondition(parse(["stats":[["splits":[["player":["id":1],"stat":["plateAppearances":10,"ops":".800"],"split":["code":"vl"]]]]]],2026,"vl").count==1)
let fixture=Rank(player:1,name:"Fixture",team:1,position:"SS",pending:true,status:"unknown",score:50,confidence:0.8)
precondition(adjusted(fixture,10,0.5,"optimal").pending && adjusted(fixture,10,0.5,"optimal").score==60)
precondition(lineup(Club(id:1,name:"Fixture"),[fixture,Rank(player:1,name:"Fixture",team:1,position:"2B",pending:true,status:"unknown",score:60,confidence:1)]).filled==1)
print("PASS split parsing, sample shrinkage, missing evidence, pending labels and unique starters")
if !CommandLine.arguments.contains("--live"){exit(0)}
do {
 let root=URL(fileURLWithPath:"refresh-cache");let id=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8)
 guard UUID(uuidString:id) != nil else{throw URLError(.cannotParseResponse)}
 let dir=root.appendingPathComponent("generations").appendingPathComponent(id)
 let roster=try JSONDecoder().decode(Roster.self,from:Data(contentsOf:dir.appendingPathComponent("roster-snapshot.json")))
 let ranks=try JSONDecoder().decode(Rankings.self,from:Data(contentsOf:URL(fileURLWithPath:"ranking-snapshot.json")))
 let usage=try JSONDecoder().decode(UsageSnapshot.self,from:Data(contentsOf:URL(fileURLWithPath:"usage-snapshot.json")))
 let stats=try JSONDecoder().decode(Stats.self,from:Data(contentsOf:dir.appendingPathComponent(FileManager.default.fileExists(atPath:dir.appendingPathComponent("statistics-snapshot.json").path) ? "statistics-snapshot.json":"statistics-partial.json")))
 guard roster.updated==ranks.rosterUpdated,roster.updated==usage.rosterUpdated,roster.updated==stats.rosterUpdated,roster.clubs.count==30 else{throw URLError(.cannotParseResponse)}
 var warnings=ranks.warnings+usage.warnings;var splits=[Split]();let fm=FileManager.default;let cache=URL(fileURLWithPath:"platoon-cache");try fm.createDirectory(at:cache,withIntermediateDirectories:true)
 for year in (usage.season-2)...usage.season {for hand in ["vl","vr"] {
 let file=cache.appendingPathComponent("\(year)-\(hand).json");let old=(try? Data(contentsOf:file)).flatMap{try? JSONDecoder().decode(FeedCache.self,from:$0)}
 if let old=old,Date().timeIntervalSince(old.fetched)<86400 {splits += old.rows;print("CACHE \(year) \(hand): \(old.rows.count)");continue}
 do {let rows=try await fetch(year,hand);try JSONEncoder().encode(FeedCache(fetched:Date(),rows:rows)).write(to:file,options:.atomic);splits += rows;print("PASS \(year) \(hand): \(rows.count)")}
 catch {warnings.append("Split feed \(year) \(hand) failed: \(error)");print("REVIEW \(year) \(hand): \(error)");if let old=old{splits += old.rows;warnings.append("Using stale split cache \(year) \(hand)")}}
 }}
 guard !splits.isEmpty else{throw NSError(domain:"No platoon feeds available; previous output preserved",code:1)}
 let grouped=Dictionary(grouping:splits,by:{$0.player});let base=ranks.rankings.filter{positions.contains($0.position)}
 let likelyRows=base.map{r in likely(r,usage.usage.first{$0.player==r.player && $0.team==r.team && $0.position==r.position},usage.observations,role(stats.profiles[r.player]?.rows ?? [],r.position,usage.season))}
 var projections=[Output]()
 for (mode,rows) in [("optimal",base),("mostLikely",likelyRows)] {for hand in ["vl","vr"] {
 let adjustments=Dictionary(uniqueKeysWithValues:Set(rows.map{$0.player}).map{($0,adjustment(grouped[$0] ?? [],usage.season,hand))})
 let teams=roster.clubs.map{club in lineup(club,rows.filter{$0.team==club.id}.map{r in let a=adjustments[r.player] ?? (0,0);return adjusted(r,a.0,a.1,mode)})}
 let label=mode+"-"+(hand=="vl" ? "LHP":"RHP");print("MODE \(label): \(teams.count) teams, \(teams.reduce(0){$0+$1.filled}) starters; paired split evidence \(adjustments.values.filter{$0.1>0}.count)/\(adjustments.count) players")
 for t in teams where t.team==147 {for s in t.slots{print("\(s.position): \(s.starter.map{$0.name+($0.pending ? " [pending]":"")+" | "+($0.evidence ?? "")} ?? "VACANT")")}}
 projections.append(Output(mode:label,rosterUpdated:roster.updated,updated:Date(),teams:teams,warnings:warnings))
 }}
 warnings.append("Heuristic OPS split adjustments; no actual handedness-specific selection history; bulk endpoint completeness not independently verified")
 try JSONEncoder().encode(PlatoonOutput(rosterUpdated:roster.updated,updated:Date(),projections:projections,warnings:warnings)).write(to:URL(fileURLWithPath:"platoon-snapshot.json"),options:.atomic)
 print("Saved platoon-snapshot.json: \(projections.reduce(0){$0+$1.teams.count}) lineups; \(warnings.count) warnings")
}catch{print("FAIL \(error)");exit(1)}
