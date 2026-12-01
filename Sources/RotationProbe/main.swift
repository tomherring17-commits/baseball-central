import Foundation
struct Club: Codable {let id:Int;let name:String}
struct Roster: Codable {let updated:Date;let clubs:[Club]}
struct Rank: Codable {let player:Int;let name:String;let team:Int;let position:String;let pending:Bool;let status:String;let score:Double?;let confidence:Double}
struct Rankings: Codable {let rosterUpdated:Date;let rankings:[Rank];let warnings:[String]}
struct MetricRow: Codable {let season:Int;let group:String;let metrics:[String:Double]}
struct MinorRow: Codable {let season:Int;let sport:Int;let group:String;let metrics:[String:Double]}
struct MinorMember: Codable {let id:Int;let team:Int}
struct MinorProfile: Codable {let member:MinorMember;let rows:[MinorRow]}
struct Prospects: Codable {let rosterUpdated:Date;let profiles:[Int:MinorProfile]}
func minorRole(_ rows:[MinorRow],_ year:Int)->Bool {
 rows.contains { row in
 guard row.group=="pitching",row.season==year,(11...12).contains(row.sport),let g=row.metrics["gamesPlayed"],let gs=row.metrics["gamesStarted"],g>0,gs>=0,gs<=g else{return false}
 return gs>=8 && gs/g>=0.6
 }
}
struct Profile: Codable {let rows:[MetricRow]}
struct Stats: Codable {let rosterUpdated:Date;let seasons:[Int];let profiles:[Int:Profile]}
struct Candidate: Codable {let rank:Rank;let latestStarts:Double?;let workload:Double?;let starterShare:Double?;let likelyScore:Double?;let eligible:Bool}
struct Rotation: Codable {let team:Int;let name:String;let optimal:[Candidate];let mostLikely:[Candidate];let optimalDepth:[Candidate];let likelyDepth:[Candidate];let size:Int}
struct Output: Codable {let updated:Date;let rosterUpdated:Date;let teams:[Rotation];let warnings:[String]}
func candidate(_ r:Rank,_ rows:[MetricRow],_ year:Int,_ minor:[MinorRow]=[])->Candidate {
 var starts=0.0,share=0.0,w=0.0;var latest:Double?;var established=false
 for age in 0...2 {
  guard let m=rows.filter({$0.group=="pitching" && $0.season==year-age}).max(by:{($0.metrics["inningsOuts"] ?? 0)<($1.metrics["inningsOuts"] ?? 0)})?.metrics,let gs=m["gamesStarted"],let gp=m["gamesPlayed"],gp>0,gs>=0,gs<=gp else{continue}
  if age==0{latest=gs};let weight=[0.55,0.30,0.15][age];starts += weight*min(100,gs/28*100);share += weight*gs/gp*100;w += weight
  if gs >= (age==0 ? 5:10) && gs/gp >= 0.35 {established=true}
 }
 let workload=w>0 ? starts/w:nil;let role=w>0 ? share/w:nil
 var total=0.0,weight=0.0
 for (v,k) in [(r.score,40.0),(workload,35.0),(role,15.0),(latest.map{min(100,$0/28*100)},10.0)] {if let v=v{total += v*k;weight += k}}
 let eligible=(established || minorRole(minor,year)) && r.score != nil && ["active","unknown","historicalInjury","activationRecorded","pendingAgreement","day-to-day"].contains(r.status)
 return Candidate(rank:r,latestStarts:latest,workload:workload,starterShare:role,likelyScore:weight>0 ? total/weight:nil,eligible:eligible)
}
func rotation(_ club:Club,_ input:[Candidate],_ size:Int)->Rotation {
 let all=input.filter{$0.rank.team==club.id};func ordered(_ likely:Bool)->[Candidate]{all.sorted{a,b in let x=(likely ? a.likelyScore:a.rank.score) ?? -1;let y=(likely ? b.likelyScore:b.rank.score) ?? -1;return x==y ? a.rank.player<b.rank.player:x>y}}
 func pick(_ likely:Bool)->([Candidate],[Candidate]){let rows=ordered(likely);var seen=Set<Int>();let starters=Array(rows.filter{$0.eligible && seen.insert($0.rank.player).inserted}.prefix(size));let ids=Set(starters.map{$0.rank.player});seen=[];return(starters,rows.filter{!ids.contains($0.rank.player) && seen.insert($0.rank.player).inserted})}
 let (o,od)=pick(false);let (l,ld)=pick(true);return Rotation(team:club.id,name:club.name,optimal:o,mostLikely:l,optimalDepth:od,likelyDepth:ld,size:size)
}
func fixture(_ id:Int,_ gs:Double,_ gp:Double,_ status:String="active",_ pending:Bool=false)->Candidate {candidate(Rank(player:id,name:"P\(id)",team:1,position:"SP",pending:pending,status:status,score:80,confidence:1),[MetricRow(season:2026,group:"pitching",metrics:["gamesStarted":gs,"gamesPlayed":gp])],2026)}
let a=fixture(1,28,28,"active",true),b=fixture(2,0,60),c=fixture(3,25,25,"injured")
let test=rotation(Club(id:1,name:"Test"),[a,a,b,c],5)
precondition(test.optimal.count==1 && test.mostLikely.first?.rank.pending==true && test.optimalDepth.count==2)
precondition(!b.eligible && !c.eligible && a.eligible)
precondition(rotation(Club(id:1,name:"Test"),(1...7).map{fixture($0,25,25)},6).optimal.count==6)
print("PASS starter role eligibility, unique pitchers, pending labels, unavailable pitchers, vacancies and six-man support")
precondition(minorRole([MinorRow(season:2026,sport:11,group:"pitching",metrics:["gamesPlayed":20,"gamesStarted":18])],2026))
print("PASS recent upper-minors role evidence")
if !CommandLine.arguments.contains("--live"){exit(0)}
do {
 let root=URL(fileURLWithPath:"refresh-cache");let id=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8);guard UUID(uuidString:id) != nil else{throw NSError(domain:"Invalid cache pointer",code:1)}
 let dir=root.appendingPathComponent("generations").appendingPathComponent(id);let decoder=JSONDecoder()
 func load<T:Decodable>(_ url:URL,_ type:T.Type)throws->T{try decoder.decode(type,from:Data(contentsOf:url))}
 let roster=try load(dir.appendingPathComponent("roster-snapshot.json"),Roster.self);let stats=try load(dir.appendingPathComponent(FileManager.default.fileExists(atPath:dir.appendingPathComponent("statistics-snapshot.json").path) ? "statistics-snapshot.json":"statistics-partial.json"),Stats.self);let ranks=try load(URL(fileURLWithPath:"ranking-snapshot.json"),Rankings.self)
 guard roster.updated==stats.rosterUpdated,roster.updated==ranks.rosterUpdated,roster.clubs.count==30,let year=stats.seasons.max() else{throw NSError(domain:"Snapshot mismatch",code:1)}
 let prospects=try load(URL(fileURLWithPath:"prospect-snapshot.json"),Prospects.self)
 guard prospects.rosterUpdated==roster.updated else{throw NSError(domain:"Prospect snapshot mismatch",code:1)}
 let rows=ranks.rankings.filter{$0.position=="SP"}.map{r in candidate(r,stats.profiles[r.player]?.rows ?? [],year,prospects.profiles[r.player].flatMap{p in p.member.team == r.team && p.member.id == r.player ? p.rows:nil} ?? [])}
 let size=CommandLine.arguments.contains("--six") ? 6:5
 let teams=roster.clubs.map{rotation($0,rows,size)}
 for t in teams{print("TEAM \(t.name): optimal \(t.optimal.count)/\(size), likely \(t.mostLikely.count)/\(size)");if t.team==147{for (label,list) in [("OPTIMAL",t.optimal),("MOST LIKELY",t.mostLikely),("LIKELY DEPTH",Array(t.likelyDepth.prefix(5)))]{print(label);for p in list{print("\(p.rank.name)\(p.rank.pending ? " [pending]":"") | score \(p.rank.score.map{String(format:"%.1f",$0)} ?? "unranked") | likely \(p.likelyScore.map{String(format:"%.1f",$0)} ?? "unranked") | latest starts \(p.latestStarts.map{String(Int($0))} ?? "unknown") | status \(p.rank.status)")}}}}
 let out=Output(updated:Date(),rosterUpdated:roster.updated,teams:teams,warnings:ranks.warnings+["Season workload proxy, not recent game logs or confirmed rotation order; unknown availability is conditional; five-man default, six-man explicit scenario; no automatic six-man detection or injury-return forecasts"])
 try JSONEncoder().encode(out).write(to:URL(fileURLWithPath:"rotation-snapshot.json"),options:.atomic);print("Saved rotation-snapshot.json: \(teams.count) teams")
}catch{print("FAIL \(error)");exit(1)}
