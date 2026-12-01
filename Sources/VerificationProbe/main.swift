import Foundation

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
func test() throws {
    var l = Ledger()
    func event(_ status: Status, _ authority: Authority, _ day: String, level: Level = .major) -> Evidence {
        Evidence(player: 1, from: 10, to: 20, dealDate: "2026-11-29", observed: day, status: status, authority: authority, level: level, source: "synthetic fixture")
    }
    let p = event(.pending,.reporting,"2026-11-29")
    precondition(l.ingest(p)); precondition(l.ingest(p)); precondition(l.history.count == 1)
    precondition(l.projectedTeam(player:1,baseline:10,destination:20,dealDate:p.dealDate)==20)
    print("PASS pending projection and deduplication")
    precondition(!l.ingest(event(.confirmed,.reporting,"2026-11-30")))
    precondition(l.ingest(event(.confirmed,.official,"2026-11-30")))
    precondition(l.ingest(event(.pending,.reporting,"2026-12-01")))
    precondition(l.current(player:1,destination:20,dealDate:p.dealDate)?.status == .confirmed)
    print("PASS official promotion and stale pending protection")
    precondition(l.ingest(event(.cancelled,.official,"2026-12-02")))
    precondition(l.projectedTeam(player:1,baseline:10,destination:20,dealDate:p.dealDate)==10)
    print("PASS cancellation restores baseline")
    precondition(!l.ingest(event(.pending,.reporting,"2026-12-03",level:.minor)))
    print("PASS minor league exclusion")
    let data = try JSONEncoder().encode(l)
    let restored = try JSONDecoder().decode(Ledger.self,from:data)
    precondition(restored.history == l.history)
    print("PASS history serialization")
}
try test()
print("Synthetic lifecycle only. No live evidence is automatically accepted; no roster changes performed.")
