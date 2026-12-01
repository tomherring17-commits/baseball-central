import Foundation
struct Rank: Codable {let player:Int;let name:String;let team:Int;let position:String;let pending:Bool;let status:String;let score:Double?;let confidence:Double}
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
func fixture(_ id:Int,_ p:String,_ s:Double?)->Rank{Rank(player:id,name:"Player \(id)",team:1,position:p,pending:id==2,status:"unknown",score:s,confidence:0.8)}
let test=lineup(Club(id:1,name:"Fixture"),[fixture(1,"C",90),fixture(1,"1B",89),fixture(2,"C",88),fixture(3,"1B",1),fixture(4,"SS",nil)])
precondition(test.filled==2 && test.totalScore==177 && test.slots[0].starter?.player==2 && test.slots[0].starter?.pending==true && test.slots[1].starter?.player==1)
precondition(test.slots[0].alternateStarters.first?.player==1 && test.slots[4].starter==nil && test.slots[4].backups.first?.player==4)
print("PASS global assignment, unique starters, pending labels, unranked backups and vacant positions")
if !CommandLine.arguments.contains("--live"){print("Run --live after RankingProbe --live");exit(0)}
do {
 let root=URL(fileURLWithPath:"refresh-cache");let id=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8)
 guard UUID(uuidString:id) != nil else{throw NSError(domain:"Invalid cache pointer",code:1)}
 let roster=try JSONDecoder().decode(Roster.self,from:Data(contentsOf:root.appendingPathComponent("generations").appendingPathComponent(id).appendingPathComponent("roster-snapshot.json")))
 let ranks=try JSONDecoder().decode(Rankings.self,from:Data(contentsOf:URL(fileURLWithPath:"ranking-snapshot.json")))
 guard roster.updated==ranks.rosterUpdated,roster.clubs.count==30 else{throw NSError(domain:"Rankings stale or inconsistent; rerun RankingProbe --live",code:1)}
 let teams=roster.clubs.map{lineup($0,ranks.rankings)}
 for t in teams {print("TEAM \(t.name): \(t.filled)/9 starters, score \(String(format:"%.1f",t.totalScore))");if t.team==147 {for s in t.slots {print("\(s.position): \(s.starter.map{$0.name+($0.pending ? " [pending]":"")} ?? "VACANT") | backups: "+s.backups.prefix(3).map{$0.name+($0.pending ? " [pending]":"")+($0.score==nil ? " [unranked]":"")}.joined(separator:", ")+" | alternate starters: "+s.alternateStarters.map{$0.name}.joined(separator:", "))}}}
 let out=Output(mode:"optimal",rosterUpdated:roster.updated,updated:Date(),teams:teams,warnings:ranks.warnings+["Maximises provisional positional scores after maximising filled positions; no batting order or official bench selection; most likely model not implemented"])
 try JSONEncoder().encode(out).write(to:URL(fileURLWithPath:"optimal-lineup-snapshot.json"),options:.atomic)
 print("Saved optimal-lineup-snapshot.json: \(teams.count) teams, \(teams.reduce(0){$0+$1.filled}) starters")
}catch{print("FAIL \(error)");exit(1)}
