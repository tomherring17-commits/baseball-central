import Foundation
struct Club: Codable {let id:Int;let name:String}
struct Member: Codable {let id:Int;let name:String;let team:Int;let position:String?;let pending:Bool}
struct Roster: Codable {let updated:Date;let clubs:[Club];let projected:[Int:Member]}
struct MetricRow: Codable {let player:Int;let season:Int;let source:String;let group:String;let position:String?;let metrics:[String:Double]}
struct Profile: Codable {let member:Member;let rows:[MetricRow]}
struct Stats: Codable {let rosterUpdated:Date;let seasons:[Int];let profiles:[Int:Profile]}
struct Availability: Codable {let player:Int;let team:Int;let status:String;let pending:Bool;let projectedCandidate:Bool}
struct Rank: Codable {let player:Int;let name:String;let team:Int;let position:String;let pending:Bool;let status:String;let score:Double?;let confidence:Double;let components:[String:Double]}
struct Output: Codable {let updated:Date;let rosterUpdated:Date;let rankings:[Rank];let warnings:[String]}
struct InjuryRow: Codable {let player:Int;let team:Int;let status:String;let inProjectedRoster:Bool}
struct Injuries: Codable {let rosterUpdated:Date;let updated:Date;let rows:[InjuryRow];let warnings:[String]}
struct MinorRow: Codable {let season:Int;let sport:Int;let group:String;let position:String?;let metrics:[String:Double]}
struct MinorProfile: Codable {let member:MemberMinor;let rows:[MinorRow]}
struct MemberMinor: Codable {let id:Int;let team:Int}
struct Prospects: Codable {let rosterUpdated:Date;let updated:Date;let profiles:[Int:MinorProfile];let warnings:[String]}
func blend(_ r:Rank,_ mlb:[MetricRow],_ minor:[MinorRow],_ year:Int)->Rank {
 let pitcher=["SP","RP"].contains(r.position);let group=pitcher ? "pitching":"hitting";let sample=pitcher ? "inningsOuts":"plateAppearances";let key=pitcher ? "era":"ops"
 let exposure=(0...2).reduce(0.0){sum,age in sum+([1.0,0.65,0.35][age])*(mlb.filter{$0.group==group && $0.season==year-age}.compactMap{$0.metrics[sample]}.max() ?? 0)}
 var total=0.0,w=0.0
 for age in 0...2 {for sport in 11...14 {guard let row=minor.filter({$0.group==group && $0.season==year-age && $0.sport==sport}).max(by:{($0.metrics[sample] ?? 0)<($1.metrics[sample] ?? 0)}),let v=row.metrics[key],let n=row.metrics[sample],n>0 else{continue};let level=[1.0,0.8,0.6,0.45][sport-11];let k=[1.0,0.65,0.4][age]*level*min(1,n/(pitcher ? 240:300));total += k*(35+(norm(v,pitcher ? 6:0.5,pitcher ? 2:1)-35)*level*0.65);w += k}}
 guard w>0 else{return r};let evidence=35+(total/w-35)*min(1,w);let fraction=max(0,1-exposure/(pitcher ? 360:500));let influence=0.35*fraction*min(1,w);guard influence>0 else{return r}
 var c=r.components;c["minor league evidence"]=evidence;c["minor league weight"]=r.score==nil ? 1:influence
 return Rank(player:r.player,name:r.name,team:r.team,position:r.position,pending:r.pending,status:r.status,score:r.score.map{$0*(1-influence)+evidence*influence} ?? (35+(evidence-35)*0.65),confidence:r.score==nil ? min(0.45,w/4):r.confidence,components:c)
}
func usable(_ status:String)->Bool {!["injured","rehab","restricted","ineligible","membershipUnverified"].contains(status)}
let positions=["C","1B","2B","3B","SS","LF","CF","RF","DH"]
func norm(_ x:Double,_ lo:Double,_ hi:Double)->Double {max(0,min(100,100*(x-lo)/(hi-lo)))}
// Ambiguous season splits: prefer the largest sample, never sum potentially overlapping totals.
func best(_ rows:[MetricRow],_ key:String)->MetricRow? {rows.max{($0.metrics[key] ?? 0)<($1.metrics[key] ?? 0)}}
func metric(_ rows:[MetricRow],_ group:String,_ key:String,_ sample:String,_ year:Int,_ target:Double,_ lo:Double,_ hi:Double)->(Double,Double)? {
 var sum=0.0, weight=0.0, possible=0.0
 for age in 0...2 {let recency=[1.0,0.65,0.35][age];possible += recency
 let candidates=rows.filter{$0.season==year-age && $0.group==group && $0.metrics[key] != nil}
 guard let r=best(candidates,sample),let v=r.metrics[key],let n=r.metrics[sample],n>0 else{continue}
 let w=recency*min(1,n/target);sum += w*norm(v,lo,hi);weight += w }
 return weight>0 ? (sum/weight,min(1,weight/possible)):nil
}
func rank(_ m:Member,_ rows:[MetricRow],_ a:Availability,_ year:Int,_ minor:[MinorRow]=[])->[Rank] {
 guard a.projectedCandidate && usable(a.status) else{return []}
 let field=rows.filter{$0.group=="fielding" && $0.position != nil}
 let primary=m.position?.uppercased() ?? ""
 func experience(_ pos:String,_ season:Int)->Double? {
 let rr=field.filter{$0.position?.uppercased()==pos && $0.season==season}
 return rr.compactMap{$0.metrics["inningsOuts"] ?? $0.metrics["gamesStarted"].map{$0*27} ?? $0.metrics["games"].map{$0*15}}.max()
 }
 func established(_ pos:String)->Bool { (0...2).contains{age in (experience(pos,year-age) ?? 0) >= (age==0 ? 90:180)} }
 func minorExperience(_ pos:String)->Bool {
 minor.contains { row in
 guard row.group=="fielding",row.position?.uppercased()==pos,(0...2).contains(year-row.season),(11...14).contains(row.sport) else{return false}
 let innings=row.metrics["innings"] ?? 0;let whole=floor(innings);let fraction=Int(((innings-whole)*10).rounded());let outs=row.metrics["inningsOuts"] ?? (whole*3+Double((0...2).contains(fraction) ? fraction:0))
 return outs >= Double((row.sport<=12 ? 180:360)*(row.season==year ? 1:2))
 }
 }
 var eligible=Set(positions.filter{$0 != "DH" && (established($0) || minorExperience($0))})
 if positions.contains(primary){eligible.insert(primary)}
 // Generic OF is a fallback, not evidence of centre-field suitability.
 if primary=="OF" && eligible.isEmpty {eligible.formUnion(["LF","CF","RF"])}
 if !eligible.isEmpty || (rows.contains(where:{$0.group=="hitting" && ($0.metrics["plateAppearances"] ?? 0)>0}) && !["P","SP","RP"].contains(primary)){eligible.insert("DH")}
 if ["P","SP","RP","TWP"].contains(primary) {eligible.insert("SP");eligible.insert("RP")}
 return eligible.sorted().map{pos in
 var components:[String:Double]=[:];if minorExperience(pos) && !established(pos) && primary != pos {components["minor positional eligibility"]=1};var total=0.0, used=0.0, confidence=0.0, possible=0.0
 func add(_ name:String,_ weight:Double,_ value:(Double,Double)?) {possible += weight;guard let (v,c)=value else{return};components[name]=v;total += v*weight*c;used += weight*c;confidence += weight*c}
 if pos=="SP" || pos=="RP" {
 add("expected ERA",30,metric(rows,"expected pitching","xera","pa",year,300,6,2))
 add("ERA",15,metric(rows,"pitching","era","inningsOuts",year,180,6,2))
 add("WHIP",10,metric(rows,"pitching","whip","inningsOuts",year,180,1.7,0.9))
 var roleSum=0.0, workloadSum=0.0, roleWeight=0.0
 for age in 0...2 {let w=[1.0,0.65,0.35][age];if let r=best(rows.filter{$0.group=="pitching" && $0.season==year-age},"inningsOuts"),let g=r.metrics["gamesPlayed"],g>0,let gs=r.metrics["gamesStarted"] {roleSum += w*100*(pos=="SP" ? gs/g : 1-gs/g);workloadSum += w*norm(r.metrics["inningsOuts"] ?? 0,0,pos=="SP" ? 450:180);roleWeight += w}}
 add("role",30,roleWeight>0 ? (roleSum/roleWeight,roleWeight/2):nil);add("workload",25,roleWeight>0 ? (workloadSum/roleWeight,roleWeight/2):nil)
 }else{
 add("expected wOBA",25,metric(rows,"expected hitting","est_woba","pa",year,300,0.25,0.42))
 add("OPS",10,metric(rows,"hitting","ops","plateAppearances",year,300,0.55,1.0))
 if pos != "DH" {
 let known=(0...2).compactMap{age in experience(pos,year-age).map{($0,[1.0,0.65,0.35][age])}}
 let exp=known.reduce(0.0){$0+norm($1.0,0,1800)*$1.1}/2
 add("position experience",35,known.isEmpty ? nil:(exp,1))
 add("primary position",10,(primary==pos ? 100:primary=="OF" && ["LF","CF","RF"].contains(pos) ? 35:0,1))
 add("defense",15,metric(rows.filter{$0.position?.uppercased()==pos},"OAA","outs_above_average","attempts",year,100,-10,10))
 }
 let pa=best(rows.filter{$0.group=="hitting" && $0.season==year},"plateAppearances")?.metrics["plateAppearances"]
 add("playing time",20,pa.map{(norm($0,0,600),1)})
 add("speed",5,metric(rows,"sprint","sprint_speed","competitive_runs",year,50,24,30))
 }
 // Shrink limited evidence toward neutral, but never invent a score for no evidence.
 let c=possible>0 ? confidence/possible:0;let hasPerformance = components["OPS"] != nil || components["expected wOBA"] != nil || components["ERA"] != nil || components["expected ERA"] != nil || components["WHIP"] != nil
 let score=used>0 && hasPerformance ? 35+(total/used-35)*c:nil
 return Rank(player:m.id,name:m.name,team:m.team,position:pos,pending:m.pending,status:a.status,score:score,confidence:c,components:components)
 }
}
let m=Member(id:1,name:"Fixture",team:147,position:"SS",pending:true)
let a=Availability(player:1,team:147,status:"unknown",pending:true,projectedCandidate:true)
let r=MetricRow(player:1,season:2026,source:"MLB",group:"hitting",position:nil,metrics:["ops":0.9,"plateAppearances":500])
precondition(rank(m,[],a,2026).allSatisfy{$0.score==nil});precondition(rank(m,[r],a,2026).contains{$0.position=="SS" && ($0.score ?? 0)>35 && $0.pending});precondition(norm(2,6,2)==100)
let tiny=MetricRow(player:1,season:2026,source:"MLB",group:"fielding",position:"CF",metrics:["inningsOuts":3])
precondition(!rank(m,[r,tiny],a,2026).contains{$0.position=="CF"})
let establishedCF=MetricRow(player:1,season:2026,source:"MLB",group:"fielding",position:"CF",metrics:["inningsOuts":900])
precondition(rank(m,[r,establishedCF],a,2026).contains{$0.position=="CF"})
precondition(rank(m,[establishedCF],a,2026).allSatisfy{$0.score==nil})
let minorLF=MinorRow(season:2026,sport:11,group:"fielding",position:"LF",metrics:["innings":91.0])
precondition(rank(m,[r],a,2026,[minorLF]).contains{$0.position=="LF"})
let emergency=MetricRow(player:1,season:2026,source:"MLB",group:"pitching",position:nil,metrics:["inningsOuts":9])
precondition(!rank(m,[r,emergency],a,2026).contains{$0.position=="RP"})
print("PASS minor fielding eligibility and emergency pitching exclusion")
print("PASS secondary-position threshold and no-performance unranked fixtures")
print("PASS positional eligibility, pending retention, missing evidence and sample-aware ranking fixtures")
let args=CommandLine.arguments
 guard args.contains("--live") else{print("Run --live to rank the published refresh cache");exit(0)}
