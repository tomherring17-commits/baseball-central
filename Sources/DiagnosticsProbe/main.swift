import Foundation
struct Club: Codable {let id:Int;let name:String}
struct Member: Codable {let id:Int;let name:String;let team:Int;let pending:Bool;let position:String?}
struct Roster: Codable {let updated:Date;let clubs:[Club];let projected:[Int:Member];let official:[Int:Member]}
struct Rank: Codable {let player:Int;let name:String;let team:Int;let position:String;let pending:Bool;let status:String;let score:Double?}
struct Rankings: Codable {let rosterUpdated:Date;let rankings:[Rank];let warnings:[String]}
struct Slot: Codable {let position:String;let starter:Rank?;let backups:[Rank];let alternateStarters:[Rank]}
struct Lineup: Codable {let team:Int;let name:String;let slots:[Slot]}
struct Lines: Codable {let rosterUpdated:Date;let mode:String;let teams:[Lineup];let warnings:[String]}
struct Platoons: Codable {let rosterUpdated:Date;let projections:[Lines];let warnings:[String]}
struct Candidate: Codable {let rank:Rank;let eligible:Bool}
struct Rotation: Codable {let team:Int;let name:String;let optimal:[Candidate];let mostLikely:[Candidate];let optimalDepth:[Candidate];let likelyDepth:[Candidate];let size:Int}
struct Rotations: Codable {let rosterUpdated:Date;let teams:[Rotation];let warnings:[String]}
struct ReliefSlot: Codable {let role:String;let pitcher:Candidate}
struct Bullpen: Codable {let team:Int;let name:String;let optimal:[ReliefSlot];let mostLikely:[ReliefSlot];let optimalDepth:[Candidate];let likelyDepth:[Candidate];let optimalVacancies:[String];let likelyVacancies:[String]}
struct Bullpens: Codable {let rosterUpdated:Date;let teams:[Bullpen];let warnings:[String]}
struct Metric: Codable {let season:Int;let group:String;let position:String?;let sport:Int?;let metrics:[String:Double]}
struct Profile: Codable {let rows:[Metric]}
struct Stats: Codable {let rosterUpdated:Date;let profiles:[Int:Profile]}
func load<T:Decodable>(_ path:String,_ type:T.Type)throws->T {try JSONDecoder().decode(type,from:Data(contentsOf:URL(fileURLWithPath:path)))}
func duplicate(_ ids:[Int])->Bool {Set(ids).count != ids.count}
func run()throws {
 let pointer=try String(contentsOfFile:"refresh-cache/current",encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
 guard UUID(uuidString:pointer) != nil else {throw NSError(domain:"Invalid cache pointer",code:1)}
 let dir="refresh-cache/generations/\(pointer)/"
 let roster=try load(dir+"roster-snapshot.json",Roster.self)
 let ranks=try load("ranking-snapshot.json",Rankings.self)
 let optimal=try load("optimal-lineup-snapshot.json",Lines.self), likely=try load("likely-lineup-snapshot.json",Lines.self)
 let rotations=try load("rotation-snapshot.json",Rotations.self), bullpens=try load("bullpen-snapshot.json",Bullpens.self), platoons=try load("platoon-snapshot.json",Platoons.self)
 let stats=try load(dir+(FileManager.default.fileExists(atPath:dir+"statistics-snapshot.json") ? "statistics-snapshot.json":"statistics-partial.json"),Stats.self), minor=try load("prospect-snapshot.json",Stats.self)
 guard ([ranks.rosterUpdated,optimal.rosterUpdated,likely.rosterUpdated,rotations.rosterUpdated,bullpens.rosterUpdated,platoons.rosterUpdated,stats.rosterUpdated,minor.rosterUpdated]+platoons.projections.map{$0.rosterUpdated}).allSatisfy({$0==roster.updated}) else {throw NSError(domain:"Mixed roster generations",code:2)}
 var errors=0;var report=[String]()
 func emit(_ s:String){print(s);report.append(s)}
 func fail(_ s:String){errors += 1;emit("ERROR "+s)}
 let teams=Set(roster.clubs.map{$0.id})
 func coverage(_ ids:[Int],_ label:String){if duplicate(ids) || Set(ids) != teams || teams.count != 30 {fail("\(label) team coverage")}}
 func check(_ r:Rank,_ team:Int){guard let m=roster.projected[r.player],m.team==team,r.team==team,m.pending==r.pending else{fail("Membership/pending mismatch: \(r.name) team \(team)");return};if r.pending && roster.official[r.player]?.team==team{fail("Pending player already official: \(r.name)")};if ["injured","rehab","restricted","membershipUnverified","ineligible"].contains(r.status){fail("Restricted selection: \(r.name)")}}
 func evidence(_ team:Int,_ pos:String){
  for m in roster.projected.values.filter({$0.team==team}).sorted(by:{$0.name<$1.name}) {
   let r=ranks.rankings.first{$0.player==m.id && $0.position==pos}
   let group=["SP","RP"].contains(pos) ? "pitching":"fielding"
   let rows=(stats.profiles[m.id]?.rows ?? []).filter{$0.group==group && (group=="pitching" || $0.position==pos)}
   let minors=(minor.profiles[m.id]?.rows ?? []).filter{$0.group==group && (group=="pitching" || $0.position==pos)}
   if r==nil && rows.isEmpty && minors.isEmpty && m.position != pos {continue}
   emit("  \(m.name) primary=\(m.position ?? "?") rank=\(r?.score.map{String(format:"%.1f",$0)} ?? "none") status=\(r?.status ?? "no candidate")")
   for (label,items) in [("MLB",rows),("MiLB",minors)] {for row in items {let keys=group=="pitching" ? ["gamesPlayed","gamesStarted","inningsOuts"]:["gamesPlayed","gamesStarted","inningsOuts","innings"] ;emit("    \(label) \(row.season) level=\(row.sport.map(String.init) ?? "MLB") \(keys.compactMap{k in row.metrics[k].map{"\(k)=\($0)"}}.joined(separator:" "))")}}
  }
 }
 var diagnosed=Set<String>()
 func diagnose(_ team:Int,_ pos:String){if diagnosed.insert("\(team)-\(pos)").inserted{evidence(team,pos)}}
 for lines in [optimal,likely]+platoons.projections {coverage(lines.teams.map{$0.team},lines.mode);var filled=0
  for t in lines.teams {let starters=t.slots.compactMap{$0.starter};filled += starters.count;if duplicate(starters.map{$0.player}){fail("Duplicate starter \(lines.mode) \(t.name)")};if Set(t.slots.map{$0.position}) != Set(["C","1B","2B","3B","SS","LF","CF","RF","DH"]) || t.slots.count != 9 {fail("Invalid slots \(t.name)")}
   for s in t.slots {if let r=s.starter {check(r,t.team);if r.position != s.position{fail("Position mismatch \(r.name)")}}else{emit("VACANCY \(lines.mode) \(t.name) \(s.position)");diagnose(t.team,s.position)};if s.backups.isEmpty && (lines.mode==optimal.mode || lines.mode==likely.mode){emit("NO BACKUP \(lines.mode) \(t.name) \(s.position); alternatives: \(s.alternateStarters.map{$0.name}.joined(separator:", "))");diagnose(t.team,s.position)}}
  };emit("COVERAGE \(lines.mode): \(filled)/270")
 }
 coverage(rotations.teams.map{$0.team},"rotation");coverage(bullpens.teams.map{$0.team},"bullpen")
 for t in rotations.teams {guard let b=bullpens.teams.first(where:{$0.team==t.team}) else{continue};for (mode,sp,rp,depth,rd,vac) in [("optimal",t.optimal,b.optimal,t.optimalDepth,b.optimalDepth,b.optimalVacancies),("likely",t.mostLikely,b.mostLikely,t.likelyDepth,b.likelyDepth,b.likelyVacancies)] {let all=sp.map{$0.rank}+rp.map{$0.pitcher.rank};if duplicate(all.map{$0.player}){fail("Duplicate pitcher \(mode) \(t.name)")};for r in all{check(r,t.team)};if sp.contains(where:{!$0.eligible}) || rp.contains(where:{!$0.pitcher.eligible}){fail("Ineligible pitcher \(t.name)")};if sp.count<t.size {emit("VACANCY \(mode) \(t.name) SP \(sp.count)/\(t.size); depth: \(depth.map{"\($0.rank.name) eligible=\($0.eligible)"}.joined(separator:", "))");diagnose(t.team,"SP")};if !vac.isEmpty{emit("VACANCY \(mode) \(t.name) RP \(vac); depth: \(rd.map{"\($0.rank.name) eligible=\($0.eligible)"}.joined(separator:", "))");diagnose(t.team,"RP")}}}
 for w in platoons.warnings{emit("PLATOON WARNING: \(w)")}
 emit("VALIDATION: \(errors) structural errors; vacancies are diagnostic, not forced assignments")
 try report.joined(separator:"\n").write(toFile:"diagnostics-report.txt",atomically:true,encoding:.utf8)
 if errors>0{exit(1)}
}
if CommandLine.arguments.contains("--live") {do{try run()}catch{print("ERROR: \(error)");exit(1)}}else{precondition(duplicate([1,1]) && !duplicate([1,2]));print("PASS duplicate detection fixture; use --live to inspect snapshots")}
