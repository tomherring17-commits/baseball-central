import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Club: Codable {let id:Int;let name:String}
struct Member: Codable {let id:Int;let name:String;let team:Int;let pending:Bool}
struct Roster: Codable {let updated:Date;let clubs:[Club];let projected:[Int:Member]}
struct Schedule: Decodable {let dates:[Day]}
struct Day: Decodable {let games:[Game]}
struct Game: Decodable {let gamePk:Int;let gameDate:String;let status:Status;let teams:Sides}
struct Status: Decodable {let abstractGameState:String;let detailedState:String}
struct Sides: Decodable {let home:Side;let away:Side}
struct Side: Decodable {let team:Club}
struct Box: Decodable {let teams:BoxSides}
struct BoxSides: Decodable {let home:BoxTeam;let away:BoxTeam}
struct BoxTeam: Decodable {let players:[String:BoxPlayer]}
struct BoxPlayer: Decodable {let person:Person;let battingOrder:String?;let position:Position;let allPositions:[Position]?}
struct Person: Decodable {let id:Int}
struct Position: Decodable {let abbreviation:String}
struct Start: Codable {let player:Int;let position:String;let order:Int}
struct Observation: Codable {let game:Int;let date:String;let team:Int;let starts:[Start]}
struct Usage: Codable {let player:Int;let team:Int;let position:String;let last7:Int;let last15:Int;let last30:Int;let observed7:Int;let observed15:Int;let observed30:Int;let previousClubStarts:Int}
struct Output: Codable {let updated:Date;let rosterUpdated:Date;let season:Int;let observations:[Observation];let usage:[Usage];let warnings:[String]}
let positions=Set(["C","1B","2B","3B","SS","LF","CF","RF","DH"])
func starts(_ team:BoxTeam)->[Start] {
 team.players.values.compactMap{p in
 guard let raw=p.battingOrder,let order=Int(raw),order%100==0,(1...9).contains(order/100) else{return nil}
 let pos=p.allPositions?.first?.abbreviation ?? p.position.abbreviation
 guard positions.contains(pos) else{return nil}
 return Start(player:p.person.id,position:pos,order:order/100)
 }.sorted{$0.order<$1.order}
}
func valid(_ s:[Start])->Bool {s.count==9 && Set(s.map{$0.order}).count==9 && Set(s.map{$0.player}).count==9 && Set(s.map{$0.position}).count==9}
func aggregate(_ roster:Roster,_ obs:[Observation],_ windows:[Int:[Int]])->[Usage] {
 var result=[Usage]()
 for m in roster.projected.values.sorted(by:{$0.id<$1.id}) {
 let ids=windows[m.team] ?? [];let own=obs.filter{$0.team==m.team};let other=obs.filter{$0.team != m.team}
 for p in positions.sorted(){
 func count(_ n:Int)->(Int,Int){let set=Set(ids.prefix(n));let rows=own.filter{set.contains($0.game)};return(rows.filter{$0.starts.contains{$0.player==m.id && $0.position==p}}.count,rows.count)}
 let a=count(7),b=count(15),c=count(30);let previous=other.filter{$0.starts.contains{$0.player==m.id && $0.position==p}}.count
 if c.0>0 || previous>0 {result.append(Usage(player:m.id,team:m.team,position:p,last7:a.0,last15:b.0,last30:c.0,observed7:a.1,observed15:b.1,observed30:c.1,previousClubStarts:previous))}
 }
 }
 return result
}
func get<T:Decodable>(_ path:String) async throws ->T {
 let url=URL(string:"https://statsapi.mlb.com/api/v1/"+path)!;var req=URLRequest(url:url);req.timeoutInterval=30
 let (data,response)=try await NetworkRetry.data(for:req);guard (response as? HTTPURLResponse)?.statusCode==200 else{throw NSError(domain:"HTTP failure",code:1)};return try JSONDecoder().decode(T.self,from:data)
}
func fixtures() throws {
 let json=Data("{\"players\":{\"ID1\":{\"person\":{\"id\":1},\"battingOrder\":\"100\",\"position\":{\"abbreviation\":\"RF\"},\"allPositions\":[{\"abbreviation\":\"CF\"},{\"abbreviation\":\"RF\"}]},\"ID2\":{\"person\":{\"id\":2},\"battingOrder\":\"101\",\"position\":{\"abbreviation\":\"CF\"}}}}".utf8)
 let s=starts(try JSONDecoder().decode(BoxTeam.self,from:json));precondition(s.count==1 && s[0].position=="CF" && !valid(s))
 let r=Roster(updated:Date(),clubs:[],projected:[1:Member(id:1,name:"Test",team:2,pending:true)])
 let o=[Observation(game:1,date:"2026-09-01",team:2,starts:s),Observation(game:2,date:"2026-08-01",team:3,starts:s)]
 let u=aggregate(r,o,[2:[3,1]]);precondition(u.count==1 && u[0].last7==1 && u[0].observed7==1 && u[0].previousClubStarts==1)
 print("PASS starting-order parsing, substitutions, incomplete lineup rejection, missing games and previous-club separation")
}
func live() async throws {
 let root=URL(fileURLWithPath:"refresh-cache");let id=try String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8);guard UUID(uuidString:id) != nil else{throw NSError(domain:"Invalid cache pointer",code:1)}
 let roster=try JSONDecoder().decode(Roster.self,from:Data(contentsOf:root.appendingPathComponent("generations").appendingPathComponent(id).appendingPathComponent("roster-snapshot.json")))
 var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"America/New_York")!;let now=Date();let year=cal.component(.year,from:now)
 var season=year;var games=[Game]()
 for y in [year,year-1]{let schedule:Schedule=try await get("schedule?sportId=1&gameType=R&season=\(y)");games=schedule.dates.flatMap{$0.games}.filter{$0.status.abstractGameState=="Final" && !$0.status.detailedState.lowercased().contains("cancel")}.sorted{($0.gameDate,$0.gamePk)>($1.gameDate,$1.gamePk)};season=y;if !games.isEmpty{break}}
 guard !games.isEmpty else{throw NSError(domain:"No completed games",code:1)}
 var windows=[Int:[Int]]();for c in roster.clubs{windows[c.id]=Array(games.filter{$0.teams.home.team.id==c.id || $0.teams.away.team.id==c.id}.prefix(30).map{$0.gamePk})}
 let wanted=Set(windows.values.flatMap{$0});let selected=games.filter{wanted.contains($0.gamePk)};var obs=[Observation]();var warnings=[String]();var seen=Set<Int>()
 for g in selected where seen.insert(g.gamePk).inserted {
 do {let box:Box=try await get("game/\(g.gamePk)/boxscore");for (team,b) in [(g.teams.home.team.id,box.teams.home),(g.teams.away.team.id,box.teams.away)] where windows[team]?.contains(g.gamePk)==true {let s=starts(b);if valid(s){obs.append(Observation(game:g.gamePk,date:g.gameDate,team:team,starts:s))}else{warnings.append("Incomplete lineup \(g.gamePk) team \(team)")}}}catch{warnings.append("Game \(g.gamePk): \(error)")}
 if seen.count%50==0{print("Fetched \(seen.count)/\(wanted.count) games")};try await Task.sleep(nanoseconds:150_000_000)
 }
 guard !obs.isEmpty else{throw NSError(domain:"No valid starting lineups; previous output retained",code:1)}
 let usage=aggregate(roster,obs,windows)
 for c in roster.clubs {let n=obs.filter{$0.team==c.id}.count;print("TEAM \(c.name): \(n)/\(windows[c.id]?.count ?? 0) valid lineups");if n < (windows[c.id]?.count ?? 0){warnings.append("Partial coverage \(c.name)")}}
 for m in roster.projected.values.filter({$0.team==147}).sorted(by:{$0.name<$1.name}) {let rows=usage.filter{$0.player==m.id};if !rows.isEmpty{print("\(m.name): "+rows.map{"\($0.position) \($0.last7)/\($0.observed7), \($0.last15)/\($0.observed15), \($0.last30)/\($0.observed30); other club \($0.previousClubStarts)"}.joined(separator:" | "))}}
 let out=Output(updated:Date(),rosterUpdated:roster.updated,season:season,observations:obs,usage:usage,warnings:warnings);let enc=JSONEncoder();enc.outputFormatting=[.prettyPrinted,.sortedKeys];try enc.encode(out).write(to:URL(fileURLWithPath:"usage-snapshot.json"),options:.atomic);print("Saved usage-snapshot.json: season \(season), \(obs.count) team lineups, \(usage.count) player-position rows, \(warnings.count) warnings")
}
do {try fixtures();if CommandLine.arguments.contains("--live"){try await live()}else{print("Run --live after refresh; uses up to 30 completed regular-season games per team")}}catch{print("FAIL: \(error)");exit(1)}
