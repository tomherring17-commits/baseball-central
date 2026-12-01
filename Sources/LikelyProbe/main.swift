import Foundation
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
let r=Rank(player:1,name:"Fixture",team:1,position:"SS",pending:true,status:"unknown",score:50,confidence:0.8)
let u=Usage(player:1,team:1,position:"SS",last7:7,last15:15,last30:29,observed7:7,observed15:15,observed30:29,previousClubStarts:0)
precondition(likely(r,u,[]).score! > likely(r,nil,[]).score! && likely(r,u,[]).pending)
let test=lineup(Club(id:1,name:"Fixture"),[likely(r,u,[]),Rank(player:1,name:"Fixture",team:1,position:"2B",pending:true,status:"unknown",score:90,confidence:1),Rank(player:2,name:"Other",team:1,position:"SS",pending:false,status:"active",score:60,confidence:1)])
precondition(test.filled==2 && Set(test.slots.compactMap{$0.starter?.player}).count==2)
precondition(role([MetricRow(season:2026,source:"MLB",group:"fielding",position:"RF",metrics:["gamesStarted":130])],"RF",2026)==100)
precondition(role([],"RF",2026)==nil)
precondition(likely(r,nil,[],100).score! > likely(r,nil,[],10).score!)
print("PASS seasonal workload and missing history fixtures")
print("PASS usage weighting, missing evidence, pending labels and unique starters")
if !CommandLine.arguments.contains("--live"){exit(0)}
do {
 let root=URL(fileURLWithPath:"refresh-cache");let id=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8)
 guard UUID(uuidString:id) != nil else{throw NSError(domain:"Invalid cache pointer",code:1)}
 let roster=try JSONDecoder().decode(Roster.self,from:Data(contentsOf:root.appendingPathComponent("generations").appendingPathComponent(id).appendingPathComponent("roster-snapshot.json")))
 let ranks=try JSONDecoder().decode(Rankings.self,from:Data(contentsOf:URL(fileURLWithPath:"ranking-snapshot.json")))
 let usage=try JSONDecoder().decode(UsageSnapshot.self,from:Data(contentsOf:URL(fileURLWithPath:"usage-snapshot.json")))
 guard roster.updated==ranks.rosterUpdated,roster.updated==usage.rosterUpdated,roster.clubs.count==30 else{throw NSError(domain:"Snapshot mismatch; regenerate rankings and usage",code:1)}
 let dir=root.appendingPathComponent("generations").appendingPathComponent(id)
 let stats=try JSONDecoder().decode(Stats.self,from:Data(contentsOf:dir.appendingPathComponent(FileManager.default.fileExists(atPath:dir.appendingPathComponent("statistics-snapshot.json").path) ? "statistics-snapshot.json":"statistics-partial.json")))
 guard stats.rosterUpdated==roster.updated else {throw NSError(domain:"Statistics snapshot mismatch",code:1)}
 let rows=ranks.rankings.filter{positions.contains($0.position)}.map{r in likely(r,usage.usage.first{$0.player==r.player && $0.team==r.team && $0.position==r.position},usage.observations,role(stats.profiles[r.player]?.rows ?? [],r.position,usage.season))}
 let teams=roster.clubs.map{lineup($0,rows)}
 for t in teams {print("TEAM \(t.name): \(t.filled)/9 starters");if t.team==147 {for s in t.slots {print("\(s.position): \(s.starter.map{$0.name+($0.pending ? " [pending]":"")+" | "+($0.evidence ?? "")} ?? "VACANT") | backups: "+s.backups.prefix(3).map{$0.name}.joined(separator:", "))}}}
 let out=Output(mode:"mostLikely",rosterUpdated:roster.updated,updated:Date(),teams:teams,warnings:ranks.warnings+usage.warnings+["Provisional usage heuristic; seasonal fielding workload proxy, not full-season lineup history; DH coverage may be missing; no injury-return or manager evidence; previous club rate conditional on observed player starts"])
 try JSONEncoder().encode(out).write(to:URL(fileURLWithPath:"likely-lineup-snapshot.json"),options:.atomic)
 print("Saved likely-lineup-snapshot.json: \(teams.count) teams, \(teams.reduce(0){$0+$1.filled}) starters")
}catch{print("FAIL \(error)");exit(1)}
