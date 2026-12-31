// Runs in the existing test-only app delegate with silent audio adapters.
extension WhaleApp {
    fileprivate func exerciseControls() {
        func rpc(_ name:String,_ args:PetJSON=[:],_ id:String=UUID().uuidString)->PetJSON {
            let packet=try! PetCommand(name:name,arguments:args.merging(["command_id":id]){_,x in x})
            return apply(packet)
        }
        func phase(_ id:String)->String {
            let query=rpc("get_status",["query_id":id])
            return (query["operation"] as? PetJSON)?["phase"] as? String ?? "missing"
        }
        func waitForFollow() {
            io.sync {}
            let end=Date().addingTimeInterval(2)
            while mode == .opening && Date()<end {RunLoop.main.run(until:Date().addingTimeInterval(0.01))}
            precondition(mode == .live && stage.listening && io.sync{grab.active})
        }
        precondition(mode == .ready && controlListener==nil)
        let initial=serial
        let bad=rpc("play_song",["song_id":"fake"],"bad")
        precondition(bad["ok"] as? Bool==false && phase("bad")=="failed" && serial==initial)
        precondition(rpc("set_mode",["mode":"follow"],"follow")["phase"] as? String=="accepted")
        waitForFollow()
        precondition(phase("follow")=="completed")
        let ack=rpc("play_song",["song_id":"canon"],"first")
        precondition(ack["phase"] as? String=="accepted" && mode == .score && io.sync{!grab.active})
        let session=serial
        piano?.scoreFrame=44100
        tickScore(clock)
        precondition(phase("first")=="in_progress")
        let replay=rpc("play_song",["song_id":"canon"],"first")
        precondition(replay["replayed"] as? Bool==true && serial==session)
        let conflict=rpc("play_song",["song_id":"clair"],"first")
        precondition(conflict["ok"] as? Bool==false && serial==session)
        _=rpc("play_song",["song_id":"reverie"],"second")
        precondition(phase("first")=="superseded" && currentSong?.id=="reverie")
        _=rpc("stop_playback")
        waitForFollow()
        precondition(phase("second")=="stopped")
        _=rpc("play_song",["song_id":"canon"],"third")
        piano?.scoreFrame=solo!.motion.timeline.end
        tickScore(clock)
        waitForFollow()
        precondition(phase("third")=="completed")
        let completed=rpc("play_song",["song_id":"canon"],"third")
        precondition(completed["phase"] as? String=="completed" && mode == .live)
        print("PASS MCP follow → song → replay/conflict → switch → stop/natural end → follow, silent input adapter")
        _=rpc("set_mode",["mode":"solo"])
        precondition(mode == .soloReady && io.sync{!grab.active})
        _=rpc("play_song",["song_id":"canon"],"error")
        piano?.running=false
        tickScore(clock)
        precondition(phase("error")=="failed" && mode == .ready)
        _=rpc("set_mode",["mode":"idle"])
        for value in [true,false,true] {
            _=rpc("set_skin",["skin":value ? "anime":"chibi"])
            precondition(stage.chibi != value)
            _=rpc("set_piano_enabled",["enabled":value])
            _=rpc("set_humming_enabled",["enabled":!value])
            precondition(stage.keysOn==value && stage.voiceOn != value)
        }
        for expression in PetCommand.expressions {
            _=rpc("set_expression",["expression":expression])
            precondition(stage.expression==expression)
        }
        _=rpc("play_song",["song_id":"canon"],"mute")
        _=rpc("set_piano_enabled",["enabled":false])
        precondition(!stage.keysOn && mode == .ready && phase("mute")=="stopped")
        _=rpc("set_humming_enabled",["enabled":true])
        _=rpc("set_piano_enabled",["enabled":true])
        _=rpc("play_song",["song_id":"canon"],"long")
        for _ in 0..<265 {_=rpc("set_expression",["expression":"neutral"])}
        precondition(phase("long") != "missing" && phase("first")=="missing")
        _=rpc("set_mode",["mode":"idle"])
        precondition(mode == .ready && phase("long")=="stopped")
        print("PASS interrupted audio, all mode/skin/expression/sound settings, active command retained on eviction")
        // Synthetic constant samples, silent monitor and a single repeated test
        // event. Exercise a dry pipe split in the middle of a float.
        let raw:PetJSON=["version":2,"source_sha256":String(repeating:"aa",count:32),
                         "meter":"2/4","key":"C","bpm":60,
                         "bars":Array(repeating:[["midi":60,"ticks":48,"lyric":"甲"] as PetJSON],count:10)]
        // A cold saved song is already preparing. Repeated user clicks must not
        // replace the live job/worker or reset the elapsed progress.
        let coldEntry=try! savedScores.save(raw)
        let coldPrepare="cold-prepare-fixture", coldRequest="cold-request-fixture", coldRuntime="cold-runtime-fixture"
        history.start(try! PetCommand(name:"import_score",arguments:["score":raw,"command_id":coldPrepare]))
        history.describe(coldPrepare,["prepared_ms":0,"total_ms":20000]);history.set(coldPrepare,"in_progress")
        history.start(try! PetCommand(name:"play_saved_score",arguments:["library_id":coldEntry.id,"command_id":coldRequest]))
        savedWaiting=(coldEntry.id,coldRuntime,coldPrepare,coldRequest,speechVoice,ProcessInfo.processInfo.systemUptime-3)
        let before=savedWaiting!.started
        let duplicate=rpc("play_saved_score",["library_id":coldEntry.id],"cold-repeat-fixture")
        precondition(duplicate["reused_preparation"] as? Bool == true && savedWaiting?.started==before && savedWaiting?.prepare==coldPrepare)
        precondition(tickSavedOrShow() && stage.status=="生成歌声" && stage.detail.contains("已等待"))
        // Candidate typed progress affects real saved-wait UI without marking
        // unconverted audio as prepared. Warm cache observation clears hints.
        history.describe(coldPrepare,["generation_phase":"convert","generation_seq":7,
            "generation_detail":"转换 2/9 · 51/232秒","generation_caption":"正在转换第2段，预计转换还需约10分钟",
            "converted_ms":51000,"conversion_eta_ms":600000])
        precondition(tickSavedOrShow() && stage.detail.contains("51/232") &&
                     (history[coldPrepare]?.details["prepared_ms"] as? Int)==0)
        history.describe(coldPrepare,["generation_phase":"cache_hit","generation_detail":NSNull()])
        precondition(tickSavedOrShow() && preparationHintID==nil)
        cancelSavedWait();precondition(savedWaiting==nil && preparationHintID==nil)
        print("PASS cold song re-click keeps the existing generation and exposes elapsed preparation")
        let key="score-"+UUID().uuidString
        let track=Performance(id:key,score:try! PetScore(raw))!
        let rate=ScoreTimeline.rate
        var reader=VoiceReader(track)
        var ready=false
        func feed(_ data:Data) {
            try! reader.receive(data){_,playable in ready=playable}
        }
        feed(Data(count:rate*12*4))
        precondition(!ready && track.stream.available==rate*12 && !reader.complete)
        let voice=[Float](repeating:0.1,count:rate).withUnsafeBytes{Data($0)}
        feed(voice.prefix(3))
        precondition(!ready && track.stream.available==rate*12)
        feed(voice.dropFirst(3))
        precondition(ready && track.stream.available==rate*13 && !reader.complete)
        singingJob=SingingJob(key,"fixture")
        let args:PetJSON=["mode":"piano_and_voice","score_id":key]
        let rejected=rpc("play_performance",args)
        precondition((rejected["error"] as? PetJSON)?["code"] as? String=="score_not_ready")
        performances[key]=track
        _=rpc("play_performance",args,"partial")
        precondition(mode == .score && performance === track)
        piano?.scoreFrame=rate*12+rate/2
        tickScore(clock)
        let report=controlState()["performance"] as! PetJSON
        precondition(report["prepared_ms"] as? Int==13000 && (report["mouth_open"] as! Double)>0)
        piano?.scoreFrame=rate*13
        tickScore(clock)
        tickScore(clock+4)
        precondition(stage.status=="缓冲" && mode == .score && phase("partial")=="in_progress")
        feed(Data(count:(track.stream.count-track.stream.available)*4))
        precondition(reader.complete)
        piano?.scoreFrame=rate*14
        tickScore(clock+5)
        precondition(stage.status=="弹唱" && phase("partial")=="in_progress")
        _=rpc("discard_score",["score_id":key])
        precondition(phase("partial")=="stopped" && singingJob==nil && mode == .ready && performances[key]==nil)
        print("PASS split PCM, silent prebuffer rejected, early play, 4 s stall, resume and discard")
        // No lyric placeholder, no performance stream, no background synthesis.
        func soloScore(_ pitch:Int)->PetJSON {
            let data:PetJSON=["version":3,"bpm":90,"ppq":24,"length_ticks":96,
                              "notes":[["at":0,"ticks":36,"midi":pitch,"hand":"right"] as PetJSON,
                                       ["at":0,"ticks":72,"midi":48,"hand":"left"] as PetJSON],
                              "source_sha256":String(repeating:"ff",count:32)]
            return ["score":data]
        }
        let first=rpc("import_score",soloScore(64),"solo-import")
        let sid=first["score_id"] as! String
        precondition(first["available"] as? Bool==true && phase("solo-import")=="completed")
        let copy=rpc("import_score",soloScore(64))
        precondition(copy["cached"] as? Bool==true && copy["score_id"] as? String==sid && pianoScores.count==1)
        let only:PetJSON=["score_id":sid,"mode":"piano_only"]
        let sing:PetJSON=["score_id":sid,"mode":"piano_and_voice"]
        let failed=rpc("play_performance",sing)
        precondition((failed["error"] as? PetJSON)?["code"] as? String=="mode_mismatch")
        _=rpc("play_performance",only,"solo-play")
        precondition(mode == .score && performance==nil && singingJob==nil)
        piano?.scoreFrame=ScoreTimeline.countIn+10
        tickScore(clock)
        let sample=controlState()["performance"] as! PetJSON
        precondition(sample["left_pressed"] as? Int==1 && sample["right_pressed"] as? Int==1)
        precondition(sample["voice_active"] as? Bool==false && stage.scoreKeys==[48,64])
        let other=rpc("play_performance",sing,"solo-play")
        precondition((other["error"] as? PetJSON)?["code"] as? String=="command_conflict")
        _=rpc("discard_score",["score_id":sid])
        precondition(mode == .ready && phase("solo-play")=="stopped" && pianoScores.isEmpty)
        let stale=rpc("import_score",soloScore(64),"solo-import")
        precondition(stale["replayed"] as? Bool==true && stale["available"] as? Bool==false)
        for pitch in 64...66 {_=rpc("import_score",soloScore(pitch))}
        let excess=rpc("import_score",soloScore(67))
        precondition((excess["error"] as? PetJSON)?["code"] as? String=="score_limit")
        print("PASS piano-only cache, mode mismatch, retry identity, no vocal stream, two hands, discard and limit")
        // Local FIFO survives unrelated UI changes. Changing modes or stopping
        // cancels pending work, and restoring follow is deferred to the last item.
        let savedID=pianoScores.keys.first!
        let queuedSolo:PetJSON=["score_id":savedID,"mode":"piano_only"]
        let oldToken=controlState()["status_token"] as! String
        precondition(rpc("wait_for_status",["after":oldToken])["changed"] as? Bool==false)
        _=rpc("set_mode",["mode":"follow"])
        waitForFollow()
        let firstQ=rpc("enqueue_song",["song_id":"canon","expected_playback_id":""],"q1")
        precondition(firstQ["phase"] as? String=="accepted" && playbackID=="q1" && resumeAfterScore)
        _=rpc("enqueue_performance",queuedSolo,"q2")
        _=rpc("enqueue_song",["song_id":"elise"],"q3")
        precondition(phase("q2")=="queued" && pending.map(\.id)==["q2","q3"])
        precondition(rpc("wait_for_status",["after":oldToken])["changed"] as? Bool==true)
        refreshMenu()
        let staleSkip=menu.item(withTag:236)!
        piano?.scoreFrame=solo!.motion.timeline.end
        tickScore(clock)
        precondition(phase("q1")=="completed" && playbackID=="q2" && currentSong?.id==savedID && resumeAfterScore)
        act(staleSkip)
        precondition(playbackID=="q2" && !io.sync{grab.active})
        _=rpc("skip_playback",["expected_playback_id":"q2"])
        precondition(phase("q2")=="skipped" && playbackID=="q3" && currentSong?.id=="elise")
        piano?.scoreFrame=solo!.motion.timeline.end
        tickScore(clock)
        waitForFollow()
        precondition(phase("q3")=="completed" && pending.isEmpty)
        _=rpc("set_mode",["mode":"idle"])
        print("PASS follow → built-in → external → skip → built-in → follow, stale menu and status revision")
        _=rpc("play_song",["song_id":"elise"],"leader")
        _=rpc("enqueue_performance",queuedSolo,"discard-member")
        _=rpc("enqueue_song",["song_id":"canon"],"survivor")
        _=rpc("discard_score",["score_id":savedID])
        precondition(phase("discard-member")=="cancelled" && pending.map(\.id)==["survivor"] && playbackID=="leader")
        for n in 1..<PetCommand.queueLimit {_=rpc("enqueue_song",["song_id":"elise"],"pending-\(n)")}
        let overflow=rpc("enqueue_song",["song_id":"elise"])
        precondition((overflow["error"] as? PetJSON)?["code"] as? String=="queue_full")
        for _ in 0..<270 {_=rpc("set_expression",["expression":"neutral"])}
        precondition(phase("survivor")=="queued" && phase("leader")=="accepted")
        _=rpc("play_song",["song_id":"reverie"],"direct")
        precondition(phase("leader")=="superseded" && pending.isEmpty && phase("survivor")=="cancelled")
        _=rpc("enqueue_song",["song_id":"elise"],"manual-stop")
        toggle()
        precondition(mode == .ready && pending.isEmpty && phase("manual-stop")=="cancelled")
        _=rpc("play_song",["song_id":"canon"],"bad-device")
        _=rpc("enqueue_song",["song_id":"elise"],"cancel-on-failure")
        piano?.running=false
        tickScore(clock)
        precondition(phase("bad-device")=="failed" && phase("cancel-on-failure")=="cancelled")
        piano?.running=true
        print("PASS mixed queue discard, full capacity, active history retained, replacement, manual stop, audio failure")
        #if VERIFY_IPC
        PetIPC.testRoot=FileManager.default.temporaryDirectory.appendingPathComponent("dfy-"+UUID().uuidString.prefix(14)).path
        refreshMenu()
        let item=menu.item(withTitle:"语音与 AI")!.submenu!.item(withTag:47)!
        precondition(item.state == .off)
        act(item)
        precondition(controlListener != nil && defaults.bool(forKey:"allowLocalMCP"))
        precondition((try? PetIPC.socketExists())==true)
        _=rpc("play_performance",["score_id":pianoScores.keys.first!,"mode":"piano_only"],"disable-solo")
        _=rpc("enqueue_song",["song_id":"canon"],"disable-queued")
        act(item)
        precondition(pending.isEmpty && phase("disable-queued")=="cancelled")
        precondition(pianoScores.isEmpty && renderedScores.isEmpty && phase("disable-solo")=="stopped")
        precondition(controlListener==nil && !defaults.bool(forKey:"allowLocalMCP") && (try? PetIPC.socketExists())==false)
        try? FileManager.default.removeItem(atPath:PetIPC.root)
        print("PASS app menu disabled by default, opt-in creates local socket, disabling removes it")
        #endif
    }
}
