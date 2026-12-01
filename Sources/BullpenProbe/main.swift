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
 return g-gs>=12 && (g-gs)/g>=0.65
 }
}
struct Profile: Codable {let rows:[MetricRow]}
struct Stats: Codable {let rosterUpdated:Date;let seasons:[Int];let profiles:[Int:Profile]}
struct Candidate: Codable {let rank:Rank;let latestStarts:Double?;let workload:Double?;let starterShare:Double?;let likelyScore:Double?;let eligible:Bool}
struct Rotation: Codable {let team:Int;let name:String;let optimal:[Candidate];let mostLikely:[Candidate];let optimalDepth:[Candidate];let likelyDepth:[Candidate];let size:Int}
struct RotationOutput: Codable {let updated:Date;let rosterUpdated:Date;let teams:[Rotation];let warnings:[String]}
struct Relief: Codable {let rank:Rank;let appearances:Double;let saves:Double;let holds:Double;let outsPerGame:Double;let roleShare:Double;let likely:Double;let eligible:Bool}
struct Slot: Codable {let role:String;let pitcher:Relief}
struct Bullpen: Codable {let team:Int;let name:String;let optimal:[Slot];let mostLikely:[Slot];let optimalDepth:[Relief];let likelyDepth:[Relief];let optimalVacancies:[String];let likelyVacancies:[String]}
struct Output: Codable {let updated:Date;let rosterUpdated:Date;let teams:[Bullpen];let warnings:[String]}
func relief(_ r:Rank,_ rows:[MetricRow],_ year:Int,_ minor:[MinorRow]=[])->Relief {
 var gp=0.0,sv=0.0,hd=0.0,outs=0.0,share=0.0,w=0.0,established=false
 for age in 0...2 {guard let m=rows.filter({$0.group=="pitching" && $0.season==year-age}).max(by:{($0.metrics["inningsOuts"] ?? 0)<($1.metrics["inningsOuts"] ?? 0)})?.metrics,let g=m["gamesPlayed"],let gs=m["gamesStarted"],g>0,gs>=0,gs<=g else{continue};let k=[0.55,0.30,0.15][age];let rel=g-gs;gp += k*rel;sv += k*(m["saves"] ?? 0);hd += k*(m["holds"] ?? 0);share += k*rel/g; if gs==0 {outs += k*(m["inningsOuts"] ?? 0)/g};w += k;if rel>=5 && rel/g>=0.5{established=true}}
 let a=w>0 ? gp/w:0;let b=w>0 ? sv/w:0;let c=w>0 ? hd/w:0;let d=w>0 ? share/w:0;let e=w>0 ? outs/w:0
 let score=0.55*(r.score ?? 0)+0.25*min(100,a/55*100)+0.20*d*100
 return Relief(rank:r,appearances:a,saves:b,holds:c,outsPerGame:e,roleShare:d,likely:score,eligible:(established || minorRole(minor,year)) && r.score != nil && ["active","unknown","historicalInjury","activationRecorded","pendingAgreement","day-to-day"].contains(r.status))
}
func select(_ rows:[Relief],_ excluded:Set<Int>,_ likely:Bool,_ size:Int)->([Slot],[Relief],[String]) {
 let roles=["CL","SU1","SU2"]+Array((1...max(1,size-4)).map{"MR\($0)"})+["LR"]
 var used=excluded;var slots=[Slot]();var vacancies=[String]()
 func score(_ p:Relief,_ role:String)->Double {let base=likely ? p.likely:(p.rank.score ?? 0);if role=="CL" {return base*(likely ? 0.55:0.85)+min(100,p.saves/25*100)*(likely ? 0.45:0.15)};if role.hasPrefix("SU"){return base*(likely ? 0.65:0.9)+min(100,(p.holds+p.saves*0.4)/25*100)*(likely ? 0.35:0.1)};if role=="LR"{return base*0.65+min(100,p.outsPerGame/6*100)*0.35};return base}
 // Reserve long relief before filling generic middle relief slots.
 for role in ["CL","SU1","SU2","LR"]+roles.filter({$0.hasPrefix("MR")}) {let candidates=rows.filter{$0.eligible && !used.contains($0.rank.player)}.sorted{let a=score($0,role),b=score($1,role);return a==b ? $0.rank.player<$1.rank.player:a>b};if let p=candidates.first{slots.append(Slot(role:role,pitcher:p));used.insert(p.rank.player)}else{vacancies.append(role)}}
 slots.sort{roles.firstIndex(of:$0.role)! < roles.firstIndex(of:$1.role)!};var seen=used;let depth=rows.sorted{let a=likely ? $0.likely:($0.rank.score ?? -1),b=likely ? $1.likely:($1.rank.score ?? -1);return a==b ? $0.rank.player<$1.rank.player:a>b}.filter{seen.insert($0.rank.player).inserted};return(slots,depth,vacancies)
}
func fixture(_ id:Int,_ saves:Double=0,_ status:String="active",_ pending:Bool=false,_ gs:Double=0)->Relief {relief(Rank(player:id,name:"P\(id)",team:1,position:"RP",pending:pending,status:status,score:80,confidence:1),[MetricRow(season:2026,group:"pitching",metrics:["gamesPlayed":60,"gamesStarted":gs,"saves":saves,"holds":10,"inningsOuts":180])],2026)}
let test=select([fixture(1,35),fixture(2,25,"active",true),fixture(2),fixture(3,40,"injured"),fixture(4,0,"active",false,60)],Set([1]),true,8)
precondition(test.0.count==1 && test.0.first?.pitcher.rank.player==2 && test.0.first?.pitcher.rank.pending==true && test.2.count==7)
let full=select((1...10).map{fixture($0,$0==5 ? 35:0)},[],true,7);precondition(full.0.count==7 && full.0.first?.pitcher.rank.player==5 && Set(full.0.map{$0.pitcher.rank.player}).count==7)
print("PASS relief eligibility, closer evidence, rotation exclusion, duplicate prevention, pending labels, vacancies and seven-man support")
precondition(minorRole([MinorRow(season:2026,sport:11,group:"pitching",metrics:["gamesPlayed":20,"gamesStarted":0])],2026))
print("PASS recent upper-minors role evidence")
if !CommandLine.arguments.contains("--live"){exit(0)}
do {
 let root=URL(fileURLWithPath:"refresh-cache");let id=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8);guard UUID(uuidString:id) != nil else{throw NSError(domain:"Invalid cache pointer",code:1)}
 let dir=root.appendingPathComponent("generations").appendingPathComponent(id);let decoder=JSONDecoder()
 func load<T:Decodable>(_ url:URL,_ type:T.Type)throws->T{try decoder.decode(type,from:Data(contentsOf:url))}
 let roster=try load(dir.appendingPathComponent("roster-snapshot.json"),Roster.self);let stats=try load(dir.appendingPathComponent(FileManager.default.fileExists(atPath:dir.appendingPathComponent("statistics-snapshot.json").path) ? "statistics-snapshot.json":"statistics-partial.json"),Stats.self);let ranks=try load(URL(fileURLWithPath:"ranking-snapshot.json"),Rankings.self);let rotations=try load(URL(fileURLWithPath:"rotation-snapshot.json"),RotationOutput.self)
 guard roster.updated==stats.rosterUpdated,roster.updated==ranks.rosterUpdated,roster.updated==rotations.rosterUpdated,roster.clubs.count==30,rotations.teams.count==30,let year=stats.seasons.max() else{throw NSError(domain:"Snapshot mismatch",code:1)}
 let prospects=try load(URL(fileURLWithPath:"prospect-snapshot.json"),Prospects.self)
 guard prospects.rosterUpdated==roster.updated else{throw NSError(domain:"Prospect snapshot mismatch",code:1)}
 let rows=ranks.rankings.filter{$0.position=="RP"}.map{r in relief(r,stats.profiles[r.player]?.rows ?? [],year,prospects.profiles[r.player].flatMap{p in p.member.team == r.team && p.member.id == r.player ? p.rows:nil} ?? [])}
 var teams=[Bullpen]()
 for club in roster.clubs {guard let rot=rotations.teams.first(where:{$0.team==club.id}),[5,6].contains(rot.size) else{throw NSError(domain:"Missing rotation",code:1)};let pool=rows.filter{$0.rank.team==club.id};let size=13-rot.size;let o=select(pool,Set(rot.optimal.map{$0.rank.player}),false,size);let l=select(pool,Set(rot.mostLikely.map{$0.rank.player}),true,size);teams.append(Bullpen(team:club.id,name:club.name,optimal:o.0,mostLikely:l.0,optimalDepth:o.1,likelyDepth:l.1,optimalVacancies:o.2,likelyVacancies:l.2));print("TEAM \(club.name): optimal \(o.0.count)/\(size), likely \(l.0.count)/\(size)");if club.id==147{for (label,slots) in [("OPTIMAL",o.0),("MOST LIKELY",l.0)]{print(label);for s in slots{let p=s.pitcher;print("\(s.role): \(p.rank.name)\(p.rank.pending ? " [pending]":"") | rating \(p.rank.score ?? 0) | weighted saves \(String(format:"%.1f",p.saves)) | holds \(String(format:"%.1f",p.holds)) | status \(p.rank.status)")}}}}
 try JSONEncoder().encode(Output(updated:Date(),rosterUpdated:roster.updated,teams:teams,warnings:ranks.warnings+rotations.warnings+["Seasonal relief usage proxy; missing saves/holds treated as no observed role evidence; roles inferred, not confirmed; long relief innings proxy only for relief-only seasons; unknown availability conditional; 13 pitcher target"])).write(to:URL(fileURLWithPath:"bullpen-snapshot.json"),options:.atomic);print("Saved bullpen-snapshot.json: \(teams.count) teams")
}catch{print("FAIL \(error)");exit(1)}
