import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Club: Codable {let id:Int;let name:String}
struct Member: Codable {let id:Int;let name:String;let team:Int;let availability:String;let pending:Bool}
struct Snapshot: Codable {let updated:Date;let clubs:[Club];let projected:[Int:Member]}
struct Person: Codable {let id:Int;let fullName:String?}
struct Team: Codable {let id:Int}
struct Move: Codable {let id:Int?;let person:Person?;let toTeam:Team?;let fromTeam:Team?;let date:String?;let effectiveDate:String?;let typeDesc:String?;let description:String?}
struct Moves: Codable {let transactions:[Move]}
struct Event: Codable, Equatable {let player:Int;let name:String;let team:Int;let date:String;let status:String;let description:String}
struct Row: Codable {let player:Int;let name:String;let team:Int;let status:String;let pending:Bool;let inProjectedRoster:Bool;let event:Event?;let warning:String?}
struct Output: Codable {let updated:Date;let rosterUpdated:Date;let startDate:String;let endDate:String;let rows:[Row];let events:[Event];let warnings:[String]}
func event(_ m:Move, _ clubs:Set<Int>, _ today:String)->Event? {
 guard let p=m.person,let date=m.effectiveDate ?? m.date,date.count==10,date<=today else{return nil}
 let d=(m.description ?? "").lowercased(),t=(m.typeDesc ?? "").lowercased();let status:String
 if t.contains("activated") && (d.contains("injured list") || d.contains("disabled list")){status="activated"}
 else if t.contains("rehab") || d.contains("rehab assignment"){status="rehab"}
 else if (t.contains("injured list") || t.contains("disabled list") || d.contains("injured list") || d.contains("disabled list")) && (d.contains("placed") || d.contains("transferred") || t.contains("placed")){status="injured"}
 else{return nil}
 guard let team=m.toTeam?.id ?? m.fromTeam?.id,clubs.contains(team) else{return nil}
 return Event(player:p.id,name:p.fullName ?? "Player \(p.id)",team:team,date:date,status:status,description:m.description ?? m.typeDesc ?? "")
}
func resolve(_ m:Member?,_ events:[Event],_ rosterDay:String)->Row? {
 guard let id=m?.id ?? events.first?.player,let team=m?.team ?? events.first?.team else{return nil}
 let relevant=events.filter{$0.team==team};let latest=relevant.map(\.date).max();let last=relevant.filter{$0.date==latest};let conflict=Set(last.map(\.status)).count>1;let e=conflict ? nil:last.first
 if m==nil && (e==nil || e?.status=="activated"){return nil}
 var status=m?.availability ?? "unknown";var warning:String?=nil
 if m==nil {status="membershipUnverified";warning="Historical injury evidence only; current membership unverified"}
 else if m?.pending==true {status="pendingAgreement";warning="Not officially rostered"}
 else if ["restricted","ineligible"].contains(status) {warning="Roster restriction recorded"}
 else if conflict {status="unknown";warning="Conflicting same-day injury events"}
 else if let e=e {
  if e.date>=rosterDay {status=e.status=="activated" ? "activationRecorded":e.status;warning="Transaction evidence; medical readiness not verified"}
  else if status=="active" {status=e.status=="activated" ? "activationRecorded":"historicalInjury";warning="Newer active roster listing; medical readiness unverified"}
  else if status=="unknown" {warning="Historical transaction; current availability unverified"}
 }

 return Row(player:id,name:m?.name ?? e?.name ?? "Player \(id)",team:team,status:status,pending:m?.pending ?? false,inProjectedRoster:m != nil,event:e,warning:warning)
}
let test=Member(id:1,name:"Test",team:147,availability:"active",pending:false)
let injury=Event(player:1,name:"Test",team:147,date:"2026-07-01",status:"injured",description:"Placed on injured list")
let activation=Event(player:1,name:"Test",team:147,date:"2026-07-02",status:"activated",description:"Activated from injured list")
precondition(resolve(test,[injury],"2026-06-30")?.status=="injured")
precondition(resolve(test,[injury,activation],"2026-06-30")?.status=="activationRecorded")
precondition(resolve(test,[injury],"2026-07-03")?.status=="historicalInjury")
precondition(resolve(nil,[injury],"2026-07-03")?.inProjectedRoster==false)
precondition(resolve(nil,[injury,activation],"2026-07-03")==nil)
precondition(resolve(nil,[injury],"2026-07-03")?.status=="membershipUnverified")
precondition(resolve(Member(id:1,name:"Test",team:147,availability:"unknown",pending:true),[injury],"2026-07-03")?.status=="pendingAgreement")
print("PASS refined injury chronology, activation, conflicting roster evidence and missing membership fixtures")
if !CommandLine.arguments.contains("--live") && !CommandLine.arguments.contains("--reuse"){exit(0)}
do {
 let root=URL(fileURLWithPath:"refresh-cache");let pointer=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8);guard UUID(uuidString:pointer) != nil else{throw URLError(.cannotParseResponse)}
 let roster=try JSONDecoder().decode(Snapshot.self,from:Data(contentsOf:root.appendingPathComponent("generations/\(pointer)/roster-snapshot.json")));let clubs=Set(roster.clubs.map(\.id));guard clubs.count==30 else{throw URLError(.cannotParseResponse)}
 let fmt=DateFormatter();fmt.locale=Locale(identifier:"en_US_POSIX");fmt.timeZone=TimeZone(identifier:"America/New_York");fmt.dateFormat="yyyy-MM-dd";let now=Date();let today=fmt.string(from:now);let start=fmt.string(from:now.addingTimeInterval(-365*86400));var events:[Event]=[];var warnings:[String]=[];var fetched=now
 if CommandLine.arguments.contains("--reuse") {let prior=try JSONDecoder().decode(Output.self,from:Data(contentsOf:URL(fileURLWithPath:"injury-snapshot.json")));let age=now.timeIntervalSince(prior.updated);let month=Calendar(identifier:.gregorian).dateComponents(in:TimeZone(identifier:"America/New_York")!,from:now).month!;let limit:Double=(3...10).contains(month) ? 3600:21600;guard age>=0,age<limit,prior.endDate==today else{throw URLError(.cannotParseResponse)};fetched=prior.updated;events=prior.events;print("Reused \(events.count) injury events")} else {
 for i in 0..<14 {let end=now.addingTimeInterval(Double(-i*28)*86400);let begin=now.addingTimeInterval(Double(-min((i+1)*28,365))*86400);var url=URLComponents(string:"https://statsapi.mlb.com/api/v1/transactions")!;url.queryItems=[URLQueryItem(name:"sportId",value:"1"),URLQueryItem(name:"startDate",value:fmt.string(from:begin)),URLQueryItem(name:"endDate",value:fmt.string(from:end))];var request=URLRequest(url:url.url!);request.timeoutInterval=30;let (data,response)=try await NetworkRetry.data(for:request);guard (response as? HTTPURLResponse)?.statusCode==200 else{throw URLError(.badServerResponse)};let moves=try JSONDecoder().decode(Moves.self,from:data);let found=moves.transactions.compactMap{event($0,clubs,today)};for e in found where !events.contains(e){events.append(e)};print("PASS \(fmt.string(from:begin)) – \(fmt.string(from:end)): \(moves.transactions.count) transactions, \(found.count) injury events")}
 }
 let grouped=Dictionary(grouping:events,by:\.player);var rows=roster.projected.values.compactMap{resolve($0,grouped[$0.id] ?? [],fmt.string(from:roster.updated))};for (id,es) in grouped where roster.projected[id]==nil {for group in Dictionary(grouping:es,by:\.team).values {if let row=resolve(nil,group,fmt.string(from:roster.updated)){rows.append(row)}}};rows.sort{($0.team,$0.player)<($1.team,$1.player)}
 warnings.append("Transaction history only; missing events do not prove health. Outside-roster records are review candidates, not confirmed membership. No return-date forecasts or independent current IL feed.")
 for (status,group) in Dictionary(grouping:rows,by:\.status).sorted(by:{$0.key<$1.key}){print("STATUS \(status): \(group.count)")};for r in rows where r.team==147 && (r.status != "active" || r.warning != nil){print("YANKEES \(r.name): \(r.status) | \(r.warning ?? "recorded evidence")")}
 let output=Output(updated:fetched,rosterUpdated:roster.updated,startDate:start,endDate:today,rows:rows,events:events,warnings:warnings);try JSONEncoder().encode(output).write(to:URL(fileURLWithPath:"injury-snapshot.json"),options:.atomic);print("Saved injury-snapshot.json: \(rows.count) rows, \(events.count) events")
}catch{print("FAIL \(error); previous injury snapshot unchanged");exit(1)}
