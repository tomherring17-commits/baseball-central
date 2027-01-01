import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Rank: Codable {let player:Int;let name:String;let team:Int;let score:Double?;let confidence:Double;let pending:Bool;let status:String}
struct Slot: Codable {let starter:Rank?}
struct Lineup: Codable {let team:Int;let slots:[Slot]}
struct Lineups: Codable {let rosterUpdated:Date;let teams:[Lineup]}
struct Rankings: Codable {let rosterUpdated:Date;let updated:Date;let rankings:[PitchRank]}
struct PitchRank: Codable {let player:Int;let team:Int;let position:String;let score:Double?;let confidence:Double;let pending:Bool;let status:String}
struct Team: Codable {let id:Int;let name:String}
struct Person: Codable {let id:Int;let fullName:String?}
struct Side: Codable {let team:Team;let probablePitcher:Person?}
struct Sides: Codable {let away:Side;let home:Side}
struct Status: Codable {let abstractGameState:String;let detailedState:String}
struct Game: Codable {let gamePk:Int;var seriesGameNumber:Int? = nil;var gamesInSeries:Int? = nil;let gameDate:String;let gameType:String;let teams:Sides;let status:Status}
struct Day: Codable {let games:[Game]}
struct Schedule: Codable {let dates:[Day]}
struct SplitType: Codable {let id:String
 init(from decoder:Decoder)throws {if let value=try? decoder.singleValueContainer().decode(String.self){id=value}else{let c=try decoder.container(keyedBy:Keys.self);id=try c.decode(String.self,forKey:.id)}}
 enum Keys:String,CodingKey{case id}
}
struct Split: Codable {let type:SplitType;let wins:Int;let losses:Int}
struct Records: Codable {let splitRecords:[Split]?}
struct Record: Codable {let team:Team;let wins:Int;let losses:Int;let records:Records?
 enum Keys:String,CodingKey{case team,wins,losses,records}
 struct Identity:Decodable{let id:Int;let name:String?}
 init(team:Team,wins:Int,losses:Int,records:Records?){self.team=team;self.wins=wins;self.losses=losses;self.records=records}
 init(from decoder:Decoder)throws{let c=try decoder.container(keyedBy:Keys.self);let t=try c.decode(Identity.self,forKey:.team);team=Team(id:t.id,name:t.name ?? "");wins=try c.decode(Int.self,forKey:.wins);losses=try c.decode(Int.self,forKey:.losses);records=try? c.decode(Records.self,forKey:.records)}
}
struct Division: Codable {let teamRecords:[Record]}
struct Standings: Codable {let records:[Division]}
struct Factor: Codable {let name:String;let weight:Double;let value:Double?}
struct Rated: Codable {var lineupEvidence:[String:String]? = nil;let game:Game;let score:Double?;let coverage:Double;let factors:[Factor]}
struct Output: Codable {let updated:Date;let rosterUpdated:Date;let standingsSeason:Int?;let date:String?;let games:[Rated];let warnings:[String]}
func mean(_ a:[Double])->Double? {a.isEmpty ? nil:a.reduce(0,+)/Double(a.count)}
func pct(_ r:Record?)->Double? {guard let r=r,r.wins+r.losses>0 else{return nil};return Double(r.wins)/Double(r.wins+r.losses)}
func form(_ r:Record?)->Double? {guard let s=r?.records?.splitRecords?.first(where:{$0.type.id=="lastTen"}),s.wins+s.losses>0 else{return nil};return 100*Double(s.wins)/Double(s.wins+s.losses)}
struct PublishedPlayer:Decodable {let person:Person;let battingOrder:String?;let position:PublishedPosition?;let allPositions:[PublishedPosition]?}
struct PublishedPosition:Decodable {let abbreviation:String}
struct PublishedTeam:Decodable {let team:TeamIdentity;let players:[String:PublishedPlayer];let battingOrder:[Int]?}
struct TeamIdentity:Decodable {let id:Int}
struct PublishedSides:Decodable {let away:PublishedTeam;let home:PublishedTeam}
struct PublishedBox:Decodable {let teams:PublishedSides}
func published(_ box:PublishedTeam,_ team:Int)->[Int:String]? {
 guard box.team.id==team,let order=box.battingOrder,order.count==9,Set(order).count==9 else{return nil}
 var result=[Int:String]()
 for (i,id) in order.enumerated(){guard let p=box.players["ID\(id)"],p.person.id==id,p.battingOrder==String((i+1)*100),let position=p.allPositions?.first?.abbreviation ?? p.position?.abbreviation else{return nil};result[id]=position}
 return Set(result.values)==Set(["C","1B","2B","3B","SS","LF","CF","RF","DH"]) ? result:nil
}
func publishedStrength(_ lineup:[Int:String],_ team:Int,_ ranks:[PitchRank])->Double? {
 let values=lineup.compactMap{ id,pos in ranks.first{$0.player==id && $0.team==team && $0.position==pos && !$0.pending && $0.confidence>=0.35}?.score }
 return values.count>=6 ? mean(values):nil
}
let americanLeague:Set<Int>=[108,110,111,114,116,117,118,133,136,139,140,141,142,145,147]
/// How much each club's games matter to the playoff race, 0-100.
/// Nil until every club has played a quarter of the season: before that the
/// table says little. Clubs near a cut-off line score high, clubs far above or
/// below it score low, and the race counts for more as the season goes on.
func stakes(_ records:[Int:Record],_ divisions:[Int:Int])->[Int:Double] {
 guard records.count==30,divisions.count==30,records.values.allSatisfy({$0.wins+$0.losses>=41}) else{return [:]}
 // Games the first club is ahead of the second.
 func lead(_ a:Record,_ b:Record)->Double {Double((a.wins-b.wins)+(b.losses-a.losses))/2}
 func order(_ rows:[Record])->[Record] {rows.sorted{let x=pct($0) ?? 0,y=pct($1) ?? 0;return x==y ? $0.team.id<$1.team.id:x>y}}
 var tables=[Int:[Record]]();for (id,row) in records {tables[divisions[id]!,default:[]].append(row)}
 for key in tables.keys {tables[key]=order(tables[key]!)}
 guard tables.count==6,tables.values.allSatisfy({$0.count==5}) else{return [:]}
 let leaders=Set(tables.values.map{$0[0].team.id});var result=[Int:Double]()
 for league in [true,false] {
  let chasing=order(records.values.filter{americanLeague.contains($0.team.id)==league && !leaders.contains($0.team.id)})
  guard chasing.count==12 else{return [:]}
  for row in records.values where americanLeague.contains(row.team.id)==league {
   let id=row.team.id,played=row.wins+row.losses,left=Double(max(0,162-played)),table=tables[divisions[id]!]!
   // Positive when ahead of the line, negative when behind it.
   var margins=[id==table[0].team.id ? lead(row,table[1]):lead(row,table[0])]
   if let place=chasing.firstIndex(where:{$0.team.id==id}) {margins.append(place<3 ? lead(row,chasing[3]):lead(row,chasing[2]))}
   let open=margins.filter{abs($0)<=left}
   let closeness=open.map{max(0,100-abs($0)*10)}.max() ?? 0
   result[id]=closeness*(0.4+0.6*min(1,Double(played)/162))
  }
 }
 return result
}
/// Average rating of a club's three best hitters who can play now. Injured and
/// unavailable players drop out, as does anyone left out of an announced lineup.
func starPower(_ team:Int,_ ranks:[PitchRank],_ announced:[Int:String]?)->Double? {
 let able:Set<String>=["active","unknown","historicalInjury","activationRecorded","day-to-day"]
 var best=[Int:Double]()
 for r in ranks where r.team==team && !["SP","RP"].contains(r.position) && !r.pending && r.confidence>=0.35 && able.contains(r.status) {
  if let announced=announced,announced[r.player]==nil {continue}
  if let score=r.score {best[r.player]=max(score,best[r.player] ?? 0)}
 }
 let top=best.values.sorted(by:>).prefix(3);return top.count==3 ? mean(Array(top)):nil
}
func rate(_ g:Game,_ lines:[Int:Lineup],_ ranks:[PitchRank],_ records:[Int:Record],_ divisions:[Int:Int],_ current:Bool,_ announced:[Int:[Int:String]] = [:],_ stake:[Int:Double] = [:],_ stars:[Int:Double] = [:])->Rated {
 let a=g.teams.away,h=g.teams.home
 func hitters(_ s:Side)->[Rank] {lines[s.team.id]?.slots.compactMap{$0.starter}.filter{!$0.pending && $0.confidence>=0.35} ?? []}
 func offense(_ s:Side)->Double? {if let actual=announced[s.team.id]{return publishedStrength(actual,s.team.id,ranks)};let x=hitters(s).compactMap{$0.score};return x.count>=6 ? mean(x):nil}
 func pitcher(_ s:Side)->Double? {guard let id=s.probablePitcher?.id else{return nil};return ranks.first{$0.player==id && $0.team==s.team.id && $0.position=="SP" && !$0.pending && $0.confidence>=0.35}?.score}
 let ap=pitcher(a),hp=pitcher(h),ao=offense(a),ho=offense(h),aw=pct(records[a.team.id]),hw=pct(records[h.team.id])
 func pair(_ x:Double?,_ y:Double?,_ f:(Double,Double)->Double)->Double? {guard let x=x,let y=y else{return nil};return f(x,y)}
 let factors=[Factor(name:"Starting pitcher matchup",weight:20,value:pair(ap,hp){($0+$1)/2}),Factor(name:"Team quality",weight:20,value:pair(aw,hw){min(100,($0+$1)*50)}),Factor(name:"Competitiveness",weight:15,value:pair(aw,hw){max(0,100-abs($0-$1)*200)}),Factor(name:"Offense and pitching matchup",weight:15,value:pair(pair(ao,ho){($0+$1)/2},pair(ap,hp){($0+$1)/2}){($0+$1)/2}),Factor(name:"Playoff implications",weight:10,value:pair(stake[a.team.id],stake[h.team.id]){($0+$1)/2}),Factor(name:"Recent form",weight:10,value:current ? pair(form(records[a.team.id]),form(records[h.team.id])){($0+$1)/2}:nil),Factor(name:"Star availability",weight:5,value:pair(stars[a.team.id],stars[h.team.id]){($0+$1)/2}),Factor(name:"Divisional importance",weight:5,value:divisions[a.team.id].flatMap{d in divisions[h.team.id].map{$0==d ? 100.0:40.0}})]
 let covered=factors.filter{$0.value != nil};let w=covered.reduce(0){$0+$1.weight};let score=w>=35 ? covered.reduce(0){$0+($1.value ?? 0)*$1.weight}/w:nil
 return Rated(lineupEvidence:["away":announced[a.team.id] == nil ? "projected" : "publishedUnverified", "home":announced[h.team.id] == nil ? "projected" : "publishedUnverified"],game:g,score:score,coverage:w/100,factors:factors)
}
struct PitchEntry:Decodable {let rank:Rank}
struct ReliefSlot:Decodable {let pitcher:PitchEntry}
struct RotationTeam:Decodable {let team:Int;let mostLikely:[PitchEntry]}
struct BullpenTeam:Decodable {let team:Int;let mostLikely:[ReliefSlot]}
struct RotationData:Decodable {let rosterUpdated:Date;let teams:[RotationTeam]}
struct BullpenData:Decodable {let rosterUpdated:Date;let teams:[BullpenTeam]}
struct SeriesRating:Codable {let games:[Game];let score:Double?;let coverage:Double;let factors:[Factor]}
struct SeriesOutput:Codable {let updated:Date;let rosterUpdated:Date;let standingsSeason:Int?;let series:[SeriesRating];let warnings:[String]}
func groupSeries(_ games:[Game])->[[Game]] {
 var groups=[[Game]]();var latest=[String:Int]();var seen=Set<Int>()
 for g in games.sorted(by:{$0.gameDate<$1.gameDate}) where seen.insert(g.gamePk).inserted {
  let key="\(g.teams.away.team.id)-\(g.teams.home.team.id)"
  if let i=latest[key],let last=groups[i].last,let a=last.seriesGameNumber,let b=g.seriesGameNumber,b==a+1,let total=g.gamesInSeries,total==last.gamesInSeries,b<=total,let d=parse(g.gameDate),let prev=parse(last.gameDate),d.timeIntervalSince(prev)<=3*86400 {groups[i].append(g)}else{latest[key]=groups.count;groups.append([g])}
 }
 return groups.filter{$0.count>=2}
}
func seriesRate(_ games:[Game],_ lines:[Int:Lineup],_ rotations:[Int:[Rank]],_ bullpens:[Int:[Rank]],_ records:[Int:Record],_ divisions:[Int:Int],_ current:Bool,_ stake:[Int:Double] = [:],_ stars:[Int:Double] = [:])->SeriesRating {
 let a=games[0].teams.away.team.id,h=games[0].teams.home.team.id
 func strength(_ rows:[Rank],_ minimum:Int)->Double? {let scores=rows.filter{!$0.pending && $0.confidence>=0.35}.compactMap{$0.score};return scores.count>=minimum ? mean(scores):nil}
 func pair(_ x:Double?,_ y:Double?,_ f:(Double,Double)->Double)->Double? {guard let x=x,let y=y else{return nil};return f(x,y)}
 func average(_ x:Double,_ y:Double)->Double{(x+y)/2}
 let aw=pct(records[a]),hw=pct(records[h])
 let factors=[Factor(name:"Team quality",weight:20,value:pair(aw,hw){($0+$1)*50}),Factor(name:"Starting rotation strength",weight:20,value:pair(strength(rotations[a] ?? [],3),strength(rotations[h] ?? [],3),average)),Factor(name:"Competitiveness",weight:15,value:pair(aw,hw){max(0,100-abs($0-$1)*200)}),Factor(name:"Offensive strength",weight:5,value:pair(strength(lines[a]?.slots.compactMap{$0.starter} ?? [],6),strength(lines[h]?.slots.compactMap{$0.starter} ?? [],6),average)),Factor(name:"Star availability",weight:5,value:pair(stars[a],stars[h],average)),Factor(name:"Bullpen strength",weight:10,value:pair(strength(bullpens[a] ?? [],5),strength(bullpens[h] ?? [],5),average)),Factor(name:"Playoff implications",weight:10,value:pair(stake[a],stake[h],average)),Factor(name:"Recent form",weight:10,value:current ? pair(form(records[a]),form(records[h]),average):nil),Factor(name:"Divisional importance",weight:5,value:divisions[a].flatMap{d in divisions[h].map{$0==d ? 100.0:40.0}})]
 let covered=factors.filter{$0.value != nil};let w=covered.reduce(0){$0+$1.weight};return SeriesRating(games:games,score:w>=35 ? covered.reduce(0){$0+($1.value ?? 0)*$1.weight}/w:nil,coverage:w/100,factors:factors)
}
func parse(_ s:String)->Date? {let f=ISO8601DateFormatter();return f.date(from:s) ?? {f.formatOptions=[.withInternetDateTime,.withFractionalSeconds];return f.date(from:s)}()}
func eligible(_ g:Game,_ now:Date)->Bool {g.gameType=="R" && g.status.abstractGameState=="Preview" && !["postponed","cancelled","canceled","suspended","tbd"].contains(where:{g.status.detailedState.lowercased().contains($0)}) && (parse(g.gameDate) ?? .distantPast)>now}
func get<T:Decodable>(_ path:String) async throws ->T {var req=URLRequest(url:URL(string:"https://statsapi.mlb.com/api/v1/"+path)!);req.timeoutInterval=30;let (data,response)=try await NetworkRetry.data(for:req);guard (response as? HTTPURLResponse)?.statusCode==200 else{throw URLError(.badServerResponse)};return try JSONDecoder().decode(T.self,from:data)}
func load<T:Decodable>(_ type:T.Type,_ url:URL)throws->T {try JSONDecoder().decode(type,from:Data(contentsOf:url))}
func run() async throws {
 let root=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("depth-cache");let id=try String(contentsOf:root.appendingPathComponent("current")).trimmingCharacters(in:.whitespacesAndNewlines);guard id.range(of:"^stage\\.[a-zA-Z0-9]+$",options:.regularExpression) != nil else{throw URLError(.cannotParseResponse)}
 let dir=root.appendingPathComponent("generations/"+id);let lines=try load(Lineups.self,dir.appendingPathComponent("likely-lineup-snapshot.json"));let ranks=try load(Rankings.self,dir.appendingPathComponent("ranking-snapshot.json"));guard lines.rosterUpdated==ranks.rosterUpdated,Set(lines.teams.map{$0.team}).count==30 else{throw URLError(.cannotParseResponse)}
 let now=Date();var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"America/New_York")!;let year=cal.component(.year,from:now);let fmt=DateFormatter();fmt.calendar=cal;fmt.timeZone=cal.timeZone;fmt.locale=Locale(identifier:"en_US_POSIX");fmt.dateFormat="yyyy-MM-dd"
 var games=[Game]();for y in year...year+1 {let s:Schedule=try await get("schedule?sportId=1&gameType=R&season=\(y)&hydrate=probablePitcher");games += s.dates.flatMap{$0.games}.filter{eligible($0,now)};if !games.isEmpty{break}}
 games.sort{$0.gameDate<$1.gameDate};let upcoming=games;let day=games.first.flatMap{parse($0.gameDate)}.map{fmt.string(from:$0)};var seen=Set<Int>();games=games.filter{seen.insert($0.gamePk).inserted}
 var warnings=["Heuristic viewing appeal, not win probability. Playoff implications need a quarter of the current season; star availability uses ranked hitters listed as able to play.","Probable pitchers are not inferred from rotation order; pending hitters excluded from matchup evidence.","Game day grouped in US Eastern time; displayed times in UK time. Published pregame lineups are unverified; fetched within 24 hours of first pitch. Missing published-player ratings are not replaced with projected players."]
 if now.timeIntervalSince(ranks.updated)>86400{warnings.append("Depth chart older than 24 hours.")}
 let gameYear=games.first.flatMap{parse($0.gameDate)}.map{cal.component(.year,from:$0)} ?? year
 var records=[Int:Record](),divisions=[Int:Int]();var used:Int?
 for y in [min(year,gameYear),min(year,gameYear)-1] {do {let s:Standings=try await get("standings?leagueId=103,104&season=\(y)&standingsTypes=regularSeason");let rows=s.records.flatMap{$0.teamRecords};if rows.count==30 && Set(rows.map{$0.team.id}).count==30 && rows.allSatisfy({$0.wins+$0.losses>0}) {for (i,d) in s.records.enumerated(){for r in d.teamRecords{records[r.team.id]=r;divisions[r.team.id]=i}};used=y;print("PASS standings \(y): \(rows.count) teams");break};warnings.append("Standings incomplete for \(y): \(rows.count) rows")}catch{warnings.append("Standings unavailable for \(y): \(error)")}}
 if used != gameYear{warnings.append("Prior-season or missing standings; recent form omitted.")}
 let byTeam=Dictionary(uniqueKeysWithValues:lines.teams.map{($0.team,$0)});var results=[Rated]()
 // A finished season's table says nothing about the next one's race.
 let stake=used==gameYear ? stakes(records,divisions):[:]
 var stars=[Int:Double]();for team in byTeam.keys {stars[team]=starPower(team,ranks.rankings,nil)}
 for g in games {var announced=[Int:[Int:String]]();if let date=parse(g.gameDate),date.timeIntervalSince(now)<=86400 {do {let box:PublishedBox=try await get("game/\(g.gamePk)/boxscore");announced[g.teams.away.team.id]=published(box.teams.away,g.teams.away.team.id);announced[g.teams.home.team.id]=published(box.teams.home,g.teams.home.team.id)}catch{warnings.append("Lineup retrieval failed for \(g.gamePk): \(error)")}};var tonight=stars;for (team,lineup) in announced {tonight[team]=starPower(team,ranks.rankings,lineup)};let r=rate(g,byTeam,ranks.rankings,records,divisions,used==gameYear,announced,stake,tonight);results.append(r);print("LINEUP EVIDENCE \(g.gamePk): away \(r.lineupEvidence?["away"] ?? "unknown"), home \(r.lineupEvidence?["home"] ?? "unknown")")};let rated=results.sorted{let a=$0.score ?? -1,b=$1.score ?? -1;let da=parse($0.game.gameDate).map{fmt.string(from:$0)} ?? "";let db=parse($1.game.gameDate).map{fmt.string(from:$0)} ?? "";if da != db{return da<db};return a==b ? $0.game.gamePk<$1.game.gamePk:a>b}
 if rated.isEmpty{warnings.append("No upcoming regular-season games returned for searched seasons.")}
 let output=Output(updated:now,rosterUpdated:ranks.rosterUpdated,standingsSeason:used,date:day,games:rated,warnings:warnings);let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys];try encoder.encode(output).write(to:URL(fileURLWithPath:"watch-snapshot.json"),options:.atomic)
 let rotation=try load(RotationData.self,dir.appendingPathComponent("rotation-snapshot.json"));let bullpen=try load(BullpenData.self,dir.appendingPathComponent("bullpen-snapshot.json"));guard rotation.rosterUpdated==ranks.rosterUpdated,bullpen.rosterUpdated==ranks.rosterUpdated else{throw URLError(.cannotParseResponse)}
 let rotations=Dictionary(uniqueKeysWithValues:rotation.teams.map{($0.team,$0.mostLikely.map{$0.rank})});let bullpens=Dictionary(uniqueKeysWithValues:bullpen.teams.map{($0.team,$0.mostLikely.map{$0.pitcher.rank})})
 let start=upcoming.first.flatMap{parse($0.gameDate)} ?? now;let horizon=cal.date(byAdding:.day,value:7,to:cal.startOfDay(for:start)) ?? start
 let groups=groupSeries(upcoming).filter{($0.first.flatMap{parse($0.gameDate)} ?? .distantFuture)<horizon}
 let series=groups.map{seriesRate($0,byTeam,rotations,bullpens,records,divisions,used==gameYear,stake,stars)}.sorted{let a=$0.score ?? -1,b=$1.score ?? -1;return a==b ? $0.games[0].gamePk<$1.games[0].gamePk:a>b}
 let seriesWarnings=warnings+["Series uses projected rotation and bullpen strength, not announced pitching assignments. Only groups with at least two future games and consecutive series metadata are included. Seven-day window starts on next scheduled game day."]
 try encoder.encode(SeriesOutput(updated:now,rosterUpdated:ranks.rosterUpdated,standingsSeason:used,series:series,warnings:seriesWarnings)).write(to:URL(fileURLWithPath:"series-snapshot.json"),options:.atomic)
 for r in series.prefix(10){let g=r.games[0];print("SERIES \(g.teams.away.team.name) @ \(g.teams.home.team.name) | \(r.games.count) upcoming games | \(g.gameDate) | score \(r.score.map{String(format:"%.1f",$0)} ?? "unrated") | evidence \(Int(r.coverage*100))%")};print("Saved series-snapshot.json: \(series.count) series")

 fmt.timeZone=TimeZone(identifier:"Europe/London");fmt.dateFormat="EEE d MMM HH:mm z";for r in rated.prefix(20) {print("GAME \(r.game.teams.away.team.name) @ \(r.game.teams.home.team.name) | \(parse(r.game.gameDate).map{fmt.string(from:$0)} ?? "TBD") | score \(r.score.map{String(format:"%.1f",$0)} ?? "unrated") | evidence \(Int(r.coverage*100))%")};for w in warnings{print("WARNING: \(w)")};print("Saved watch-snapshot.json: \(rated.count) games; Eastern date \(day ?? "none")")
}
func fixtures() {
 let sample = #"{"records":[{"teamRecords":[{"team":{"id":147},"wins":90,"losses":72,"records":{"splitRecords":[{"type":"lastTen","wins":7,"losses":3}]}},{"team":{"id":111},"wins":80,"losses":82,"records":{"splitRecords":[{"type":{"id":"lastTen"},"wins":4,"losses":6}]}},{"team":{"id":136},"wins":81,"losses":81,"records":{"splitRecords":[{"type":42}]}}]}]}"#
 let decoded=try! JSONDecoder().decode(Standings.self,from:Data(sample.utf8));let rows=decoded.records[0].teamRecords;precondition(rows.count==3 && form(rows[0])==70 && form(rows[1])==40 && form(rows[2])==nil && pct(rows[2])==0.5);print("PASS standings ID-only teams, string/object split types and malformed optional form")

 let a=Team(id:1,name:"A"),b=Team(id:2,name:"B");let g=Game(gamePk:1,gameDate:"2030-04-01T18:00:00Z",gameType:"R",teams:Sides(away:Side(team:a,probablePitcher:nil),home:Side(team:b,probablePitcher:nil)),status:Status(abstractGameState:"Preview",detailedState:"Scheduled"));let r=rate(g,[:],[],[:],[:],false);precondition(r.score==nil && r.coverage==0);let records=[1:Record(team:a,wins:80,losses:80,records:nil),2:Record(team:b,wins:80,losses:80,records:nil)];let x=rate(g,[:],[],records,[1:0,2:0],false);precondition(x.coverage==0.4 && x.score==75);precondition(eligible(g,Date(timeIntervalSince1970:0)));precondition(!eligible(g,.distantFuture));print("PASS missing evidence, weighted score, future schedule eligibility fixtures")
}
func seriesFixtures(){
 let a=Team(id:1,name:"A"),b=Team(id:2,name:"B")
 func game(_ id:Int,_ number:Int,_ date:String)->Game{Game(gamePk:id,seriesGameNumber:number,gamesInSeries:3,gameDate:date,gameType:"R",teams:Sides(away:Side(team:a,probablePitcher:nil),home:Side(team:b,probablePitcher:nil)),status:Status(abstractGameState:"Preview",detailedState:"Scheduled"))}
 let g=game(1,1,"2030-04-01T18:00:00Z"),h=game(2,2,"2030-04-02T18:00:00Z"),j=game(3,1,"2030-04-05T18:00:00Z")
 let groups=groupSeries([h,g,g,j]);precondition(groups.count==1 && groups[0].count==2)
 let r=seriesRate(groups[0],[:],[:],[:],[:],[:],false);precondition(r.score==nil && r.coverage==0)
 let records=[1:Record(team:a,wins:80,losses:80,records:nil),2:Record(team:b,wins:80,losses:80,records:nil)]
 let x=seriesRate(groups[0],[:],[:],[:],records,[1:0,2:0],false);precondition(x.score==75 && x.coverage==0.4);print("PASS series grouping, duplicate rejection, separate series and missing evidence fixtures")
}
func lineupFixtures(){
 let positions=["C","1B","2B","3B","SS","LF","CF","RF","DH"]
 let raw=Dictionary(uniqueKeysWithValues:positions.enumerated().map{ i,p in ("ID\(i+1)",PublishedPlayer(person:Person(id:i+1,fullName:nil),battingOrder:String((i+1)*100),position:PublishedPosition(abbreviation:p),allPositions:nil))})
 let box=PublishedTeam(team:TeamIdentity(id:1),players:raw,battingOrder:Array(1...9))
 let actual=published(box,1)!;precondition(actual.count==9 && published(box,2)==nil)
 let ranks=positions.enumerated().map{i,p in PitchRank(player:i+1,team:1,position:p,score:80,confidence:1,pending:false,status:"active")}
 precondition(publishedStrength(actual,1,ranks)==80 && publishedStrength(actual,1,Array(ranks.prefix(5)))==nil)
 print("PASS published lineup validation, team identity, player rating coverage")
}
func stakesFixtures(){
 // Six divisions of five, 120 games played; only the gaps matter.
 let al=americanLeague.sorted(),nl=Array(Set((Array(108...121)+Array(133...147)+[158])).subtracting(americanLeague)).sorted();precondition(al.count==15 && nl.count==15)
 var records=[Int:Record](),divisions=[Int:Int]()
 func set(_ id:Int,_ wins:Int,_ played:Int=120){records[id]=Record(team:Team(id:id,name:""),wins:wins,losses:played-wins,records:nil)}
 for (i,id) in (al+nl).enumerated(){divisions[id]=i/5;set(id,[75,60,55,50,35][i%5])}
 set(al[1],74) // one game behind a division leader
 let s=stakes(records,divisions);precondition(s.count==30)
 precondition(s[al[0]]!>70 && s[al[1]]!>70);precondition(s[al[4]]!<20);precondition(s[al[0]]!>s[nl[0]]!)
 set(al[2],20,40);precondition(stakes(records,divisions).isEmpty)
 // Ten games left, fifteen back: eliminated.
 for (i,id) in (al+nl).enumerated(){set(id,[95,85,80,76,61][i%5],152)};precondition(stakes(records,divisions)[al[4]]==0)
 func rank(_ p:Int,_ score:Double,_ status:String="active",_ pos:String="CF")->PitchRank{PitchRank(player:p,team:1,position:pos,score:score,confidence:1,pending:false,status:status)}
 let squad=[rank(1,90),rank(1,80,"active","DH"),rank(2,80),rank(3,70),rank(4,60),rank(9,99,"active","SP")]
 precondition(starPower(1,squad,nil)==80);precondition(starPower(1,[rank(1,90,"injured")]+squad.dropFirst(2),nil)==70)
 precondition(starPower(1,squad,[2:"CF",3:"LF",4:"RF"])==70 && starPower(1,Array(squad.prefix(3)),nil)==nil && starPower(2,squad,nil)==nil)
 print("PASS playoff stakes by distance from the line, early season and elimination; star availability fixtures")
}
fixtures();seriesFixtures();stakesFixtures();lineupFixtures();if CommandLine.arguments.contains("--live"){do{try await run()}catch{print("WATCH FAILED: \(error)");exit(1)}}
