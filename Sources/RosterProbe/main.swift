}
func reconcile(_ baseline:[Int:Member], _ history:[Evidence], _ names:[Int:String], _ teams:Set<Int>) -> ([Int:Member],[Int:Member],[String]) {
 var official=baseline; var projected=baseline; var warnings:[String]=[]
 let groups=Dictionary(grouping:history.filter{$0.level == "major" && teams.contains($0.to) && !$0.source.isEmpty},by:{$0.player})
 for (id,events) in groups {
  let deals=Dictionary(grouping:events,by:{"\($0.to)|\($0.dealDate)"}).values.compactMap { group in group.sorted { a,b in
   if a.authority != b.authority { return a.authority != "official" }
   if a.observed != b.observed { return a.observed < b.observed }
   let rank=["pending":0,"confirmed":1,"cancelled":2]; return rank[a.status,default:-1] < rank[b.status,default:-1]
  }.last }.sorted { $0.dealDate < $1.dealDate }
  func apply(_ e:Evidence,_ target:inout [Int:Member]) {
   guard let name=target[id]?.name ?? names[id] else {warnings.append("Unresolved identity \(id)");return}
   if let from=e.from, let existing=target[id], existing.team != from && existing.team != e.to {warnings.append("Conflicting baseline for \(id)");return}
   var m=target[id] ?? Member(id:id,name:name,team:e.to,position:nil,availability:"unknown",pending:false)
   if m.team != e.to {m.availability="unknown"}; m.team=e.to; m.pending=e.status == "pending"; target[id]=m
  }
  if let e=deals.last(where:{$0.status == "confirmed" && $0.authority == "official"}) {apply(e,&official)}
  projected[id]=official[id]
  if let e=deals.last, e.status == "pending", !deals.contains(where:{$0.status == "confirmed" && $0.to == e.to && $0.observed >= e.dealDate}) {apply(e,&projected)}
 }
 return (official,projected,warnings)
}
struct Move: Decodable { let id:Int; let person:Person?; let fromTeam:Club?; let toTeam:Club?; let date:String?; let typeDesc:String?; let description:String? }
struct Moves: Decodable { let transactions:[Move] }
// Current 40-man baseline already reflects most structured moves. Use the latest
// dated membership event as a guard against stale external overlays.
func membership(_ m:Move, _ teams:Set<Int>) -> String? {
 let type=m.typeDesc ?? ""; let desc=(m.description ?? "").lowercased()
 if ["Released","Declared Free Agency","Designated for Assignment","Outrighted"].contains(type) {return "remove"}
 if type == "Signed as Free Agent" && desc.contains("minor league") {return "remove"}
 if ["Trade","Claimed Off Waivers","Selected","Signed as Free Agent"].contains(type), let to=m.toTeam?.id, teams.contains(to) {return "team:\(to)"}
 return nil
}
func guarded(_ baseline:[Int:Member],_ history:[Evidence],_ moves:[Move],_ names:[Int:String],_ teams:Set<Int>) -> ([Int:Member],[Int:Member],[String]) {
 var warnings:[String]=[]; var latest:[Int:[Move]]=[:]
 for m in moves {guard let id=m.person?.id,let date=m.date, date.count>=10,membership(m,teams) != nil else {continue}
 let day=String(date.prefix(10)); let old=latest[id] ?? []; let prior=old.first?.date.map{String($0.prefix(10))} ?? ""
 if day>prior {latest[id]=[m]} else if day==prior && !old.contains(where:{$0.id==m.id}) {latest[id,default:[]].append(m)}
 }
 let filtered=history.filter { e in
 guard let ms=latest[e.player],let date=ms.first?.date else {return true}
 let day=String(date.prefix(10)); if day<e.dealDate {return true}
 let outcomes=Set(ms.compactMap{membership($0,teams)})
 if outcomes == ["team:\(e.to)"] {return e.status == "confirmed" && e.authority == "official"}
 warnings.append("Suppressed older/conflicting external evidence \(e.player) on \(e.dealDate); MLB membership event \(day)")
 return false
 }
 var result=reconcile(baseline,filtered,names,teams);result.2 += warnings
 return result
}
// Reject unexplained membership losses rather than publish a partial roster.
// A recent, unambiguous official membership event must support each removal.
func unexplainedLosses(_ previous:[Int:Member], _ incoming:[Int:Member], _ moves:[Move], _ teams:Set<Int>, since:String) -> [Int] {
 var latest:[Int:String]=[:]; var outcomes:[Int:Set<String>]=[:]
 for m in moves {
  guard let id=m.person?.id, let date=m.date, date.count>=10, let outcome=membership(m,teams) else {continue}
  let day=String(date.prefix(10)); guard day>=since else {continue}
  if day>(latest[id] ?? "") {latest[id]=day;outcomes[id]=[outcome]}
  else if day==latest[id] {outcomes[id,default:[]].insert(outcome)}
 }
 return previous.values.filter { old in
  if incoming[old.id]?.team==old.team {return false}
  guard let evidence=outcomes[old.id],evidence.count==1 else {return true}
  if let new=incoming[old.id] {return evidence != ["team:\(new.team)"]}
  return evidence != ["remove"]
 }.map(\.id).sorted()
}
func fetch<T:Decodable>(_ path:String,_ query:[String:String]) async throws -> T {var c=URLComponents(string:"https://statsapi.mlb.com/api/v1/"+path)!;c.queryItems=query.map{URLQueryItem(name:$0.key,value:$0.value)};var r=URLRequest(url:c.url!);r.timeoutInterval=25;let (d,res)=try await URLSession.shared.data(for:r);guard (res as? HTTPURLResponse)?.statusCode==200 else {throw URLError(.badServerResponse)};return try JSONDecoder().decode(T.self,from:d)}
func fixture(_ status:String,_ authority:String,_ to:Int=2)->Evidence {Evidence(player:10,from:1,to:to,dealDate:"2026-11-29",observed:"2026-11-30",status:status,authority:authority,level:"major",source:"fixture")}
let base=[10:Member(id:10,name:"Sample",team:1,position:"SS",availability:"active",pending:false)]
let p=fixture("pending","reporting");let c=fixture("confirmed","official");let x=fixture("cancelled","official")
let a=reconcile(base,[p,p],[:],[1,2]);precondition(a.0[10]?.team==1 && a.1[10]?.team==2 && a.1.count==1)
let b=reconcile(base,[p,c,p],[:],[1,2]);precondition(b.0[10]?.team==2 && b.1[10]?.pending==false)
let d=reconcile(base,[p,x],[:],[1,2]);precondition(d.1[10]?.team==1)
print("PASS official/projected separation, deduplication, confirmation and cancellation fixtures")
let departure=Move(id:99,person:Person(id:10,fullName:"Sample"),fromTeam:nil,toTeam:Club(id:2,name:"B"),date:"2026-12-01",typeDesc:"Declared Free Agency",description:nil)
precondition(guarded([:], [c,p], [departure], [10:"Sample"], [1,2]).1.isEmpty)
let newer=Move(id:100,person:Person(id:10,fullName:"Sample"),fromTeam:Club(id:2,name:"B"),toTeam:Club(id:1,name:"A"),date:"2026-12-01",typeDesc:"Claimed Off Waivers",description:nil)
precondition(guarded(base,[c,p],[newer],[:],[1,2]).1[10]?.team == 1)
precondition(guarded(base,[c,p],[],[:],[1,2]).0[10]?.team == 2)
print("PASS newer free agency and waiver claim block stale overlays; official announcement overlay retained")
precondition(unexplainedLosses(base,[:],[],[1,2],since:"2026-11-30")==[10])
precondition(unexplainedLosses(base,[:],[departure],[1,2],since:"2026-11-30").isEmpty)
precondition(unexplainedLosses(base,[:],[departure],[1,2],since:"2026-12-02")==[10])
precondition(unexplainedLosses(base,base,[],[1,2],since:"2026-11-30").isEmpty)
var transferred=base; transferred[10]?.team=2
let transfer=Move(id:101,person:Person(id:10,fullName:"Sample"),fromTeam:Club(id:1,name:"A"),toTeam:Club(id:2,name:"B"),date:"2026-12-01",typeDesc:"Trade",description:nil)
precondition(unexplainedLosses(base,transferred,[transfer],[1,2],since:"2026-11-30").isEmpty)
precondition(unexplainedLosses(base,transferred,[],[1,2],since:"2026-11-30")==[10])
print("PASS incomplete roster protection fixtures")
precondition(classify(Status(code:"D60",description:"60-day injured list")) == "injured")
precondition(classify(Status(code:nil,description:"Rehab Assignment")) == "rehab")
precondition(classify(nil) == "unknown")
precondition(!availability(base[10]!,active:[]).currentEligible)
precondition(availability(base[10]!,active:[10]).currentEligible)
precondition(!availability(a.1[10]!,active:[10]).currentEligible)
print("PASS availability classification and current/projected eligibility fixtures")
let cache=URL(fileURLWithPath:"roster-snapshot.json");let ledgerURL=URL(fileURLWithPath:"transaction-ledger.json")
if CommandLine.arguments.contains("--cached") {let s=try JSONDecoder().decode(Snapshot.self,from:Data(contentsOf:cache));print("CACHED snapshot from \(s.updated): \(s.clubs.count) teams, \(s.projected.count) projected players; not live");exit(0)}
if !CommandLine.arguments.contains("--live") {print("Run --live for MLB rosters and existing transaction ledger.");exit(0)}
do {
 let clubs:Clubs=try await fetch("teams",["sportId":"1"]);guard Set(clubs.teams.map(\.id)).count==30 else {throw URLError(.cannotParseResponse)}
 var activeByTeam:[Int:Set<Int>]=[:];var baseline:[Int:Member]=[:];var conflicts=Set<Int>();var warnings:[String]=[]
 for club in clubs.teams {let roster:Roster=try await fetch("teams/\(club.id)/roster",["rosterType":"40Man"]);guard !roster.roster.isEmpty else {throw URLError(.cannotParseResponse)};print("TEAM \(club.name): \(roster.roster.count)"); let active:Roster=try await fetch("teams/\(club.id)/roster",["rosterType":"active"]);activeByTeam[club.id]=Set(active.roster.map{$0.person.id});print("ACTIVE feed \(club.name): \(active.roster.count)")
 for e in roster.roster {let id=e.person.id;if let old=baseline[id],old.team != club.id {conflicts.insert(id)};baseline[id]=Member(id:id,name:e.person.fullName ?? "Player \(id)",team:club.id,position:e.position?.abbreviation,availability:classify(e.status),pending:false)} }
 for id in conflicts {baseline.removeValue(forKey:id);warnings.append("Duplicate baseline membership quarantined: \(id)")}
 let history=FileManager.default.fileExists(atPath:ledgerURL.path) ? try JSONDecoder().decode(Ledger.self,from:Data(contentsOf:ledgerURL)).history : []
 if history.isEmpty {warnings.append("No external ledger evidence; baseline only")}
 var names:[Int:String]=[:]
 for id in Set(history.map(\.player)) where baseline[id]==nil {struct People:Decodable {let people:[Person]};do {let people:People=try await fetch("people/\(id)",[:]);names[id]=people.people.first(where:{$0.id==id})?.fullName}catch {warnings.append("Identity fetch failed \(id)")}}
 let fmt=DateFormatter();fmt.locale=Locale(identifier:"en_US_POSIX");fmt.timeZone=TimeZone(identifier:"America/New_York");fmt.dateFormat="yyyy-MM-dd"
 let today=Date();let start=fmt.string(from:today.addingTimeInterval(-90*86400))
 let moves:Moves=try await fetch("transactions",["sportId":"1","startDate":start,"endDate":fmt.string(from:today)])
 print("MLB reconciliation window: \(start) through \(fmt.string(from:today)); \(moves.transactions.count) records")
 let result=guarded(baseline,history.filter{!conflicts.contains($0.player)},moves.transactions,names,Set(clubs.teams.map(\.id)));warnings += result.2
 if FileManager.default.fileExists(atPath:cache.path) {
  let previous=try JSONDecoder().decode(Snapshot.self,from:Data(contentsOf:cache))
  let losses=unexplainedLosses(previous.official,result.0,moves.transactions,Set(clubs.teams.map(\.id)),since:fmt.string(from:previous.updated))
  guard losses.isEmpty else {
   print("ROSTER PROTECTION: unexplained membership changes for player IDs \(losses); retaining previous generation")
   throw NSError(domain:"Unexplained roster membership losses",code:1)
  }
 }

 let rows=result.1.values.map{availability($0,active:activeByTeam[$0.team] ?? [])}.sorted{$0.player<$1.player}
 for (status,group) in Dictionary(grouping:rows,by:{$0.status}).sorted(by:{$0.key<$1.key}) {print("AVAILABILITY \(status): \(group.count)")}
 print("Active-feed eligible: \(rows.filter{$0.currentEligible}.count); projected candidates: \(rows.filter{$0.projectedCandidate}.count)")
 try JSONEncoder().encode(rows).write(to:URL(fileURLWithPath:"availability-snapshot.json"),options:.atomic)
