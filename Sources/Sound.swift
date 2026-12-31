import AVFAudio
import AudioToolbox
import Accelerate
import os

/// Prefer the local Logic Yamaha by default and show the actual instrument to the user.
final class PianoMonitor {
    private let voice=Humming()
    private let engine=AVAudioEngine()
    private let grand:Grand?
    private var instrument:AVAudioUnitSampler?
    var title:String {grand?.name ?? "系统钢琴"}
    private let output=OSAllocatedUnfairLock(initialState:Float(0))
    var peak:Double {Double(output.withLock{$0})}
    var running:Bool {engine.isRunning}
    private var current:Int?
    private var touch = PianoTouch()
    func setTouch(_ value: PianoTouch) {
        touch = value
        grand?.setTouch(value)
    }
    private var ready=false
    private var scoreTicket:Int?
    private var latency=0.0
    var scoreFrame:Int? {
        guard let scoreTicket else{return nil}
        return grand?.presentedFrame(scoreTicket,latency:latency)
    }
    init(useLibrary:Bool=true,preferInstalled:Bool=true){
        grand=useLibrary ? Grand(preferInstalled:preferInstalled):nil
        if let grand {grand.attach(to:engine)}
        else {
            let fallback=AVAudioUnitSampler()
            instrument=fallback
            engine.attach(fallback)
            engine.connect(fallback,to:engine.mainMixerNode,format:nil)
        }
        voice.attach(to:engine)
    }
    func prepare() throws {
        if !ready {
            if let instrument {
                let url=URL(fileURLWithPath:"/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
                try instrument.loadSoundBankInstrument(at:url,program:0,bankMSB:UInt8(kAUSampler_DefaultMelodicBankMSB),bankLSB:UInt8(kAUSampler_DefaultBankLSB))
                instrument.overallGain=7
            }
            engine.mainMixerNode.outputVolume=0.92
            if !engine.isInManualRenderingMode {
                let meter=output
                engine.mainMixerNode.installTap(onBus:0,bufferSize:1024,format:nil){ buffer,_ in
                    guard let p=buffer.floatChannelData?.pointee,buffer.frameLength>0 else{return}
                    var v:Float=0
                    vDSP_maxmgv(p,1,&v,vDSP_Length(buffer.frameLength))
                    let peak=v
                    _=meter.withLockIfAvailable{$0=peak}
                }
            }
            ready=true
        }
        if !engine.isRunning {current=nil;try engine.start()}
    }
    var scoreLevels:(piano:Float,voice:Float) {
        guard let scoreTicket,let grand else{return (0,0)}
        return grand.scoreLevels(scoreTicket)
    }
    func startScore(_ timeline:ScoreTimeline,vocal:[Float]=[],stream:VocalStream?=nil)->Bool {
        guard let grand, engine.isRunning else{return false}
        current=nil; voice.update(midi:nil,intensity:0); latency=engine.outputNode.presentationLatency
        scoreTicket=grand.playScore(timeline,vocal:vocal,stream:stream);return true
    }
    func stopScore(){
        if scoreTicket != nil {grand?.play(nil,0);scoreTicket=nil;current=nil}
    }
    func update(_ note:Int?,keys:Bool=true,intensity:Double=0) {
        voice.update(midi:note,intensity:intensity)
        strike(note,keys:keys)
    }
    func follow(_ note:Int?,keys:Bool,vowel:Int?,level:Double,velocity:Int=75){
        voice.update(midi:vowel,intensity:level)
        strike(note,keys:keys,velocity:velocity)
    }
    private func strike(_ note:Int?,keys:Bool,velocity:Int=75){
        let midi=keys ? note:nil
        guard current != midi else {return}
        if let grand {grand.play(midi,velocity)}
        else if let instrument {
            if let current {instrument.stopNote(UInt8(current),onChannel:0)}
            if let midi {
                let strength = min(127, touch.velocity(velocity, at: touch.anchor) + 10)
                instrument.startNote(UInt8(midi),withVelocity:UInt8(clamping:strength),onChannel:0)
            }
        }
        current=midi
    }
    func stop(){
        stopScore();update(nil)
        if ready {engine.stop()};output.withLock{$0=0}
    }
}
