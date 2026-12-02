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
selfTest()
let args=Array(CommandLine.arguments.dropFirst()); if args.contains("--self-test") { exit(0) }
let names=["José Caballero","Luis Arráez"]
var calendar=Calendar(identifier:.gregorian); calendar.timeZone=TimeZone(identifier:"America/New_York")!; let f=DateFormatter(); f.calendar=calendar; f.timeZone=calendar.timeZone; f.locale=Locale(identifier:"en_US_POSIX"); f.dateFormat="yyyy-MM-dd"
var ids:[String:Int]=[:]; var moves:[Move]=[]
do { moves=try JSONDecoder().decode(Moves.self,from:await api("transactions",[.init(name:"sportId",value:"1"),.init(name:"startDate",value:f.string(from:calendar.date(byAdding:.day,value:-30,to:Date())!)),.init(name:"endDate",value:f.string(from:Date()))])).transactions; print("MLB baseline: \(moves.count) records") } catch { print("FAIL MLB baseline: \(error)") }
for name in names { do { let p=try JSONDecoder().decode(People.self,from:await api("people/search",[.init(name:"names",value:name)])).people.filter{norm($0.fullName ?? "")==norm(name)}; let unique=Set(p.map(\.id)); if unique.count==1,let id=unique.first { ids[name]=id; print("IDENTITY \(name): \(id)"); for m in moves.filter({$0.person?.id==id}) { print("MLB \(m.date ?? "?") | \(m.typeDesc ?? "?") | \(m.description ?? "?")") }; if !moves.contains(where:{$0.person?.id==id}) { print("No matching MLB transaction in window") } } else { print("REVIEW identity \(name): \(unique.count) exact IDs") } } catch { print("FAIL identity \(name): \(error)") } }
// Explicit opt-in diagnostic only, not a production feed.
let sources = [
 ("ESPN", "https://www.espn.com/mlb/transactions"),
 ("Spotrac", "https://www.spotrac.com/mlb/transactions"),
 ("MLB transactions", "https://www.mlb.com/transactions"),
 ("Yankees releases", "https://www.mlb.com/yankees/news/topic/yankees-press-releases"),
 ("Mariners releases", "https://www.mlb.com/mariners/news/topic/mariners-press-releases")
]
if args.contains("--live") {
 for (label,address) in sources {
  do {
   let data = try await get(URL(string:address)!)
   let html = String(decoding:data,as:UTF8.self)
   let r = rows(html)
   print("\nREVIEW \(label): \(data.count) bytes; \(r.count) candidate rows (not verified moves)")
   for row in r.prefix(5) { print("\(row.date) | \(row.teams.isEmpty ? "team unknown" : row.teams) | \(classification(row.text)) | \(row.text)") }
   for name in names {
    let found = r.filter { norm($0.text).contains(norm(name)) }
    print("TARGET \(name): \(found.count) candidate rows; MLB ID \(ids[name].map(String.init) ?? "unresolved")")
    for row in found.prefix(10) { print("\(row.date) | \(row.teams) | \(classification(row.text)) | \(row.text)") }
    let links = matches("(?is)<a\\b[^>]*href=[\"']([^\"']+)[\"'][^>]*>(.*?)</a>",html).filter { norm(plain($0[2])).contains(norm(name)) }
    for l in links.prefix(5) { print("ARTICLE CANDIDATE: \(plain(l[2])) | \(l[1])") }
   }
   if r.isEmpty { print("No supported table schema; not evidence of no transactions.") }
  } catch { print("FAIL \(label): \(error)") }
 }
} else { print("Use --live only if permitted by source terms. No external requests made.") }
print("Diagnostic only. No roster changes. No external source validated for production.")
