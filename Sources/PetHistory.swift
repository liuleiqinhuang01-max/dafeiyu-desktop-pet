import Foundation

/// A bounded, in-memory journal shared by all local MCP clients of one pet.
/// Only writes consume entries. Replays report the current state and the
/// original operation's progress, never an old state snapshot.
final class PetHistory {
    struct Entry {
        let id:String,name:String,value:String,performanceMode:String?,expectedPlaybackID:String?
        var phase:String
        var error:PetJSON?
        var details:PetJSON=[:]
        var operation:PetJSON {
            var data:PetJSON=["command_id":id,"name":name,"phase":phase,"error":error as Any? ?? NSNull()]
            if name=="play_song" || name=="enqueue_song" {data["song_id"]=value}
            if name=="play_performance" || name=="enqueue_performance" || name=="discard_score" {data["score_id"]=value}
            if name=="remove_queued" {data["queue_id"]=value}
            if let performanceMode {data["mode"]=performanceMode}
            data.merge(details){current,_ in current}
            return data
        }
    }
    private var records=[String:Entry]()
    private var order=[String]()
    private(set) var revision:UInt64=0
    private(set) var lastChange:PetJSON?
    subscript(_ id:String)->Entry? {records[id]}
    func start(_ command:PetCommand) {
        if order.count>=256,let index=order.firstIndex(where:{
            let phase=records[$0]?.phase
            return phase != "accepted" && phase != "in_progress" && phase != "queued"
        }) {records.removeValue(forKey:order.remove(at:index))}
        order.append(command.id)
        // Keep a digest for imported scores, never their raw lyrics or event arrays.
        records[command.id]=Entry(id:command.id,name:command.name,value:command.value,performanceMode:command.performanceMode,
                                  expectedPlaybackID:command.expectedPlaybackID,phase:"accepted")
    }
    func describe(_ id:String,_ details:PetJSON) {records[id]?.details.merge(details){_,new in new}}
    func set(_ id:String?,_ phase:String,_ error:PetJSON?=nil) {
        guard let id,records[id] != nil else{return}
        if records[id]?.phase != phase, let entry=records[id] {
            revision &+= 1
            lastChange=["command_id":id,"name":entry.name,"phase":phase,
                        "error_code":error?["code"] as Any? ?? NSNull()]
        }
        records[id]?.phase=phase
        records[id]?.error=error
    }
}
