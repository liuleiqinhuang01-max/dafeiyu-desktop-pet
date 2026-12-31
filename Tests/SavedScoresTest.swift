import Foundation
@main struct SavedScoreTests {
 static func main() throws {
  let folder=FileManager.default.temporaryDirectory.appendingPathComponent("dafeiyu-test-"+UUID().uuidString)
  defer {try? FileManager.default.removeItem(at:folder)}
  let a=SavedScores(folder:folder)
  var ids=[String]()
  for i in 0..<6 {
   let raw:PetJSON=["version":3,"title":"测试曲", "source_sha256":String(repeating:"a",count:64),"bpm":120,"ppq":24,"length_ticks":24,"notes":[["at":0,"ticks":24,"midi":60+i]]]
   let e=try a.save(raw);ids.append(e.id);let again=try a.save(raw);precondition(again.id==e.id)
  }
  precondition(a.entries.count==6 && Set(ids).count==6)
  let b=SavedScores(folder:folder);precondition(b.entries.count==6)
  try b.delete(ids[0]);precondition(SavedScores(folder:folder).entries.count==5)
  do {_=try b.save(["version":999]);fatalError("invalid accepted")} catch {}
  print("PASS: six scores, dedupe, same title, restart, targeted deletion, invalid rejection")
 }
}
