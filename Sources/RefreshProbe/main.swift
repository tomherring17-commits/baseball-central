import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif
struct State: Codable { var roster: Date?; var external: Date?; var stats: Date?; var statsMode: String? }
func due(_ last: Date?, _ seconds: Double, now: Date = Date()) -> Bool { guard let last else {return true}; let age=now.timeIntervalSince(last); return age < 0 || age >= seconds }
func run(_ name: String, _ args: [String], in dir: URL) throws {
 let p=Process(); p.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent().appendingPathComponent(name); p.arguments=args; p.currentDirectoryURL=dir; try p.run(); p.waitUntilExit(); if p.terminationStatus != 0 {throw NSError(domain:name,code:Int(p.terminationStatus))}
}
let fm=FileManager.default
func publish(_ stage:URL,_ root:URL,_ files:[String]) throws {
 // Publish a complete generation by atomically replacing a pointer; readers must follow it.
 let generations=root.appendingPathComponent("generations");try fm.createDirectory(at:generations,withIntermediateDirectories:true)
 let id=UUID().uuidString;let target=generations.appendingPathComponent(id);try fm.createDirectory(at:target,withIntermediateDirectories:false)
 do {for file in files {try fm.copyItem(at:stage.appendingPathComponent(file),to:target.appendingPathComponent(file))};try Data(id.utf8).write(to:root.appendingPathComponent("current"),options:.atomic)}catch{try? fm.removeItem(at:target);throw error}
}
func current(_ root:URL)->URL? {guard let id=try? String(contentsOf:root.appendingPathComponent("current"),encoding:.utf8),UUID(uuidString:id) != nil else{return nil};return root.appendingPathComponent("generations").appendingPathComponent(id)}
let files=["roster-snapshot.json","availability-snapshot.json","statistics-snapshot.json","statistics-partial.json","transaction-ledger.json","refresh-state.json","historical-statistics-cache.json"]
let now=Date();precondition(due(nil,300,now:now) && !due(now,300,now:now) && due(now.addingTimeInterval(-301),300,now:now))
let test=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString);try fm.createDirectory(at:test,withIntermediateDirectories:true);defer{try? fm.removeItem(at:test)}
let fixture=test.appendingPathComponent("fixture");try fm.createDirectory(at:fixture,withIntermediateDirectories:true);try Data("good".utf8).write(to:fixture.appendingPathComponent("a"));try publish(fixture,test,["a"]);let old=current(test);do{try publish(fixture,test,["missing"]);fatalError("Expected failure")}catch{};precondition(current(test)==old)
print("PASS refresh scheduling and failed generation preservation fixtures")
let args=CommandLine.arguments
let root=URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("refresh-cache")
if args.contains("--status") {if let c=current(root),let d=try? Data(contentsOf:c.appendingPathComponent("refresh-state.json")),let s=try? JSONDecoder().decode(State.self,from:d){print("CURRENT \(c.path)");print("Roster: \(String(describing:s.roster)) stale=\(due(s.roster,300))");print("External attempt: \(String(describing:s.external))");print("Stats: \(String(describing:s.stats)) stale=\(due(s.stats,3600))")}else{print("No published cache")};exit(0)}
 guard args.contains("--live") else{print("Run swift build, then swift run RefreshProbe --live; optional --external --savant --watch");exit(0)}
try fm.createDirectory(at:root,withIntermediateDirectories:true)
let fd=open(root.appendingPathComponent("lock").path,O_CREAT|O_RDWR,0o600);guard fd>=0 else{fatalError("Cannot open lock")};guard flock(fd,LOCK_EX|LOCK_NB)==0 else{print("Refresh already running");close(fd);exit(1)};defer{close(fd)}
func refresh() throws {
 let stage=root.appendingPathComponent(UUID().uuidString);try fm.createDirectory(at:stage,withIntermediateDirectories:true);defer{try? fm.removeItem(at:stage)}
 if let old=current(root){for f in files where fm.fileExists(atPath:old.appendingPathComponent(f).path){try fm.copyItem(at:old.appendingPathComponent(f),to:stage.appendingPathComponent(f))}}
 let stateURL=stage.appendingPathComponent("refresh-state.json");var state=(try? JSONDecoder().decode(State.self,from:Data(contentsOf:stateURL))) ?? State()
 let external=args.contains("--external"),savant=args.contains("--savant"),mode=savant ? "savant":"mlb"
 let forceRecovery=ProcessInfo.processInfo.environment["BC_LABOUR_MODE"] == "recovery"
 if forceRecovery {print("RECOVERY REFRESH: bypass roster, transaction and active statistics schedules")}
 let extDue=external && (forceRecovery || due(state.external,900));let rosterDue=forceRecovery || extDue || due(state.roster,300);let statsDue=forceRecovery || due(state.stats,savant ? 86400:3600) || state.statsMode != mode
 if !rosterDue && !statsDue {print("Cache fresh; no requests");return}
 if extDue {try run("LiveVerificationProbe",["--live","--team-releases"],in:stage);state.external=Date()}
 if rosterDue {try run("RosterProbe",["--live"],in:stage);state.roster=Date()}
 // Statistics profiles are tied to the roster generation. Rebuild when roster changes, using existing probe.
 if statsDue || rosterDue {
 for f in ["statistics-snapshot.json","statistics-partial.json"] {try? fm.removeItem(at:stage.appendingPathComponent(f))}
 try run("StatsIntegrationProbe",["--live"]+(savant ? ["--savant"]:[])+(forceRecovery || state.stats == nil ? ["--retry-degraded"]:[]),in:stage)
 let full=fm.fileExists(atPath:stage.appendingPathComponent("statistics-snapshot.json").path)
 let partial=stage.appendingPathComponent("statistics-partial.json")
 if !full {guard !savant,let data=try? Data(contentsOf:partial),let obj=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let warnings=obj["warnings"] as? [String],warnings==["Savant not requested"] else{throw NSError(domain:"Incomplete statistics; previous generation retained",code:1)}}
 let output=stage.appendingPathComponent(full ? "statistics-snapshot.json":"statistics-partial.json")
 let obj=try JSONSerialization.jsonObject(with:Data(contentsOf:output)) as? [String:Any]
 let statuses=obj?["sourceStatus"] as? [String:[String:Any]] ?? [:]
 guard !statuses.isEmpty else{throw NSError(domain:"Missing statistics provenance",code:1)}
 if statuses.values.contains(where:{$0["mode"] as? String == "fallback"}) {state.stats=nil;print("STATISTICS DEGRADED: retry on next refresh")}else{state.stats=Date()};state.statsMode=mode
 }
 try JSONEncoder().encode(state).write(to:stateURL,options:.atomic)
 try publish(stage,root,files.filter{fm.fileExists(atPath:stage.appendingPathComponent($0).path)})
 print("PUBLISHED \(current(root)!.path)")
}
repeat {do{try refresh()}catch{print("FAIL refresh: \(error); previous generation retained");if !args.contains("--watch"){exit(1)}};if args.contains("--watch"){Thread.sleep(forTimeInterval:60)}}while args.contains("--watch")
