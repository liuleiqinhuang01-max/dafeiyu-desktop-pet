import Foundation

/// Opt-in local inspection of the actual view draw calls. No system audio,
/// raw output, window contents or screen capture. Runs on the main thread only.
final class SoloAudit {
    private let contacts:[Int]
    private let rightAt:[Int:[Int:Int]], leftAt:[Int:[Int:Int]]
    private let name:String, instrument:String
    private var draws=0, next=0, movement:Int?, last=0, maxGap=0, visible=0
    private var peak=0.0
    private var pressedCount=0,expectedCount=0
    private var delays=[Int]()
    private let initial:Hands
    private let started=ProcessInfo.processInfo.systemUptime
    init(_ song:String,plan:ScoreMotion,instrument:String) {
        contacts=Set(plan.timeline.strikes.map(\.contact)).sorted()
        rightAt=Dictionary(uniqueKeysWithValues:plan.right.map{($0.contact,$0.presses)})
        leftAt=Dictionary(uniqueKeysWithValues:plan.left.map{($0.contact,$0.presses)})
        expectedCount=plan.timeline.strikes.count
        name=song;self.instrument=instrument
        initial=plan.at(0).hands
    }
    func observe(_ sample:Int,stage:Stage,peak:Double) {
        guard let hands=stage.scorePose else{return}
        draws+=1; self.peak=max(self.peak,peak)
        maxGap=max(maxGap,sample-last);last=sample
        if movement==nil && (abs(initial.right.lift-hands.right.lift)>1 || abs(initial.left.lift-hands.left.lift)>1) {movement=sample}
        while next<contacts.count && contacts[next]<=sample {
            delays.append(sample-contacts[next])
            // A held chord from the previous group is not a new attack.
            let time=contacts[next]
            func seen(_ expected:[Int:Int]?,_ actual:[Int:Int])->Int {
                expected?.filter{actual[$0.key]==$0.value && stage.scoreKeys.contains($0.value)}.count ?? 0
            }
            let observed=seen(rightAt[time],stage.rightPresses)+seen(leftAt[time],stage.leftPresses)
            pressedCount+=observed
            if observed>0 {visible+=1}
            next+=1
        }
    }
    func finish(completed:Bool) {
        let sorted=delays.sorted()
        let report:[String:Any]=[
            "song":name,"instrument":instrument,"completed":completed,"draws":draws,
            "elapsed":ProcessInfo.processInfo.systemUptime-started,"meterPeak":peak,
            "firstMovementSample":movement ?? -1,"firstContactSample":contacts.first ?? -1,
            "expectedGroups":contacts.count,"observedGroups":visible,
            "scoreNotes":expectedCount,"pressedFingersOnGroupDraws":pressedCount,
            "plannedFingers":(Array(rightAt.values)+Array(leftAt.values)).reduce(0){$0+$1.count},
            "pianoScale":Keys.scale,"handScale":FingerRig.scale,"indexLength":FingerRig.lengths[1].reduce(0,+),
            "maxDrawGapMs":Double(maxGap)/44.1,
            "firstDrawAfterContactP95Ms":sorted.isEmpty ? -1:Double(sorted[(sorted.count-1)*95/100])/44.1,
            "drawDelaysInSamples":delays]
        guard let data=try? JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]) else{return}
        let url=Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("solo-\(name)-\(UUID().uuidString).json")
        try? data.write(to:url,options:.withoutOverwriting)
    }
}
