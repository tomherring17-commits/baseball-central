import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Person: Codable {let id:Int; let fullName:String?}
struct Team: Codable {let id:Int;let name:String?}
struct Side: Codable {let team:Team;let probablePitcher:Person?}
struct Sides: Codable {let away:Side;let home:Side}
struct Status: Codable {let abstractGameState:String;let detailedState:String}
struct Game: Codable {let gamePk:Int;let gameDate:String;let teams:Sides;let status:Status}
struct Day: Decodable {let games:[Game]}
struct Schedule: Decodable {let dates:[Day]}
struct Position: Codable {let abbreviation:String}
struct Player: Codable {let person:Person;let battingOrder:String?;let position:Position?;let allPositions:[Position]?}
struct BoxTeam: Codable {let team:Team;let players:[String:Player];let battingOrder:[Int]?;let pitchers:[Int]?}
struct BoxSides: Codable {let away:BoxTeam;let home:BoxTeam}
struct Box: Codable {let teams:BoxSides}
struct Entry: Codable {let order:Int;let player:Person;let position:String?}
struct Line: Codable {let team:Team;let state:String;let starters:[Entry];let startingPitcher:Person?;let pitcherState:String}
struct Change: Codable {let order:Int;let sequence:Int;let player:Person;let position:String?;let replaced:Person?}
struct LiveLine: Codable {let state:String;let current:[Entry];let changes:[Change];let pitchers:[Person];let currentPitcher:Person?;let warnings:[String]}
struct PlayFeed: Decodable {let allPlays:[Play]}
struct Play: Decodable {let about:About;let playEvents:[PlayEvent]}
struct About: Decodable {let inning:Int;let isTopInning:Bool;let atBatIndex:Int}
struct PlayEvent: Decodable {let index:Int?;let details:Details?;let player:Person?;let replacedPlayer:Person?;let position:Position?;let battingOrder:String?}
struct Details: Decodable {let eventType:String?;let event:String?;let description:String?}
struct SubEvent: Codable {let inning:Int;let half:String;let atBat:Int;let index:Int?;let kind:String;let team:Int;let player:Person?;let replaced:Person?;let position:String?;let battingOrder:String?;let description:String?}
struct Timeline: Codable {let state:String;let events:[SubEvent];let warnings:[String]}
func timeline(_ feed:PlayFeed,_ game:Game)->Timeline {
 var events=[SubEvent](),warnings=[String](),seen=Set<String>()
 for play in feed.allPlays.sorted(by:{$0.about.atBatIndex<$1.about.atBatIndex}) {
  for e in play.playEvents {
   let type=e.details?.eventType ?? ""
   let kind:String
   switch type {
   case "offensive_substitution": kind = e.position?.abbreviation == "PH" ? "pinchHitter" : e.position?.abbreviation == "PR" ? "pinchRunner" : "offensiveSubstitution"
   case "defensive_substitution": kind="defensiveSubstitution"
   case "defensive_switch": kind="defensivePositionChange"
   case "pitching_substitution": kind="pitchingChange"
   default: continue
   }
   let a=play.about;let offense=type=="offensive_substitution";let away=offense ? a.isTopInning : !a.isTopInning
   if let i=e.index {let key="\(a.atBatIndex):\(i)";guard seen.insert(key).inserted else{continue}}
   if e.player == nil {warnings.append("Missing incoming player at at-bat \(a.atBatIndex)")}
   events.append(SubEvent(inning:a.inning,half:a.isTopInning ? "top":"bottom",atBat:a.atBatIndex,index:e.index,kind:kind,team:away ? game.teams.away.team.id:game.teams.home.team.id,player:e.player,replaced:e.replacedPlayer,position:e.position?.abbreviation,battingOrder:e.battingOrder,description:e.details?.description))
  }
 }
 return Timeline(state:warnings.isEmpty ? "recorded":"partial",events:events,warnings:warnings)
}
func timelineFixtures() throws {
 let raw="""
 {"allPlays":[{"about":{"inning":7,"isTopInning":true,"atBatIndex":50},"playEvents":[{"index":0,"details":{"eventType":"offensive_substitution"},"player":{"id":1},"position":{"abbreviation":"PH"}},{"index":1,"details":{"eventType":"pitching_substitution"},"player":{"id":2}},{"index":2,"details":{"eventType":"defensive_switch"},"player":{"id":3}},{"index":3,"details":{"eventType":"offensive_substitution"},"player":{"id":4},"position":{"abbreviation":"PR"}},{"index":4,"details":{"eventType":"defensive_substitution"},"player":{"id":5}}]}]}
 """
 let g=Game(gamePk:1,gameDate:"",teams:Sides(away:Side(team:Team(id:10,name:nil),probablePitcher:nil),home:Side(team:Team(id:20,name:nil),probablePitcher:nil)),status:Status(abstractGameState:"Final",detailedState:"Final"))
 let t=timeline(try JSONDecoder().decode(PlayFeed.self,from:Data(raw.utf8)),g)
 precondition(t.events.map{$0.kind} == ["pinchHitter","pitchingChange","defensivePositionChange","pinchRunner","defensiveSubstitution"] && t.events.map{$0.team} == [10,20,20,10,20])
 print("PASS substitution event types, inning and team attribution fixtures")
}
struct Result: Codable {let game:Game;let away:Line;let home:Line;let awayLive:LiveLine;let homeLive:LiveLine;let timeline:Timeline}
func liveLine(_ b:BoxTeam,_ original:Line,_ status:Status)->LiveLine {
 guard original.state == "recordedStartingLineup" else {return LiveLine(state:"unavailable",current:[],changes:[],pitchers:[],currentPitcher:nil,warnings:[])}
 var current=[Entry](),changes=[Change](),warnings=[String]()
 for slot in 1...9 {
  let chain=b.players.values.compactMap { p -> (Int,Player)? in
   guard let raw=p.battingOrder,let n=Int(raw),n/100==slot else{return nil};return (n%100,p)
  }.sorted{$0.0<$1.0}
  guard let last=chain.last,chain.first?.0==0,Set(chain.map{$0.0}).count==chain.count else{warnings.append("Ambiguous batting slot \(slot)");continue}
  current.append(Entry(order:slot,player:last.1.person,position:last.1.position?.abbreviation))
  for i in chain.indices where i>0 {let p=chain[i];changes.append(Change(order:slot,sequence:p.0,player:p.1.person,position:p.1.position?.abbreviation,replaced:chain[i-1].1.person))}
 }
 if Set(current.map{$0.player.id}).count != current.count {warnings.append("Duplicate current batter");current=[]}
 let ids=b.pitchers ?? [];let pitchers=ids.compactMap{b.players["ID\($0)"]?.person};if pitchers.count != ids.count{warnings.append("Incomplete pitcher list")}
 let last=ids.last.flatMap{b.players["ID\($0)"]?.person}
 return LiveLine(state:status.abstractGameState=="Final" ? "finalRecorded" : "inProgressRecorded",current:current,changes:changes,pitchers:pitchers,currentPitcher:last,warnings:warnings)
}
struct Snapshot: Codable {let updated:Date;let games:[Result];let warnings:[String]}
let positions=Set(["C","1B","2B","3B","SS","LF","CF","RF","DH"])
func lineup(_ b:BoxTeam,_ s:Side,_ status:Status)->Line {
 let stopped=["postpon","cancel","suspend"].contains{status.detailedState.lowercased().contains($0)}
 let played = ["Live","Final"].contains(status.abstractGameState) && !stopped
 let entries=b.players.values.compactMap{p -> Entry? in
  guard let raw=p.battingOrder,let n=Int(raw),n%100==0,(1...9).contains(n/100) else{return nil}
  return Entry(order:n/100,player:p.person,position:p.allPositions?.first?.abbreviation ?? p.position?.abbreviation)
 }.sorted{$0.order<$1.order}
 let valid=entries.count==9 && Set(entries.map{$0.order}).count==9 && Set(entries.map{$0.player.id}).count==9 && Set(entries.compactMap{$0.position})==positions
 let listed=b.battingOrder == entries.map{$0.player.id}
 let state=stopped ? "unavailable" : !valid ? "awaitingLineup" : played ? "recordedStartingLineup" : listed ? "publishedUnverified" : "awaitingConfirmation"
 let actual=played ? b.pitchers?.first.flatMap{b.players["ID\($0)"]?.person} : nil
 return Line(team:s.team,state:state,starters:valid && !stopped ? entries:[],startingPitcher:stopped ? nil : actual ?? s.probablePitcher,pitcherState:stopped ? "unknown" : actual != nil ? "recorded" : s.probablePitcher != nil ? "probable" : "unknown")
}
func get<T:Decodable>(_ path:String) async throws -> T {
 var req=URLRequest(url:URL(string:"https://statsapi.mlb.com/api/v1/"+path)!);req.timeoutInterval=30
 let (data,response)=try await NetworkRetry.data(for:req)
 guard (response as? HTTPURLResponse)?.statusCode==200 else{throw URLError(.badServerResponse)}
 return try JSONDecoder().decode(T.self,from:data)
}
func fixtures(){
 let team=Team(id:147,name:"Fixture"), side=Side(team:Team(id:147,name:"Fixture"),probablePitcher:Person(id:99,fullName:"Probable"))
 var players=[String:Player]();for (i,p) in positions.sorted().enumerated(){players["ID\(i+1)"]=Player(person:Person(id:i+1,fullName:"Test"),battingOrder:String((i+1)*100),position:Position(abbreviation:p),allPositions:nil)}
 players["ID99"]=Player(person:Person(id:99,fullName:"Pitcher"),battingOrder:nil,position:Position(abbreviation:"P"),allPositions:nil)
 players["ID100"]=Player(person:Person(id:100,fullName:"Sub"),battingOrder:"101",position:Position(abbreviation:"C"),allPositions:nil)
 let box=BoxTeam(team:team,players:players,battingOrder:Array(1...9),pitchers:[99]);let final=Status(abstractGameState:"Final",detailedState:"Final"),preview=Status(abstractGameState:"Preview",detailedState:"Scheduled")
 precondition(lineup(box,side,final).state=="recordedStartingLineup" && lineup(box,side,final).startingPitcher?.id==99)
 precondition(lineup(box,side,preview).state=="publishedUnverified" && lineup(box,side,preview).pitcherState=="probable")
 precondition(lineup(BoxTeam(team:team,players:[:],battingOrder:[],pitchers:[]),side,preview).state=="awaitingLineup")
 precondition(lineup(box,side,Status(abstractGameState:"Preview",detailedState:"Postponed")).starters.isEmpty)
 let live=liveLine(box,lineup(box,side,final),final)
 precondition(live.current.count==9 && live.current.first?.player.id==100 && live.changes.count==1 && live.currentPitcher?.id==99)
 precondition(liveLine(box,lineup(box,side,preview),preview).current.isEmpty)
 print("PASS current batting slots, replacement chain, last pitcher and pregame exclusion")
 print("PASS original batting order, substitution exclusion, missing lineup, unverified pregame, pitcher status and postponement fixtures")
}
func run() async throws {
 var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"America/New_York")!;let year=cal.component(.year,from:Date())
 let args=CommandLine.arguments;var games=[Game]()
 if let i=args.firstIndex(of:"--date"),args.count>i+1 {let d=args[i+1];guard d.range(of:"^\\d{4}-\\d{2}-\\d{2}$",options:.regularExpression) != nil else{throw URLError(.badURL)};let s:Schedule=try await get("schedule?sportId=1&date=\(d)&hydrate=probablePitcher");games=s.dates.flatMap{$0.games}}
 else {for y in [year,year-1,year+1]{let s:Schedule=try await get("schedule?sportId=1&gameType=R&season=\(y)&hydrate=probablePitcher");games += s.dates.flatMap{$0.games}}
 let past=games.filter{$0.status.abstractGameState=="Final"}.sorted{$0.gameDate>$1.gameDate};let future=games.filter{$0.status.abstractGameState=="Preview" && !$0.status.detailedState.lowercased().contains("postpon")}.sorted{$0.gameDate<$1.gameDate};games=Array(past.prefix(3))+Array(future.prefix(3))}
 var seen=Set<Int>();var results=[Result]();var warnings=[String]()
 for g in games where seen.insert(g.gamePk).inserted {do{let b:Box=try await get("game/\(g.gamePk)/boxscore");guard b.teams.away.team.id==g.teams.away.team.id,b.teams.home.team.id==g.teams.home.team.id else{throw URLError(.cannotParseResponse)};let a=lineup(b.teams.away,g.teams.away,g.status),h=lineup(b.teams.home,g.teams.home,g.status);let al=liveLine(b.teams.away,a,g.status),hl=liveLine(b.teams.home,h,g.status);var t=Timeline(state:"unavailable",events:[],warnings:[]);if al.state != "unavailable" || hl.state != "unavailable" {do {let feed:PlayFeed=try await get("game/\(g.gamePk)/playByPlay");t=timeline(feed,g)}catch{t=Timeline(state:"failed",events:[],warnings:[String(describing:error)])}};warnings += t.warnings.map{"Game \(g.gamePk) timeline: \($0)"};print("TIMELINE \(g.gamePk) \(t.state) | \(t.events.count) events");for e in t.events {print("  \(e.half) \(e.inning) | team \(e.team) | \(e.kind) | \(e.description ?? e.player?.fullName ?? "unknown")")};results.append(Result(game:g,away:a,home:h,awayLive:al,homeLive:hl,timeline:t));for l in [al,hl]{print("LIVE \(l.state) | \(l.current.count)/9 | \(l.changes.count) batting replacements | \(l.pitchers.count) pitchers | last pitcher \(l.currentPitcher?.fullName ?? "unknown")");for c in l.changes{print("  Slot \(c.order): \(c.replaced?.fullName ?? "?") -> \(c.player.fullName ?? "?")")};warnings += l.warnings.map{"Game \(g.gamePk): \($0)"}};print("GAME \(g.gamePk) \(g.gameDate) \(g.status.detailedState)");for l in [a,h]{print("TEAM \(l.team.name ?? String(l.team.id)): \(l.state) | \(l.starters.count)/9 | pitcher \(l.startingPitcher?.fullName ?? "unknown") (\(l.pitcherState))");for p in l.starters{print("  \(p.order). \(p.player.fullName ?? String(p.player.id)) \(p.position ?? "?")")}}}catch{warnings.append("Game \(g.gamePk): \(error)")};try await Task.sleep(nanoseconds:200_000_000)}
 for w in warnings{print("WARNING: \(w)")};guard !results.isEmpty else{throw URLError(.resourceUnavailable)}
 let enc=JSONEncoder();enc.outputFormatting=[.prettyPrinted,.sortedKeys];try enc.encode(Snapshot(updated:Date(),games:results,warnings:warnings)).write(to:URL(fileURLWithPath:"game-lineup-snapshot.json"),options:.atomic);print("Saved game-lineup-snapshot.json: \(results.count) games; \(warnings.count) warnings")
}
do{fixtures();try timelineFixtures();if CommandLine.arguments.contains("--live"){try await run()}}catch{print("FAIL: \(error)");exit(1)}
