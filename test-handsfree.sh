#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p work/cache
python3 -B - <<'PY'
from pathlib import Path
src=Path("Sources/PetDesk.swift").read_text()
for old,new in [
 ('private let wake=PetWake()', 'private let wake=Fixture.hotword()'),
 ('private let handsFree=PetRecording(wake:true)', 'private let handsFree=Fixture.capture()'),
 ('private let voice=PetVoiceInput()', 'private let voice=Fixture.dictation()'),
 ('var running:Bool {server?.isRunning==true}', 'var running:Bool {true}'),
 ('PetDialogue.run(input,target:target,history:history,local:{try await api.call($0,$1)})',
  'PetDialogue.run(input,target:target,key:{_ in "fixture"},history:history,local:Fixture.local,remote:Fixture.remote)')]:
    assert src.count(old)==1,old
    src=src.replace(old,new)
Path('work/DeskTest.swift').write_text(src+'\n'+Path('Tests/HandsFree.swift').read_text())
PY
swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/work/cache" \
 Sources/{PetDialogue,CloudSettings,PetCommand,PetScore,ScoreLibrary,PetIPC,PetSpeech,PetRecording,PetVoiceInput,PetWake}.swift work/DeskTest.swift -o work/DeskTest