do {
 let root=URL(fileURLWithPath:"refresh-cache");let id=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8);guard UUID(uuidString:id) != nil else{throw NSError(domain:"Invalid cache pointer",code:1)}
 let dir=root.appendingPathComponent("generations").appendingPathComponent(id);let decoder=JSONDecoder()
 func load<T:Decodable>(_ name:String,_ type:T.Type)throws->T {try decoder.decode(type,from:Data(contentsOf:dir.appendingPathComponent(name)))}
 let roster=try load("roster-snapshot.json",Roster.self);let stats=try load(FileManager.default.fileExists(atPath:dir.appendingPathComponent("statistics-snapshot.json").path) ? "statistics-snapshot.json":"statistics-partial.json",Stats.self);let availability=try load("availability-snapshot.json",[Availability].self)
 guard roster.updated==stats.rosterUpdated,let year=stats.seasons.max(),roster.clubs.count==30 else{throw NSError(domain:"Inconsistent cache",code:1)}
 func local<T:Decodable>(_ name:String,_ type:T.Type)throws->T {try decoder.decode(type,from:Data(contentsOf:URL(fileURLWithPath:name)))}
 let injuries=try local("injury-snapshot.json",Injuries.self);let prospects=try local("prospect-snapshot.json",Prospects.self)
 guard injuries.rosterUpdated==roster.updated,prospects.rosterUpdated==roster.updated else{throw NSError(domain:"Injury or prospect snapshot belongs to another roster generation",code:1)}
 let injury=Dictionary(grouping:injuries.rows.filter{$0.inProjectedRoster},by:{$0.player});var integrated=0;var blocked=0
 let av=Dictionary(uniqueKeysWithValues:availability.map{($0.player,$0)});var ranks:[Rank]=[];var missing=0
 for m in roster.projected.values {guard let a=av[m.id],a.team==m.team else{missing += 1;continue};let rows=stats.profiles[m.id]?.rows ?? [];let status=injury[m.id]?.first(where:{$0.team==m.team})?.status ?? a.status
 let effective=Availability(player:a.player,team:a.team,status:usable(a.status) ? status:a.status,pending:a.pending,projectedCandidate:a.projectedCandidate)
 if !usable(effective.status){blocked += 1;continue}
 let minor=prospects.profiles[m.id].flatMap{$0.member.team==m.team && $0.member.id==m.id ? $0.rows:nil} ?? []
 let rr=rank(m,rows,effective,year,minor).map{blend($0,rows,minor,year)};integrated += rr.filter{$0.components["minor league evidence"] != nil}.count;ranks += rr}
 ranks.sort{if $0.team != $1.team{return $0.team<$1.team};if $0.position != $1.position{return $0.position<$1.position};if ($0.score ?? -1) != ($1.score ?? -1){return ($0.score ?? -1)>($1.score ?? -1)};return $0.player<$1.player}
 for club in roster.clubs {let rr=ranks.filter{$0.team==club.id};print("TEAM \(club.name): \(rr.count) position candidates");if club.id==147 {for p in positions+["SP","RP"] {print("\(p): "+rr.filter{$0.position==p}.prefix(3).map{"\($0.name) \($0.score.map{String(format:"%.1f",$0)} ?? "unranked")"+($0.pending ? " [pending]":"")+" (confidence \(Int($0.confidence*100))%)"}.joined(separator:", "))}}}
 let warnings=injuries.warnings+prospects.warnings+["Heuristic scores; offseason medical readiness unverified; minor league evidence not calibrated", "Missing availability: \(missing)","Injury snapshot age hours: \(Int(Date().timeIntervalSince(injuries.updated)/3600)); prospect snapshot age hours: \(Int(Date().timeIntervalSince(prospects.updated)/3600))"]
 print("INTEGRATED minor league position candidates: \(integrated); restricted players excluded: \(blocked)")
 try JSONEncoder().encode(Output(updated:Date(),rosterUpdated:roster.updated,rankings:ranks,warnings:warnings)).write(to:URL(fileURLWithPath:"ranking-snapshot.json"),options:.atomic)
 print("Saved ranking-snapshot.json: \(ranks.count) candidates, \(Set(ranks.map{$0.player}).count) unique players; \(missing) missing availability")
}catch{print("FAIL \(error)");exit(1)}
