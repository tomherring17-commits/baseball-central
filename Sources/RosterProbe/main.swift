import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Club: Codable { let id:Int; let name:String }
struct Clubs: Codable { let teams:[Club] }
struct Person: Codable { let id:Int; let fullName:String? }
struct Position: Codable { let abbreviation:String? }
struct Status: Codable { let code:String?; let description:String? }
struct Entry: Codable { let person:Person; let position:Position?; let status:Status? }
struct Roster: Codable { let roster:[Entry] }
struct Evidence: Codable { let player:Int; let from:Int?; let to:Int; let dealDate:String; let observed:String; let status:String; let authority:String; let level:String; let source:String }
struct Ledger: Codable { let history:[Evidence] }
struct Member: Codable { let id:Int; let name:String; var team:Int; var position:String?; var availability:String; var pending:Bool }
struct Snapshot: Codable { let updated:Date; let clubs:[Club]; let official:[Int:Member]; let projected:[Int:Member]; let warnings:[String] }
// Availability is separate from membership and pending contract status.
func classify(_ status:Status?) -> String {
 let d=(status?.description ?? "").lowercased(); let c=(status?.code ?? "").uppercased()
 if d.contains("rehab") {return "rehab"}
 if d.contains("injured") || d.contains("disabled list") || ["IL7","IL10","IL15","IL60","D7","D10","D15","D60"].contains(c) {return "injured"}
 if d.contains("day-to-day") || d.contains("day to day") {return "day-to-day"}
 if d.contains("suspend") || d.contains("restricted") {return "restricted"}
 if d.contains("designated") || d.contains("outright") {return "ineligible"}
 if d.contains("option") || d.contains("minor league") {return "minors"}
 if d == "active" || c == "A" {return "active"}
 return "unknown"
}
struct AvailabilityRow: Codable {let player:Int;let team:Int;let status:String;let pending:Bool;let currentEligible:Bool;let projectedCandidate:Bool}
func availability(_ m:Member, active:Set<Int>) -> AvailabilityRow {
 let current = !m.pending && active.contains(m.id) && ["active","day-to-day"].contains(m.availability)
 let projected = !["ineligible","restricted"].contains(m.availability)
 return AvailabilityRow(player:m.id,team:m.team,status:m.availability,pending:m.pending,currentEligible:current,projectedCandidate:projected)
}
func reconcile(_ baseline:[Int:Member], _ history:[Evidence], _ names:[Int:String], _ teams:Set<Int>) -> ([Int:Member],[Int:Member],[String]) {
 var official=baseline; var projected=baseline; var warnings:[String]=[]
 let groups=Dictionary(grouping:history.filter{$0.level == "major" && teams.contains($0.to) && !$0.source.isEmpty},by:{$0.player})
 for (id,events) in groups {
  let conflictingDays=Set(Dictionary(grouping:events,by:{$0.dealDate}).filter{Set($0.value.map(\.to)).count > 1}.keys)
  if let newest=events.map(\.dealDate).max(), conflictingDays.contains(newest) {warnings.append("Conflicting latest destinations for \(id); retaining baseline");continue}
  let deals=Dictionary(grouping:events.filter{!conflictingDays.contains($0.dealDate)},by:{"\($0.to)|\($0.dealDate)"}).values.compactMap { group in group.sorted { a,b in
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
  if let e=deals.last(where:{$0.status == "confirmed" && $0.authority == "official"}) {if e.source != "MLB 40-man roster membership (not contract terms)" || baseline[id]?.team == e.to {apply(e,&official)}}
  projected[id]=official[id]
  if let e=deals.last, e.status == "pending", official[id]?.team != e.to, !deals.contains(where:{$0.status == "confirmed" && $0.to == e.to && $0.observed >= e.dealDate}) {apply(e,&projected)}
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
// Reject unexplained losses from the last verified official roster.
func unexplainedChanges(_ previous: Snapshot, _ baseline: [Int:Member], _ moves: [Move], _ teams: Set<Int>, since: String) -> [Int] {
 let latest = Dictionary(grouping: moves.filter { m in
  guard let date=m.date, date.count >= 10, String(date.prefix(10)) >= since, membership(m,teams) != nil else {return false}
  return m.person != nil
 }, by: {$0.person!.id})
 return previous.official.values.filter { old in
  let current=baseline[old.id]
  if current?.team == old.team {return false}
  let events=latest[old.id] ?? []
  guard let day=events.compactMap({$0.date.map{String($0.prefix(10))}}).max() else {return true}
  let outcomes=Set(events.filter{$0.date?.hasPrefix(day) == true}.compactMap{membership($0,teams)})
  if let current {return outcomes != ["team:\(current.team)"]}
  return outcomes != ["remove"]
 }.map(\.id).sorted()
}
func delayedDFARemoval(
    _ old: Member,
    _ baseline: [Int: Member],
    _ moves: [Move],
    _ teams: Set<Int>,
    since: String,
    lockoutDay: String
) -> Bool {
    guard baseline[old.id] == nil else {
        return false
    }

    let events = moves.filter {
        $0.person?.id == old.id &&
        ($0.date ?? "").count == 10 &&
        membership($0, teams) != nil
    }

    guard let day = events.compactMap(\.date).max(),
          day < since,
          day < lockoutDay else {
        return false
    }

    let latest = events.filter { $0.date == day }

    return !latest.isEmpty && latest.allSatisfy {
        $0.typeDesc == "Designated for Assignment" &&
        $0.toTeam?.id == old.team &&
        ($0.fromTeam == nil || $0.fromTeam?.id == old.team)
    }
}
// Additional conservative membership guard for lockout diagnostics.
func unexplainedAdditions(_ previous: Snapshot, _ baseline: [Int:Member], _ moves: [Move], _ teams: Set<Int>, since: String) -> [Int] {
 let additions = baseline.values.filter { previous.official[$0.id] == nil }
 return additions.filter { member in
  let events = moves.filter { $0.person?.id == member.id && ($0.date ?? "").count >= 10 && String(($0.date ?? "").prefix(10)) >= since && membership($0,teams) != nil }
  guard let day = events.compactMap({$0.date.map{String($0.prefix(10))}}).max() else {return true}
  return Set(events.filter{$0.date?.hasPrefix(day) == true}.compactMap{membership($0,teams)}) != ["team:\(member.team)"]
 }.map(\.id).sorted()
}
// Narrow delayed-signing exception for the configured December 2026 dispute.
// Date-only transactions on the lockout start day are not sufficient evidence.
func delayedPreLockoutSigning(_ member: Member, _ moves: [Move], _ teams: Set<Int>, since: String, lockoutDay: String) -> Bool {
 let events = moves.filter { $0.person?.id == member.id && ($0.date ?? "").count == 10 && membership($0,teams) != nil }
 guard let day = events.compactMap(\.date).max(), day < since, day < lockoutDay else { return false }
 let latest = events.filter { $0.date == day }
 return Set(latest.compactMap { membership($0,teams) }) == ["team:\(member.team)"] && latest.allSatisfy { $0.typeDesc == "Signed as Free Agent" }
}
// Record official roster membership as confirmation of a pending team assignment.
// Do not infer contract terms or cancellation from missing reports.
func confirmRosterMembership(_ baseline:[Int:Member], _ history:[Evidence], _ moves:[Move], _ teams:Set<Int>, today:String, requireTransaction:Bool = false) -> [Evidence] {
 var result=history
 let groups=Dictionary(grouping:history.filter{$0.level == "major" && teams.contains($0.to) && !$0.source.isEmpty && $0.dealDate <= today},by:{$0.player})
 for (id,events) in groups {
  guard let member=baseline[id], let day=events.map(\.dealDate).max() else {continue}
  let recent=events.filter{$0.dealDate == day}
  guard Set(recent.map(\.to)) == [member.team], !recent.contains(where:{$0.status == "cancelled" && $0.authority == "official"}), !recent.contains(where:{$0.status == "confirmed" && $0.authority == "official"}), recent.contains(where:{$0.status == "pending"}) else {continue}
  let relevant=moves.filter{$0.person?.id == id && ($0.date ?? "") >= day && membership($0,teams) != nil}
  if requireTransaction && relevant.isEmpty {continue}
  if let latest=relevant.compactMap({$0.date.map{String($0.prefix(10))}}).max() {
   let outcomes=Set(relevant.filter{$0.date?.hasPrefix(latest) == true}.compactMap{membership($0,teams)})
   guard outcomes == ["team:\(member.team)"] else {continue}
  }
  result.append(Evidence(player:id,from:nil,to:member.team,dealDate:day,observed:today,status:"confirmed",authority:"official",level:"major",source:requireTransaction ? "MLB roster and matching membership transaction (not contract terms)" : "MLB 40-man roster membership (not contract terms)"))
 }
 return result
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
// Fail closed when a previously published pending assignment disappears without
// a matching official resolution. Preserve the entire verified generation.
func unresolvedPending(_ previous:Snapshot, _ projected:[Int:Member], _ history:[Evidence], _ moves:[Move], _ teams:Set<Int>) -> [Int] {
 return previous.projected.values.filter { old in
  guard old.pending else {return false}
  if let current=projected[old.id], current.pending && current.team == old.team {return false}
  let events=history.filter{$0.player == old.id && $0.to == old.team && $0.level == "major" && !$0.source.isEmpty}
  guard let day=events.filter({$0.status == "pending"}).map(\.dealDate).max() else {return true}
  let official=events.filter{$0.dealDate == day && $0.authority == "official" && $0.observed >= day && ["confirmed","cancelled"].contains($0.status) && $0.source != "MLB 40-man roster membership (not contract terms)"}
  if let latest=official.map(\.observed).max() {
   let statuses=Set(official.filter{$0.observed == latest}.map(\.status))
   if statuses == ["cancelled"] {return false}
   if statuses == ["confirmed"], projected[old.id]?.team == old.team, projected[old.id]?.pending == false {return false}
  }
  let relevant=moves.filter{$0.person?.id == old.id && ($0.date ?? "") >= day && membership($0,teams) != nil}
  if let latest=relevant.compactMap({$0.date.map{String($0.prefix(10))}}).max(), Set(relevant.filter{$0.date?.hasPrefix(latest) == true}.compactMap{membership($0,teams)}) == ["team:\(old.team)"], projected[old.id]?.team == old.team, projected[old.id]?.pending == false {return false}
  return true
 }.map(\.id).sorted()
}
// Recovery must revisit older outstanding agreements, not just the rolling 90-day window.
func recoveryWindows(start: String, end: String, lockoutDay: String?, pendingDays: [String]) -> [(String,String)] {
 let f=DateFormatter(); f.locale=Locale(identifier:"en_US_POSIX"); f.timeZone=TimeZone(secondsFromGMT:0); f.dateFormat="yyyy-MM-dd"; f.isLenient=false
 let candidates=([start]+(lockoutDay.map{[$0]} ?? [])+pendingDays).filter{d in f.date(from:d).map{f.string(from:$0)==d} ?? false}
 guard let first=candidates.min(), var cursor=f.date(from:first), let last=f.date(from:end), cursor<=last else {return []}
 var windows:[(String,String)]=[]
 while cursor<=last {let stop=min(last,cursor.addingTimeInterval(89*86400));windows.append((f.string(from:cursor),f.string(from:stop)));cursor=stop.addingTimeInterval(86400)}
 return windows
}
func fetch<T:Decodable>(_ path:String,_ query:[String:String]) async throws -> T {var c=URLComponents(string:"https://statsapi.mlb.com/api/v1/"+path)!;c.queryItems=query.map{URLQueryItem(name:$0.key,value:$0.value)};var r=URLRequest(url:c.url!);r.timeoutInterval=25;let (d,res)=try await NetworkRetry.data(for:r);guard (res as? HTTPURLResponse)?.statusCode==200 else {throw URLError(.badServerResponse)};return try JSONDecoder().decode(T.self,from:d)}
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
precondition(classify(Status(code:"D60",description:"60-day injured list")) == "injured")
precondition(classify(Status(code:nil,description:"Rehab Assignment")) == "rehab")
precondition(classify(nil) == "unknown")
precondition(!availability(base[10]!,active:[]).currentEligible)
precondition(availability(base[10]!,active:[10]).currentEligible)
precondition(!availability(a.1[10]!,active:[10]).currentEligible)
print("PASS availability classification and current/projected eligibility fixtures")
let previousFixture=Snapshot(updated:Date(),clubs:[],official:base,projected:base,warnings:[])
precondition(unexplainedChanges(previousFixture,[:],[],[1,2],since:"2026-12-01") == [10])
precondition(unexplainedChanges(previousFixture,base,[],[1,2],since:"2026-12-01").isEmpty)
precondition(unexplainedChanges(previousFixture,[:],[departure],[1,2],since:"2026-12-01").isEmpty)
precondition(unexplainedChanges(previousFixture,[:],[departure],[1,2],since:"2026-12-02") == [10])
precondition(unexplainedChanges(previousFixture,b.0,[],[1,2],since:"2026-12-01") == [10])
let transfer=Move(id:101,person:Person(id:10,fullName:"Sample"),fromTeam:Club(id:1,name:"A"),toTeam:Club(id:2,name:"B"),date:"2026-12-01",typeDesc:"Trade",description:nil)
precondition(unexplainedChanges(previousFixture,b.0,[transfer],[1,2],since:"2026-12-01").isEmpty)
print("PASS incomplete roster protection fixtures")
let emptyFixture=Snapshot(updated:Date(),clubs:[],official:[:],projected:[:],warnings:[])
precondition(unexplainedAdditions(emptyFixture,base,[],[1,2],since:"2026-12-01") == [10])
precondition(unexplainedAdditions(emptyFixture,b.0,[transfer],[1,2],since:"2026-12-01").isEmpty)
precondition(unexplainedAdditions(previousFixture,base,[],[1,2],since:"2026-12-01").isEmpty)
print("PASS lockout addition protection fixtures")
let delayed = Move(id:102,person:Person(id:10,fullName:"Sample"),fromTeam:nil,toTeam:Club(id:2,name:"B"),date:"2026-12-01",typeDesc:"Signed as Free Agent",description:"Signed free agent")
precondition(delayedPreLockoutSigning(b.0[10]!,[delayed],[1,2],since:"2026-12-02",lockoutDay:"2026-12-02"))
precondition(!delayedPreLockoutSigning(base[10]!,[delayed],[1,2],since:"2026-12-02",lockoutDay:"2026-12-02"))
precondition(!delayedPreLockoutSigning(b.0[10]!,[delayed,departure],[1,2],since:"2026-12-02",lockoutDay:"2026-12-02"))
precondition(!delayedPreLockoutSigning(b.0[10]!,[],[1,2],since:"2026-12-02",lockoutDay:"2026-12-02"))
precondition(!delayedPreLockoutSigning(b.0[10]!,[delayed],[1,2],since:"2026-12-03",lockoutDay:"2026-12-01"))
print("PASS delayed pre-lockout signing fixtures")


let promoted=confirmRosterMembership(b.0,[p],[],[1,2],today:"2026-12-02")
precondition(promoted.count == 2 && promoted.last?.status == "confirmed")
precondition(confirmRosterMembership(b.0,promoted,[],[1,2],today:"2026-12-03").count == 2)
precondition(confirmRosterMembership(base,[p],[],[1,2],today:"2026-12-02").count == 1)
precondition(confirmRosterMembership(b.0,[p,x],[],[1,2],today:"2026-12-02").count == 2)
precondition(confirmRosterMembership(b.0,[p],[departure],[1,2],today:"2026-12-02").count == 1)
precondition(reconcile(b.0,[p],[:],[1,2]).1[10]?.pending == false)
precondition(reconcile(base,[p,fixture("pending","reporting",3)],[:],[1,2,3]).1[10]?.team == 1)
print("PASS roster confirmation, idempotence, cancellation and conflict fixtures")
let pendingFixture=Snapshot(updated:Date(),clubs:[],official:base,projected:a.1,warnings:[])
precondition(confirmRosterMembership(b.0,[p],[],[1,2],today:"2026-12-02",requireTransaction:true).count == 1)
precondition(confirmRosterMembership(b.0,[p],[transfer],[1,2],today:"2026-12-02",requireTransaction:true).count == 2)
precondition(unresolvedPending(pendingFixture,a.1,[p],[],[1,2]).isEmpty)
precondition(unresolvedPending(pendingFixture,base,[],[],[1,2]) == [10])
precondition(unresolvedPending(pendingFixture,base,[p],[],[1,2]) == [10])
precondition(unresolvedPending(pendingFixture,base,[p,x],[],[1,2]).isEmpty)
precondition(unresolvedPending(pendingFixture,b.1,[p,c],[],[1,2]).isEmpty)
precondition(unresolvedPending(pendingFixture,b.1,[p],[],[1,2]) == [10])
precondition(unresolvedPending(pendingFixture,b.1,[p],[transfer],[1,2]).isEmpty)
print("PASS pending agreement preservation fixtures")
let windows=recoveryWindows(start:"2027-03-01",end:"2027-04-01",lockoutDay:"2026-12-02",pendingDays:["2026-11-29"])
precondition(windows.count == 2 && windows.first?.0 == "2026-11-29" && windows.first?.1 == "2027-02-26" && windows.last?.0 == "2027-02-27" && windows.last?.1 == "2027-04-01")
precondition(recoveryWindows(start:"2027-03-01",end:"2027-04-01",lockoutDay:nil,pendingDays:["invalid"]).count == 1)
print("PASS recovery transaction window fixtures")
func rosterMode(_ value:String?) -> String {
 switch value {case "normal": return "normal"; case "lockout": return "lockout"; case "recovery": return "recovery"; default: return "unknown"}
}
precondition(rosterMode(nil)=="unknown" && rosterMode("invalid")=="unknown" && rosterMode("lockout")=="lockout" && rosterMode("recovery")=="recovery" && rosterMode("normal")=="normal")
print("PASS labour mode selection fixtures")
let mode=rosterMode(ProcessInfo.processInfo.environment["BC_LABOUR_MODE"])
let lockoutDay=ProcessInfo.processInfo.environment["BC_LOCKOUT_DAY"].flatMap { $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? $0 : nil }
let cache=URL(fileURLWithPath:"roster-snapshot.json");let ledgerURL=URL(fileURLWithPath:"transaction-ledger.json")
if CommandLine.arguments.contains("--cached") {let s=try JSONDecoder().decode(Snapshot.self,from:Data(contentsOf:cache));print("CACHED snapshot from \(s.updated): \(s.clubs.count) teams, \(s.projected.count) projected players; not live");exit(0)}
if !CommandLine.arguments.contains("--live") {print("Run --live for MLB rosters and existing transaction ledger.");exit(0)}
do {
 print("ROSTER LABOUR MODE: \(mode)")
 let clubs:Clubs=try await fetch("teams",["sportId":"1"]);guard Set(clubs.teams.map(\.id)).count==30 else {throw URLError(.cannotParseResponse)}
 var activeByTeam:[Int:Set<Int>]=[:];var baseline:[Int:Member]=[:];var conflicts=Set<Int>();var warnings:[String]=[]
 for club in clubs.teams {let roster:Roster=try await fetch("teams/\(club.id)/roster",["rosterType":"40Man"]);guard !roster.roster.isEmpty else {throw URLError(.cannotParseResponse)};print("TEAM \(club.name): \(roster.roster.count)"); let active:Roster=try await fetch("teams/\(club.id)/roster",["rosterType":"active"]);activeByTeam[club.id]=Set(active.roster.map{$0.person.id});print("ACTIVE feed \(club.name): \(active.roster.count)")
 for e in roster.roster {let id=e.person.id;if let old=baseline[id],old.team != club.id {conflicts.insert(id)};baseline[id]=Member(id:id,name:e.person.fullName ?? "Player \(id)",team:club.id,position:e.position?.abbreviation,availability:classify(e.status),pending:false)} }
 for id in conflicts {baseline.removeValue(forKey:id);warnings.append("Duplicate baseline membership quarantined: \(id)")}
 let previousSnapshot = FileManager.default.fileExists(atPath:cache.path) ? try JSONDecoder().decode(Snapshot.self,from:Data(contentsOf:cache)) : nil
 if mode != "normal", previousSnapshot?.projected.values.contains(where:{$0.pending}) == true, !FileManager.default.fileExists(atPath:ledgerURL.path) {
  print("PENDING AGREEMENT GUARD: missing ledger; retaining previous generation");throw URLError(.cannotParseResponse)
 }
 let history=FileManager.default.fileExists(atPath:ledgerURL.path) ? try JSONDecoder().decode(Ledger.self,from:Data(contentsOf:ledgerURL)).history : []
 if history.isEmpty {warnings.append("No external ledger evidence; baseline only")}
 var names:[Int:String]=[:]
 for id in Set(history.map(\.player)) where baseline[id]==nil {struct People:Decodable {let people:[Person]};do {let people:People=try await fetch("people/\(id)",[:]);names[id]=people.people.first(where:{$0.id==id})?.fullName}catch {warnings.append("Identity fetch failed \(id)")}}
 let fmt=DateFormatter();fmt.locale=Locale(identifier:"en_US_POSIX");fmt.timeZone=TimeZone(identifier:"America/New_York");fmt.dateFormat="yyyy-MM-dd"
 let today=Date();let start=fmt.string(from:today.addingTimeInterval(-90*86400))
 let end=fmt.string(from:today)
 let pendingIDs=Set(previousSnapshot?.projected.values.filter{$0.pending}.map(\.id) ?? [])
 let pendingDays=history.filter{pendingIDs.contains($0.player) && $0.status == "pending"}.map(\.dealDate)
 let windows=mode == "recovery" ? recoveryWindows(start:start,end:end,lockoutDay:lockoutDay,pendingDays:pendingDays) : [(start,end)]
 guard !windows.isEmpty else {throw URLError(.cannotParseResponse)}
 var allMoves:[Int:Move]=[:]
 for (first,last) in windows {
  let batch:Moves=try await fetch("transactions",["sportId":"1","startDate":first,"endDate":last])
  for move in batch.transactions {allMoves[move.id]=move}
  if mode == "recovery" {print("RECOVERY TRANSACTION WINDOW: \(first) through \(last); \(batch.transactions.count) records")}
 }
 let moves=Moves(transactions:Array(allMoves.values))
 print("MLB reconciliation window: \(windows.first!.0) through \(fmt.string(from:today)); \(moves.transactions.count) records")
 if FileManager.default.fileExists(atPath:cache.path) {
  let previous=try JSONDecoder().decode(Snapshot.self,from:Data(contentsOf:cache))
  let missing=unexplainedChanges(previous,baseline,moves.transactions,Set(clubs.teams.map(\.id)),since:fmt.string(from:previous.updated))
  let teamIDs = Set(clubs.teams.map(\.id))
  let since = fmt.string(from:previous.updated)
  let candidates = mode == "normal" ? [] : unexplainedAdditions(previous,baseline,moves.transactions,teamIDs,since:since)
  let additions = candidates.filter { id in
   guard mode == "lockout" || mode == "recovery", let day = lockoutDay, let member = baseline[id], delayedPreLockoutSigning(member,moves.transactions,teamIDs,since:since,lockoutDay:day) else { return true }
   print("DELAYED PRE-LOCKOUT SIGNING: \(id) \(member.name) team \(member.team)")
   return false
  }
  print("LOCKOUT ADDITION GUARD: \(mode == "normal" ? "inactive" : "active"); unexplained additions: \(additions.count)")
  if !additions.isEmpty {
   print("ROSTER PROTECTION: unexplained additions \(additions); retaining previous generation")
   throw URLError(.cannotParseResponse)
  }
  
  let unresolvedMissing = missing.filter { id in
   guard mode == "lockout" || mode == "recovery",
         let day = lockoutDay,
         let old = previous.official[id],
         !conflicts.contains(id),
         delayedDFARemoval(
             old, baseline, moves.transactions,
             teamIDs, since: since, lockoutDay: day
         ) else {
    return true
   }
   print("DELAYED PRE-LOCKOUT DFA: \(id) \(old.name)")
   return false
  }

  if !unresolvedMissing.isEmpty {
   print("ROSTER PROTECTION: unexplained membership changes for \(unresolvedMissing); retaining previous generation")
   throw URLError(.cannotParseResponse)
  }

 } else if mode != "normal" {
  print("ROSTER PROTECTION: no verified baseline in conservative mode")
  throw URLError(.cannotParseResponse)
 }
 let reconciledHistory=confirmRosterMembership(baseline,history,moves.transactions,Set(clubs.teams.map(\.id)),today:fmt.string(from:today),requireTransaction:mode != "normal")
 let result=guarded(baseline,reconciledHistory.filter{!conflicts.contains($0.player)},moves.transactions,names,Set(clubs.teams.map(\.id)));warnings += result.2
 if mode != "normal", let previousSnapshot {
  let unresolved=unresolvedPending(previousSnapshot,result.1,reconciledHistory,moves.transactions,Set(clubs.teams.map(\.id)))
  print("PENDING AGREEMENT GUARD: active; unresolved changes: \(unresolved.count)")
  if !unresolved.isEmpty {print("PENDING AGREEMENT GUARD: unresolved players \(unresolved); retaining previous generation");throw URLError(.cannotParseResponse)}
 }
 let rows=result.1.values.map{availability($0,active:activeByTeam[$0.team] ?? [])}.sorted{$0.player<$1.player}
 for (status,group) in Dictionary(grouping:rows,by:{$0.status}).sorted(by:{$0.key<$1.key}) {print("AVAILABILITY \(status): \(group.count)")}
 print("Active-feed eligible: \(rows.filter{$0.currentEligible}.count); projected candidates: \(rows.filter{$0.projectedCandidate}.count)")
 try JSONEncoder().encode(rows).write(to:URL(fileURLWithPath:"availability-snapshot.json"),options:.atomic)
 let snapshot=Snapshot(updated:Date(),clubs:clubs.teams,official:result.0,projected:result.1,warnings:warnings)
 try JSONEncoder().encode(snapshot).write(to:cache,options:.atomic)
 if reconciledHistory.count != history.count {try JSONEncoder().encode(Ledger(history:reconciledHistory)).write(to:ledgerURL,options:.atomic);print("Persisted \(reconciledHistory.count-history.count) roster membership confirmations")}
 for id in Set(history.map(\.player)).sorted() {print("PLAYER \(id) \(result.1[id]?.name ?? "unresolved") | official \(result.0[id]?.team.description ?? "none") | projected \(result.1[id]?.team.description ?? "none") | pending \(result.1[id]?.pending ?? false)")}
 for w in warnings {print("REVIEW \(w)")};print("Saved 30-team snapshot: \(result.0.count) official, \(result.1.count) projected")
} catch {print("FAIL refresh: \(error). Previous snapshot left unchanged; use --cached if available.");exit(1)}
