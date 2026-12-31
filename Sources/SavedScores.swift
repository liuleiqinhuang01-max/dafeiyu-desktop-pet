import Foundation
import CryptoKit

/// Private score documents, independent of transient voice-render cache.
final class SavedScores {
    struct Entry {
        let id: String, raw: PetJSON, score: PetScore, date: Date
        var info: PetJSON { ["id":id,"title":score.song(id).title,"version":raw["version"] ?? 0,"mode":score.pianoOnly ? "piano_only":"piano_and_voice","source_sha256":raw["source_sha256"] ?? "","saved_at":ISO8601DateFormatter().string(from:date)] }
    }
    private let folder: URL
    private(set) var entries=[String:Entry]()
    init(folder:URL?=nil) {
        self.folder=folder ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Dafeiyu/PrivateScores",isDirectory:true)
        for file in (try? FileManager.default.contentsOfDirectory(at:self.folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.creationDateKey])) ?? [] {
            guard file.pathExtension=="json",let attrs=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.creationDateKey]),attrs.isRegularFile==true,attrs.isSymbolicLink != true,(attrs.fileSize ?? Int.max)<=384*1024,let data=try? Data(contentsOf:file),let raw=try? JSONSerialization.jsonObject(with:data) as? PetJSON,let score=try? PetScore(raw),let id=try? Self.key(raw),file.deletingPathExtension().lastPathComponent==id else{continue}
            entries[id]=Entry(id:id,raw:raw,score:score,date:attrs.creationDate ?? Date())
        }
    }
    static func canonical(_ raw:PetJSON)throws ->Data {try JSONSerialization.data(withJSONObject:raw,options:[.sortedKeys,.withoutEscapingSlashes])}
    static func key(_ raw:PetJSON)throws ->String {SHA256.hash(data:try canonical(raw)).map{String(format:"%02x",$0)}.joined()}
    func save(_ raw:PetJSON)throws ->Entry {
        let score=try PetScore(raw),data=try Self.canonical(raw),id=try Self.key(raw)
        guard data.count <= (score.pianoOnly ? 384:56)*1024 else{throw CocoaError(.fileWriteOutOfSpace)}
        if let e=entries[id]{return e}
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path)
        let url=folder.appendingPathComponent(id+".json")
        try data.write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        let entry=Entry(id:id,raw:raw,score:score,date:Date());entries[id]=entry;return entry
    }
    func delete(_ id:String)throws {
        guard entries[id] != nil else{throw CocoaError(.fileNoSuchFile)}
        try FileManager.default.removeItem(at:folder.appendingPathComponent(id+".json"));entries[id]=nil
    }
    var listed:[Entry] {entries.values.sorted{($0.score.song($0.id).title,$0.id)<($1.score.song($1.id).title,$1.id)}}
}
