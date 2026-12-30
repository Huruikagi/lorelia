import AppKit

// Original moon and gate motif. Generate a single opaque sRGB App Store icon.
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:4096,
                    space:rgb,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
    CGColor(colorSpace:rgb,components:[r/255,g/255,b/255,1])!
}
let ink = color(11,38,51)
let gold = color(255,225,164)
let sky = CGGradient(colorsSpace:rgb, colors:[color(66,133,133),ink] as CFArray,locations:[0,1])!
ctx.drawLinearGradient(sky,start:.zero,end:CGPoint(x:0,y:1024),options:[])
ctx.setFillColor(gold)
ctx.fillEllipse(in:CGRect(x:311,y:405,width:402,height:402))
for (x,y) in [(185,681),(274,840),(795,770),(878,573),(602,910)] {
    ctx.fillEllipse(in:CGRect(x:x,y:y,width:14,height:14))
}
ctx.setFillColor(ink)
ctx.fill(CGRect(x:0,y:0,width:1024,height:318))
for x in [199,635] {
    ctx.fill(CGRect(x:x,y:0,width:190,height:489))
    for slot in 0..<3 { ctx.fill(CGRect(x:x+slot*72,y:485,width:46,height:48)) }
}
ctx.setFillColor(gold)
ctx.fillEllipse(in:CGRect(x:428,y:103,width:168,height:168))
ctx.fill(CGRect(x:428,y:0,width:168,height:187))
for x in [283,719] { ctx.fill(CGRect(x:x,y:357,width:22,height:66)) }
let folder = URL(fileURLWithPath:"Resources/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent("AppIcon.png") as CFURL, "public.png" as CFString, 1,nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!,nil)
precondition(CGImageDestinationFinalize(dest))
let info = #"{"images":[{"filename":"AppIcon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#
try Data(info.utf8).write(to:folder.appendingPathComponent("Contents.json"))
