import Foundation
func chunk(_ kind:String,_ contents:Data)->Data{
    var data=Data(kind.utf8), length=UInt32(contents.count+8).bigEndian
    withUnsafeBytes(of:&length){data.append(contentsOf:$0)}
    data.append(contents)
    return data
}
var icons=Data()
for (code,name) in [("icp4","16x16"),("icp5","32x32"),("ic11","16x16@2x"),("ic12","32x32@2x"),("ic07","128x128"),("ic13","128x128@2x"),("ic08","256x256"),("ic14","256x256@2x"),("ic09","512x512"),("ic10","512x512@2x")] {
    let url=URL(fileURLWithPath:"work/Whale.iconset/icon_"+name+".png")
    icons.append(chunk(code,try Data(contentsOf:url)))
}
try chunk("icns",icons).write(to:URL(fileURLWithPath:CommandLine.arguments[1]))
