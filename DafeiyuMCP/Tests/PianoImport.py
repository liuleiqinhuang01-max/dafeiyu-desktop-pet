"""Small original event fixtures only. No pet, network, voice or audio devices."""
import contextlib
import hashlib
import io
import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from piano_import import convert, main


def midi(*tracks, ppq=24):
    data = struct.pack(">4sIHHH", b"MThd", 6, int(len(tracks) > 1), len(tracks), ppq)
    for track in tracks:
        raw = bytes.fromhex(track + " ff 2f 00")
        data += b"MTrk" + struct.pack(">I", len(raw)) + raw
    return data


# Tempo and pedal on track 0. Sustained right hand re-attacks its first note
# before pedal-up. The left hand on another channel releases independently.
PIANO = midi("00 ff 51 03 0c b7 35 00 b0 40 7f 30 b0 40 00 18",
             "00 90 3d 48 00 41 40 0c 3d 00 00 41 00 0c 3d 4e 0c 80 3d 18 00",
             "00 91 27 5a 12 81 27 00 00")

XML = b"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 4.0 Partwise//EN" "partwise.dtd">
<score-partwise version="4.0">
<part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
<part id="P1">
<measure number="1">
<attributes><divisions>24</divisions><staves>2</staves></attributes>
<direction><sound tempo="72"/></direction>
<note><pitch><step>C</step><alter>1</alter><octave>4</octave></pitch>
<duration>24</duration><staff>1</staff></note>
<note><chord/><pitch><step>F</step><octave>4</octave></pitch>
<duration>12</duration><staff>1</staff></note>
<backup><duration>24</duration></backup>
<note><pitch><step>E</step><alter>-1</alter><octave>2</octave></pitch>
<duration>24</duration><tie type="start"/><voice>2</voice><staff>2</staff></note>
</measure>
<measure number="2">
<note><rest/><duration>12</duration><staff>1</staff></note>
<note><pitch><step>A</step><octave>4</octave></pitch>
<duration>12</duration><staff>1</staff></note>
<backup><duration>24</duration></backup>
<note><pitch><step>E</step><alter>-1</alter><octave>2</octave></pitch>
<duration>12</duration><tie type="stop"/><voice>2</voice><staff>2</staff></note>
<forward><duration>12</duration></forward>
</measure>
<measure number="3"><note><rest/><duration>24</duration></note></measure>
</part></score-partwise>"""


class Import(unittest.TestCase):
    def test_midi_pedal_velocity_and_tracks(self):
        score = convert(PIANO, right_track=1, left_track=2)
        self.assertEqual(score, dict(version=3, bpm=72, ppq=24, length_ticks=72,
                                     source_sha256=hashlib.sha256(PIANO).hexdigest(),
                                     notes=[
            dict(at=0, ticks=18, midi=39, hand="left", velocity=90),
            dict(at=0, ticks=24, midi=61, hand="right", velocity=72),
            dict(at=0, ticks=48, midi=65, hand="right", velocity=64),
            dict(at=24, ticks=24, midi=61, hand="right", velocity=78),
        ]))

    def test_midi_zero_range_running_status_and_leading_rest(self):
        result = convert(midi("81 00 90 15 01 00 6c 7f 0c 6c 00 00 15 00 18"))
        self.assertEqual(result["bpm"], 120)
        self.assertEqual(result["length_ticks"], 164)
        self.assertEqual(result["notes"], [dict(at=128, ticks=12, midi=21, velocity=1),
                                            dict(at=128, ticks=12, midi=108, velocity=127)])

    def test_midi_rejections(self):
        for source in (PIANO[:-1], PIANO + b"a", midi("00 90 3c 60 08"),
                       midi("00 90 14 60 08 80 14 00 00"),
                       midi("00 90 3c 60 08 80 3c 00 08 ff 51 03 0c b7 35 00"),
                       midi("00 80 3c 00 08"), midi("00 f0 01 00 00"),
                       midi("00 90 3c 60 00 90 3c 60 08 80 3c 00 00"),
                       midi("00 90 3c 60 00 80 3c 00 00"),
                       midi("00 90 3c 60 08 80 3c 00 00", ppq=0x8001)):
            with self.assertRaises(ValueError):
                convert(source)
        for args in (dict(bpm=120), dict(left_track=0), dict(right_track=99),
                     dict(right_track=1, left_track=1), dict(swap_staves=True)):
            with self.assertRaises(ValueError):
                convert(PIANO, **args)

    def test_xml_chord_voices_ties_rests(self):
        score = convert(XML)
        self.assertEqual((score["ppq"], score["bpm"], score["length_ticks"]), (24, 72, 72))
        self.assertEqual(score["notes"], [
            dict(at=0, ticks=36, midi=39, hand="left"),
            dict(at=0, ticks=24, midi=61, hand="right"),
            dict(at=0, ticks=12, midi=65, hand="right"),
            dict(at=36, ticks=12, midi=69, hand="right"),
        ])
        self.assertEqual(convert(XML, swap_staves=True)["notes"][0]["hand"], "right")

    def test_xml_rejections(self):
        for old, new in ((b'<sound tempo="72"/>', b''),
                         (b'<sound tempo="72"/>', b'<sound tempo="72"/><sound tempo="96"/>'),
                         (b'<sound tempo="72"/>', b'<pedal type="start"/>'),
                         (b'<measure number="2">', b'<measure number="2"><repeat/>'),
                         (b'<staff>1</staff>', b''), (b'<alter>1', b'<alter>1.25'),
                         (b'<tie type="stop"/>', b''), (b'<tie type="start"/>', b''),
                         (b'<backup><duration>24', b'<backup><duration>25'),
                         (b'<note>', b'<note><chord/>'),
                         (b'<note>', b'<note><grace/>'),
                         (b'"partwise.dtd">', b'"partwise.dtd" [<!ENTITY custom "test">]>')):
            with self.assertRaises(ValueError):
                convert(XML.replace(old, new, 1))
        self.assertEqual(convert(XML.replace(b'<sound tempo="72"/>', b''), bpm=91)["bpm"], 91)

    def test_explicit_meter_does_not_hide_missing_rests(self):
        metered = XML.replace(b'<staves>', b'<time><beats>1</beats><beat-type>4</beat-type></time><staves>')
        self.assertEqual(convert(metered)["length_ticks"], 72)
        short = metered.replace(b'<rest/><duration>24', b'<rest/><duration>12')
        with self.assertRaisesRegex(ValueError, "拍号"):
            convert(short)
        pickup = short.replace(b'number="3"', b'number="3" implicit="yes"')
        self.assertEqual(convert(pickup)["length_ticks"], 60)

    def test_subframe_polyphony(self):
        # 17 voices at each of two ticks that map to the same 44.1 kHz frame.
        attack = " 00 ".join(f"90 {pitch:02x} 30" for pitch in range(40, 57))
        release = " 00 ".join(f"80 {pitch:02x} 00" for pitch in range(40, 57))
        source = midi(f"06 {attack} 01 {release} 00 {attack} 01 {release} 00", ppq=9600)
        self.assertEqual(len(convert(source, bpm=120)["notes"]), 34)
        with self.assertRaisesRegex(ValueError, "同时发声"):
            convert(source, bpm=300)

    def test_limits(self):
        for count in (32, 33):
            attacks = "".join(f"00 90 {pitch:02x} 30 " for pitch in range(21, 21 + count))
            offs = "".join(f"80 {pitch:02x} 00 00 " for pitch in range(21, 21 + count))
            source = midi(attacks + "01 " + offs)
            if count == 32:
                self.assertEqual(len(convert(source)["notes"]), 32)
            else:
                with self.assertRaises(ValueError):
                    convert(source)
        for source in (midi("00 90 3c 60 01 80 3c 00 90 00", ppq=1),
                       midi("00 90 3c 60 01 80 3c 00 " * 4097 + "00")):
            with self.assertRaises(ValueError):
                convert(source)

    def test_local_cli_private_no_overwrite(self):
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            source, output = Path(folder, "score.xml"), Path(folder, "score.json")
            source.write_bytes(XML)
            args = [str(source), str(output), "--title", "双手练习"]
            main(args)
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)
            self.assertEqual(json.loads(output.read_bytes()), convert(XML, title="双手练习"))
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                main(args)
            self.assertEqual(source.read_bytes(), XML)


if __name__ == "__main__":
    unittest.main(verbosity=2)
