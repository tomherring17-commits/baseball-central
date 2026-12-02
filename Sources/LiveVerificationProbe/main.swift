import NetworkRetry
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Club: Decodable { let id: Int; let name: String }
struct Person: Decodable { let id: Int; let fullName: String? }
struct Move: Decodable { let id: Int; let person: Person?; let fromTeam: Club?; let toTeam: Club?; let date: String?; let typeDesc: String?; let description: String? }
struct Moves: Decodable { let transactions: [Move] }
struct People: Decodable { let people: [Person] }
func matches(_ pattern: String, _ s: String) -> [[String]] {
 guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
 return re.matches(in:s,range:NSRange(s.startIndex...,in:s)).map { m in (0..<m.numberOfRanges).map { i in Range(m.range(at:i),in:s).map { String(s[$0]) } ?? "" } }
}
func plain(_ s: String) -> String {
 var v = s.replacingOccurrences(of:"(?is)<[^>]+>",with:" ",options:.regularExpression)
 for (a,b) in [("&amp;","&"),("&nbsp;"," "),("&#x27;","'"),("&#39;","'"),("&quot;","\""),("&rsquo;","’")] { v = v.replacingOccurrences(of:a,with:b) }
 for m in matches("&#(x[0-9a-fA-F]+|[0-9]+);",v) { let n = m[1].hasPrefix("x") ? UInt32(m[1].dropFirst(),radix:16) : UInt32(m[1]); if let n, let u = UnicodeScalar(n) { v = v.replacingOccurrences(of:m[0],with:String(u)) } }
 return v.replacingOccurrences(of:"\\s+",with:" ",options:.regularExpression).trimmingCharacters(in:.whitespacesAndNewlines)
}
func norm(_ s:String)->String { s.folding(options:[.diacriticInsensitive,.caseInsensitive],locale:Locale(identifier:"en_US_POSIX")).replacingOccurrences(of:"[^a-z0-9]+",with:" ",options:.regularExpression).trimmingCharacters(in:.whitespaces) }
func get(_ url:URL) async throws -> Data { var r=URLRequest(url:url); r.timeoutInterval=25; let (d,res)=try await NetworkRetry.data(for:r); guard let h=res as? HTTPURLResponse,h.statusCode==200 else { throw URLError(.badServerResponse) }; return d }
func api(_ path:String,_ items:[URLQueryItem]) async throws -> Data { var c=URLComponents(string:"https://statsapi.mlb.com/api/v1/"+path)!; c.queryItems=items; return try await get(c.url!) }
func classification(_ s:String)->String {
 let n=norm(s)
 if ["pending","physical","reportedly","rumor","rumour","expected to","agreed to terms","agreement","in talks"].contains(where:{n.contains($0)}) { return "PENDING/UNCLEAR" }
 if n.contains("minor league") { return "MINOR LEAGUE" }
 if ["traded","acquired","signed","released","claimed","outrighted","designated","elected free agency","non tendered","selected the contract"].contains(where:{n.contains($0)}) { return "COMPLETION CANDIDATE" }
 return "UNCLASSIFIED"
}
struct Row { let date:String; let text:String; let teams:String }
func rows(_ html:String)->[Row] {
 // Preserve nearby date headings and table row boundaries. Never infer team from row order.
 let tokens=matches("(?is)<(?:h[1-6]|div|span)\\b[^>]*>\\s*((?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday),?\\s+[A-Za-z]+\\s+\\d{1,2}(?:,?\\s+\\d{4})?)\\s*</(?:h[1-6]|div|span)>|<tr\\b[^>]*>(.*?)</tr>",html)
 var date="unknown"; var result:[Row]=[]
 for t in tokens { if !t[1].isEmpty { date=plain(t[1]); continue }; let body=t[2]; let cells=matches("(?is)<t[dh]\\b[^>]*>(.*?)</t[dh]>",body).map{plain($0[1])}; let text=cells.joined(separator:" | "); if classification(text)=="UNCLASSIFIED" { continue }; let hints=matches("(?is)<img\\b[^>]*\\balt=[\"']([^\"']+)[\"']",body).map{plain($0[1])}; result.append(Row(date:date,text:text,teams:hints.joined(separator:", "))) }
 return result
}
func selfTest() {
 let sample="<div>Monday, November 30</div><tr><td><img alt='New York Yankees'></td><td>Signed Luis Arráez.</td></tr><tr><td>Agreed to terms with a player pending physical.</td></tr>"
 let r=rows(sample); precondition(r.count==2 && r[0].date=="Monday, November 30" && r[0].teams=="New York Yankees"); precondition(classification(r[1].text)=="PENDING/UNCLEAR"); precondition(norm("Arráez")==norm("Arraez")); precondition(classification("Signed to a minor league contract")=="MINOR LEAGUE"); print("PASS synthetic parser checks (not live validation)")
}

