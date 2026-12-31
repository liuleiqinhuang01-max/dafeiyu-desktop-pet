import Foundation

private let prefix="DFY_PROGRESS_V1 "
private let normal=["cache_miss","guide","reference","model_load","features","convert","unavailable","finalize","done"]
private let terminal:Set<String>=["done","cache_hit","cancelled","failed"]
struct VoiceProgress: Decodable {
    let v:Int, job:String,seq:Int,phase:String,elapsed_ms:Int,total_frames:Int
    let guide_frames:Int,converted_frames:Int,playable_frames:Int,block:Int,blocks:Int
    let feature:String?, feature_index:Int?,feature_count:Int?
    let conversion_eta_ms:Int?
    let rtf_upper:Double?
    func clock(_ frames:Int)->String {
        let seconds=frames/44100
        return String(format:"%d:%02d",seconds/60,seconds%60)
    }
    // No lyric, score title, raw model log or invented percent.
    var userCaption:String? {
        switch phase {
        case "cache_hit","done","cancelled":return nil
        case "failed":return "歌声准备失败，请检查本机算力和歌声包"
        case "cache_miss":return "首次为当前音色生成歌声，请稍候"
        case "guide":return "准备发音引导 \(clock(guide_frames))/\(clock(total_frames))"
        case "reference":return "准备角色音色，暂无法估计剩余时间"
        case "model_load":return "正在加载歌声模型，暂无法估计剩余时间"
        case "features":
            switch feature {
            case "semantic":return "分析唱词发音 \(feature_index ?? 0)/\(feature_count ?? 0) 段"
            case "reference":return "对齐角色参考音色"
            case "mel":return "分析声音频谱"
            case "pitch":return "分析音高与节奏"
            case "regulation":return "对齐乐谱采样时间"
            default:return "正在分析发音与音高，暂无法估计剩余时间"
            }
        case "convert":
            let time=conversion_eta_ms.map{ "，预计转换还需约\(max(1,($0+59999)/60000))分钟" } ?? "，暂无法估计剩余时间"
            return "转换第\(block)/\(blocks)段，已转换\(clock(converted_frames))/\(clock(total_frames))"+time
        case "unavailable":return "正在用原歌声引擎准备，暂无法获取计算阶段"
        case "finalize":return "正在校验并保存完整歌声"
        default:return nil
        }
    }
}
struct ScopedProgress {
    let job:String
    let expectedTotal:Int
    private(set) var last:VoiceProgress?
    mutating func consume(_ line:String)->VoiceProgress? {
        guard line.hasPrefix(prefix),line.utf8.count<=2048,
              let data=String(line.dropFirst(prefix.count)).data(using:.utf8),
              let e=try? JSONDecoder().decode(VoiceProgress.self,from:data),
              e.v==1,e.job==job,e.total_frames==expectedTotal,(1...44100*362).contains(e.total_frames),
              (1...1000000).contains(e.seq),(0...86400000).contains(e.elapsed_ms),
              [e.guide_frames,e.converted_frames,e.playable_frames].allSatisfy({0...e.total_frames ~= $0}),
              e.playable_frames<=e.converted_frames,
              e.blocks>=0,e.blocks<=256,e.block>=0,e.block<=e.blocks,
              (normal.contains(e.phase) || terminal.contains(e.phase)),
              e.conversion_eta_ms.map({(0...86400000).contains($0)}) ?? true,
              e.rtf_upper.map({$0.isFinite && $0>0 && $0<=1000}) ?? true,
              e.feature.map({["semantic","reference","mel","pitch","regulation"].contains($0)}) ?? true,
              (e.feature_index ?? 0)>=0,(e.feature_count ?? 0)>=0,
              (e.feature_index ?? 0)<=(e.feature_count ?? 0),(e.feature_count ?? 0)<=256 else{return nil}
        if e.phase=="cache_hit" && last != nil {return nil}
        if let old=last {
            guard !terminal.contains(old.phase), e.seq>old.seq,e.total_frames==old.total_frames,
                  e.elapsed_ms>=old.elapsed_ms,e.guide_frames>=old.guide_frames,
                  e.converted_frames>=old.converted_frames,e.playable_frames>=old.playable_frames,
                  e.block>=old.block,(old.blocks==0 || old.blocks==e.blocks) else{return nil}
            if let p=normal.firstIndex(of:old.phase),let n=normal.firstIndex(of:e.phase),n<p{return nil}
        }
        if ["done","cache_hit"].contains(e.phase) && (e.converted_frames != e.total_frames || e.playable_frames != e.total_frames) {return nil}
        last=e;return e
    }
}
struct FramedProgress {
    private var buffer=Data()
    private var dropping=false
    mutating func receive(_ data:Data)->[String] {
        var lines=[String]()
        for b in data {
            if b==10 {
                if !dropping,let line=String(data:buffer,encoding:.utf8) {lines.append(line)}
                buffer.removeAll(keepingCapacity:true);dropping=false
            } else if !dropping {
                if buffer.count>=2048 {buffer.removeAll(keepingCapacity:true);dropping=true}
                else {buffer.append(b)}
            }
        }
        return lines
    }
}

extension VoiceProgress {
    var shortDetail:String? {
        switch phase {
        case "cache_hit","done","cancelled":return nil
        case "cache_miss":return "首次准备声线"
        case "guide":return "引导 \(guide_frames/44100)/\(total_frames/44100)秒"
        case "reference":return "准备角色音色"
        case "model_load":return "加载歌声模型"
        case "features":
            switch feature {
            case "semantic":return "发音分析 \(feature_index ?? 0)/\(feature_count ?? 0)"
            case "reference":return "对齐角色音色"
            case "mel":return "分析声音频谱"
            case "pitch":return "分析音高节奏"
            case "regulation":return "对齐乐谱时间"
            default:return "分析发音音高"
            }
        case "convert":return "转换 \(block)/\(blocks) · \(converted_frames/44100)/\(total_frames/44100)秒"
        case "unavailable":return "原引擎准备中"
        case "finalize":return "校验保存歌声"
        case "failed":return "歌声准备失败"
        default:return nil
        }
    }
    var historyDetails:PetJSON {
        ["generation_seq":seq,"generation_phase":phase,
         "generation_elapsed_ms":elapsed_ms,"guide_ms":guide_frames*1000/44100,
         "converted_ms":converted_frames*1000/44100,"generation_block":block,
         "generation_blocks":blocks,"generation_feature":feature as Any? ?? NSNull(),
         "generation_feature_index":feature_index ?? 0,"generation_feature_count":feature_count ?? 0,
         "conversion_eta_ms":conversion_eta_ms as Any? ?? NSNull(),"rtf_upper":rtf_upper as Any? ?? NSNull(),
         "generation_detail":shortDetail as Any? ?? NSNull(),
         "generation_caption":userCaption as Any? ?? NSNull()]
    }
}