enum Status: String, Codable { case pending, confirmed, cancelled }
enum Authority: String, Codable { case reporting, official }
enum Level: String, Codable { case major, minor, unknown }
struct Evidence: Codable, Equatable {
    let player: Int
    let from: Int?
    let to: Int
    let dealDate: String
    let observed: String
    let status: Status
    let authority: Authority
    let level: Level
    let source: String
}
struct Ledger: Codable {
    private(set) var history: [Evidence] = []
    mutating func ingest(_ e: Evidence) -> Bool {
        guard e.player > 0, e.to > 0, e.from != e.to, e.level == .major,
              !e.source.isEmpty, e.status == .pending || e.authority == .official else { return false }
        if !history.contains(e) { history.append(e) }
        return true
    }
    func current(player: Int, destination: Int, dealDate: String) -> Evidence? {
        history.filter { $0.player == player && $0.to == destination && $0.dealDate == dealDate }
            .sorted { a,b in
                if a.authority != b.authority { return a.authority == .reporting }
                if a.observed != b.observed { return a.observed < b.observed }
                let rank: [Status:Int] = [.pending:0,.confirmed:1,.cancelled:2]
                return rank[a.status]! < rank[b.status]!
            }.last
    }
    func projectedTeam(player: Int, baseline: Int?, destination: Int, dealDate: String) -> Int? {
        guard let e = current(player: player, destination: destination, dealDate: dealDate), e.status != .cancelled else { return baseline }
        return e.to
    }
}
struct Clubs: Decodable { let teams:[Club] }
func dateKey(_ heading:String, now:Date)->String? {
 let f=DateFormatter(); f.locale=Locale(identifier:"en_US_POSIX"); f.timeZone=TimeZone(identifier:"America/New_York"); f.dateFormat="yyyy-MM-dd"
 let year=String(f.string(from:now).prefix(4)); let p=DateFormatter(); p.locale=f.locale; p.timeZone=f.timeZone; p.dateFormat="EEEE, MMMM d yyyy"
 guard var d=p.date(from:heading+" "+year) else {return nil}; if d>now.addingTimeInterval(86400) {d=Calendar.current.date(byAdding:.year,value:-1,to:d)!}; guard now.timeIntervalSince(d)<31*86400 else{return nil}; return f.string(from:d)
}
func pendingNames(_ text:String)->[String] {
 text.components(separatedBy:". ").compactMap { clause in
 let n=norm(clause); guard !["minor league","rumor","rumour","expected","in talks","could","not agreed","failed"].contains(where:{n.contains($0)}) else{return nil}
 return matches("(?i)^\\s*(?:\\|\\s*)*Agreed to terms with (?:[A-Z0-9]{1,3} )?([\\p{L}’' .-]+?)(?: on | pending |\\.$|$)",clause).first?[1].trimmingCharacters(in:.whitespaces)
 }
}
func promote(_ l:inout Ledger,_ moves:[Move]) {
 for e in l.history where e.status == .pending {
 for m in moves where m.person?.id == e.player && m.toTeam?.id == e.to {
 guard let day=m.date, day>=e.dealDate, let type=m.typeDesc, ["Signed as Free Agent","Trade"].contains(type), let desc=m.description, !norm(desc).contains("minor league"), !norm(desc).contains("pending") else{continue}
 _=l.ingest(Evidence(player:e.player,from:m.fromTeam?.id,to:e.to,dealDate:e.dealDate,observed:day,status:.confirmed,authority:.official,level:.major,source:"MLB transaction \(m.id)"))
 }
 }
}
func articleLinks(_ html:String, base:URL, prefix:String)->[URL] {
 var seen=Set<URL>(); return matches("(?is)<a\\b[^>]*href=[\"']([^\"']+)[\"'][^>]*>(.*?)</a>",html).compactMap { m in
 guard let u=URL(string:m[1],relativeTo:base)?.absoluteURL, u.scheme == "https", u.host == base.host, u.path.hasPrefix(prefix), seen.insert(u).inserted else{return nil}; return u
 }
}
func paragraphs(_ html:String)->[String] { matches("(?is)<p\\b[^>]*>(.*?)</p>",html).map{plain($0[1])} }
func majorAgreement(_ paragraph:String, name:String, team:String)->Bool {
 let n=norm(paragraph); guard n.contains(norm(name)), n.contains(norm(team)), !["minor league","rumor","rumour","could sign","in talks","not agreed","deal fell through"].contains(where:{n.contains($0)}) else{return false}
 return (n.contains("agreed to") || n.contains("agreement")) && (n.contains("major league contract") || (!matches("(?i)\\b(?:one|two|three|four|five|six|seven|eight|nine|ten|[0-9]+)[ -]year\\b",paragraph).isEmpty && !matches("(?i)\\$[0-9,.]+\\s*million",paragraph).isEmpty))
}
// Conservative official trade parser: require dated article body, explicit direction and exchange.
struct TradePart { let name:String; let from:Club; let to:Club; let level:Level }
func officialTrade(_ body:String, club:Club, clubs:[Club])->[TradePart] {
 let roles="(?:(?:right-handed|left-handed|minor league|minor-league|infielder|outfielder|pitcher|reliever|catcher|utilityman|INF|RHP|LHP|OF|SS|1B|2B|3B|C)\\s+)*"
 let name="([\\p{L}’'.-]+(?:\\s+[\\p{L}’'.-]+){1,4}?)"
 for other in clubs where other.id != club.id {
 let aliases=[other.name,other.name.components(separatedBy:" ").last!]
 for alias in aliases {
 let escaped=NSRegularExpression.escapedPattern(for:alias)
 let pattern="(?i)\\b(?:acquired|have acquired|acquire)\\s+"+roles+name+"\\s+from (?:the )?"+escaped+"\\s+in exchange for\\s+([^.!]+)"
 guard let m=matches(pattern,body).first else{continue}
 let incoming=TradePart(name:m[1],from:other,to:club,level:.unknown)
 let outgoing=m[2].components(separatedBy:" and ").flatMap{$0.components(separatedBy:", ")}.compactMap { part -> TradePart? in
 let t=part.trimmingCharacters(in:.whitespaces); guard let a=matches("(?i)^"+roles+name+"$",t).first else{return nil}
 return TradePart(name:a[1],from:club,to:other,level:norm(t).contains("minor league") ? .minor : .unknown)
 }
 guard !outgoing.isEmpty else{continue}; return [incoming]+outgoing
 }
 };return []
}
func publishedDay(_ html:String)->String? {
 for m in matches("(?i)\"datePublished\"\\s*:\\s*\"(\\d{4}-\\d{2}-\\d{2})",html) {return m[1]};return nil
}
func effective(_ ledger:Ledger)->[Evidence] {
 let groups=Dictionary(grouping:ledger.history,by:{$0.player})
 return groups.values.compactMap { history in
 let sorted=history.sorted { a,b in
 if a.dealDate != b.dealDate {return a.dealDate < b.dealDate}
 if a.authority != b.authority {return a.authority == .reporting}
 if a.observed != b.observed {return a.observed < b.observed}
 return a.status == .pending && b.status != .pending
 };return sorted.last
 }.sorted{$0.player<$1.player}
}
let fixtureClubs=[Club(id:1,name:"Example Mariners"),Club(id:2,name:"Example Yankees")]
let tradeFixture=officialTrade("We have acquired infielder Sample Player from the Example Yankees in exchange for right-handed pitcher Other Player and minor league pitcher Young Player.",club:fixtureClubs[0],clubs:fixtureClubs)
precondition(tradeFixture.count==3 && tradeFixture[0].from.id==2 && tradeFixture[1].to.id==2 && tradeFixture[2].level == .minor)
print("PASS official trade direction and minor league classification")
let args=Array(CommandLine.arguments.dropFirst())
precondition(majorAgreement("The New York Yankees agreed to a three-year, $45 million contract with Example Player pending a physical.",name:"Example Player",team:"New York Yankees"))
precondition(!majorAgreement("The New York Yankees agreed to a minor league contract with Example Player.",name:"Example Player",team:"New York Yankees"))
print("PASS article agreement and minor league filters")
let fixture="| Agreed to terms with 2B Luis Arraez. Agreed to terms with OF Example Player on a minor league contract."
precondition(pendingNames(fixture)==["Luis Arraez"])
var sample=Ledger(); let e=Evidence(player:1,from:nil,to:20,dealDate:"2026-11-29",observed:"2026-11-29",status:.pending,authority:.reporting,level:.major,source:"fixture")
_=sample.ingest(e); promote(&sample,[Move(id:1,person:Person(id:1,fullName:"Example"),fromTeam:nil,toTeam:Club(id:20,name:"Example"),date:"2026-11-30",typeDesc:"Signed as Free Agent",description:"Signed Example to a major league contract")]); precondition(sample.current(player:1,destination:20,dealDate:e.dealDate)?.status == .confirmed)
let restored=try JSONDecoder().decode(Ledger.self,from:JSONEncoder().encode(sample)); precondition(restored.history==sample.history)
print("PASS clause filtering, cross-date MLB promotion and serialization")
if !args.contains("--live") { print("Use --live only where automated access is permitted. No network requests made."); exit(0) }
let cache=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("transaction-ledger.json")
var ledger=Ledger(); if FileManager.default.fileExists(atPath:cache.path) {ledger=try JSONDecoder().decode(Ledger.self,from:Data(contentsOf:cache))}
let f=DateFormatter(); f.locale=Locale(identifier:"en_US_POSIX"); f.timeZone=TimeZone(identifier:"America/New_York"); f.dateFormat="yyyy-MM-dd"; let now=Date(); let today=f.string(from:now)
let moves=try JSONDecoder().decode(Moves.self,from:await api("transactions",[.init(name:"sportId",value:"1"),.init(name:"startDate",value:f.string(from:now.addingTimeInterval(-30*86400))),.init(name:"endDate",value:today)])).transactions
let clubs=try JSONDecoder().decode(Clubs.self,from:await api("teams",[.init(name:"sportId",value:"1")])).teams
promote(&ledger,moves)
try JSONEncoder().encode(ledger).write(to:cache,options:.atomic)
let address="https://www.espn.com/mlb/transactions"
do {
 let html=String(decoding:try await get(URL(string:address)!),as:UTF8.self)
 let links=articleLinks(html,base:URL(string:address)!,prefix:"/mlb/story/")
 var articles:[(URL,[String])]=[]
 for link in links.prefix(12) { do { let body=String(decoding:try await get(link),as:UTF8.self); articles.append((link,paragraphs(body))) } catch { print("REVIEW article fetch \(link): \(error)") } }
 print("Retrieved \(articles.count) ESPN articles for supporting evidence")
 for row in rows(html) {
 guard let day=dateKey(row.date,now:now), let club=clubs.first(where:{norm($0.name)==norm(row.teams)}) else{continue}
 for name in pendingNames(row.text) {
 do {let people=try JSONDecoder().decode(People.self,from:await api("people/search",[.init(name:"names",value:name)])).people.filter{norm($0.fullName ?? "")==norm(name)}; let ids=Set(people.map(\.id)); guard ids.count==1,let id=ids.first else{print("REVIEW ambiguous \(name)");continue}
 let supporting=articles.first { article in article.1.contains { majorAgreement($0,name:name,team:club.name) } }
 let explicit=row.text.components(separatedBy:". ").contains{norm($0).contains(norm(name)) && norm($0).contains("major league contract") && !norm($0).contains("minor league")}
 guard explicit || supporting != nil else {print("REVIEW pending candidate \(name) [\(id)] -> \(club.name) | \(day) | contract level unverified");continue}
 let existing=ledger.history.filter{$0.player==id && $0.to==club.id && $0.status == .pending}.map(\.dealDate).sorted().last
 _=ledger.ingest(Evidence(player:id,from:nil,to:club.id,dealDate:existing ?? day,observed:day,status:.pending,authority:.reporting,level:.major,source:supporting?.0.absoluteString ?? address))
 }catch{print("REVIEW identity \(name): \(error)")}
 }
 }
}catch{print("External retrieval failed: \(error)")}
// Official article discovery for every MLB club; do not infer completed moves from headlines alone.
if args.contains("--team-releases") {
 let slugs=[108:"angels",109:"dbacks",110:"orioles",111:"redsox",112:"cubs",113:"reds",114:"guardians",115:"rockies",116:"tigers",117:"astros",118:"royals",119:"dodgers",120:"nationals",121:"mets",133:"athletics",134:"pirates",135:"padres",136:"mariners",137:"giants",138:"cardinals",139:"rays",140:"rangers",141:"bluejays",142:"twins",143:"phillies",144:"braves",145:"whitesox",146:"marlins",147:"yankees",158:"brewers"]
 for club in clubs { guard let slug=slugs[club.id],let url=URL(string:"https://www.mlb.com/\(slug)/news/topic/\(slug)-press-releases") else{continue}
 do { let html=String(decoding:try await get(url),as:UTF8.self); let links=articleLinks(html,base:url,prefix:"/news/"); print("TEAM \(club.name): \(links.count) article links")
 for link in links.filter({ link in ["acquire","trade","sign","release"].contains(where:{ word in link.path.contains(word) }) }).prefix(3) { do {
 let body=String(decoding:try await get(link),as:UTF8.self)
 guard let day=publishedDay(body),day<=today,day>=f.string(from:now.addingTimeInterval(-30*86400)) else {print("REVIEW missing or stale publication date \(link)");continue}
 let parts=paragraphs(body).flatMap{officialTrade($0,club:club,clubs:clubs)}
 if parts.isEmpty {print("REVIEW unsupported official article \(link)")}
 for part in parts {
 let people=try JSONDecoder().decode(People.self,from:await api("people/search",[.init(name:"names",value:part.name)])).people.filter{norm($0.fullName ?? "")==norm(part.name)}
 let ids=Set(people.map(\.id));guard ids.count==1,let id=ids.first else{print("REVIEW ambiguous trade identity \(part.name)");continue}
 if part.level == .minor {print("ORGANISATIONAL trade \(part.name) -> \(part.to.name)");continue}
 // Require evidence of MLB roster membership before treating an unspecified contract as major.
 struct Roster:Decodable {struct Entry:Decodable {let person:Person};let roster:[Entry]}
 let roster=try JSONDecoder().decode(Roster.self,from:await api("teams/\(part.from.id)/roster",[.init(name:"rosterType",value:"40Man")]))
 guard roster.roster.contains(where:{$0.person.id==id}) else{print("REVIEW confirmed organisational move; MLB eligibility unknown \(part.name)");continue}
 let prior=ledger.history.filter{$0.player==id && $0.to==part.to.id && $0.status == .pending && $0.dealDate<=day}.map(\.dealDate).max()
 _=ledger.ingest(Evidence(player:id,from:part.from.id,to:part.to.id,dealDate:prior ?? day,observed:day,status:.confirmed,authority:.official,level:.major,source:link.absoluteString))
 print("CONFIRMED TRADE \(part.name) | \(part.from.name) -> \(part.to.name)")
 }
 }catch{print("REVIEW official article \(link): \(error)")} }
 } catch {print("REVIEW team source \(club.name): \(error)")}
 }
}
promote(&ledger,moves)
try JSONEncoder().encode(ledger).write(to:cache,options:.atomic)
for e in ledger.history {print("LEDGER \(e.player) -> \(e.to) | \(e.status.rawValue) | \(e.source)")}
for e in effective(ledger) {print("EFFECTIVE \(e.player) | \(e.from.map(String.init) ?? "unknown") -> \(e.to) | \(e.status.rawValue)")}
print("Saved \(ledger.history.count) evidence records. Official trade parser is limited to supported wording; live cancellation and roster application remain unimplemented.")
