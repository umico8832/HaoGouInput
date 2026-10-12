import AppKit
import Foundation

let destination=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let root=destination.deletingLastPathComponent().deletingLastPathComponent()
let original=root.appendingPathComponent("private/backup-6.25.1.11973/SogouInput.app/Contents")
try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)

func bitmap(_ width:Int,_ height:Int)->NSBitmapImageRep {
    let result=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:0)!
    precondition(!result.bitmapFormat.contains(.alphaFirst) && !result.bitmapFormat.contains(.alphaNonpremultiplied))
    result.bitmapData!.initialize(repeating:0,count:result.bytesPerRow*height)
    return result
}

func render(_ image:NSImage,_ width:Int,_ height:Int)->NSBitmapImageRep {
    let result=bitmap(width,height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:result)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in:NSRect(x:0,y:0,width:width,height:height),from:.zero,operation:.sourceOver,fraction:1)
    NSGraphicsContext.restoreGraphicsState()
    return result
}

func save(_ image:NSBitmapImageRep,_ url:URL) throws {
    try image.representation(using:.png,properties:[:])!.write(to:url)
}

func image(_ value:NSBitmapImageRep)->NSImage {
    let result=NSImage(size:NSSize(width:value.pixelsWide,height:value.pixelsHigh))
    result.addRepresentation(value)
    return result
}

func pointBounds(_ pixels:[(Int,Int)],_ height:Int)->NSRect {
    precondition(!pixels.isEmpty)
    let xs=pixels.map{$0.0},ys=pixels.map{$0.1}
    let minX=xs.min()!,maxX=xs.max()!,minY=ys.min()!,maxY=ys.max()!
    return NSRect(x:minX,y:height-1-maxY,width:maxX-minX+1,height:maxY-minY+1)
}

func glyphBounds(_ source:NSBitmapImageRep,_ template:Bool)->NSRect {
    let data=source.bitmapData!
    var pixels=[(Int,Int)]()
    for y in 0..<source.pixelsHigh {
        let row=y*source.bytesPerRow
        if template {
            let occupied=(0..<source.pixelsWide).filter{data[row+$0*4+3]>220}
            guard let first=occupied.first,let last=occupied.last,last-first>8 else {continue}
            for x in (first+2)..<(last-1) where data[row+x*4+3]<100 {pixels.append((x,y))}
        } else {
            for x in 0..<source.pixelsWide {
                let i=row+x*4
                if data[i+3]>240 && data[i]>235 && data[i+1]>235 && data[i+2]>235 {pixels.append((x,y))}
            }
        }
    }
    return pointBounds(pixels,source.pixelsHigh)
}

let svg=try String(contentsOf:root.appendingPathComponent("assets/haogou-letter-h.svg"),encoding:.utf8)
let expression=try NSRegularExpression(pattern:"d=\"([^\"]+)\"")
let match=expression.firstMatch(in:svg,range:NSRange(svg.startIndex...,in:svg))!
let pathText=String(svg[Range(match.range(at:1),in:svg)!])
let tokens=try NSRegularExpression(pattern:"[MLCZ]|-?[0-9]+(?:\\.[0-9]+)?").matches(in:pathText,range:NSRange(pathText.startIndex...,in:pathText)).map{String(pathText[Range($0.range,in:pathText)!])}

func letter(_ bounds:NSRect,_ rotation:CGFloat)->NSBezierPath {
    let path=NSBezierPath()
    var index=0
    func nextPoint()->NSPoint {
        let x=Double(tokens[index])!,y=Double(tokens[index+1])!
        index+=2
        return NSPoint(x:x,y:100-y)
    }
    while index<tokens.count {
        let command=tokens[index];index+=1
        switch command {
        case "M":path.move(to:nextPoint())
        case "L":path.line(to:nextPoint())
        case "C":let a=nextPoint(),b=nextPoint(),c=nextPoint();path.curve(to:c,controlPoint1:a,controlPoint2:b)
        case "Z":path.close()
        default:preconditionFailure("Unsupported SVG path command")
        }
    }
    var turn=AffineTransform.identity
    turn.rotate(byDegrees:rotation)
    path.transform(using:turn)
    let box=path.bounds
    let sx=bounds.width/box.width,sy=bounds.height/box.height
    path.transform(using:AffineTransform(m11:sx,m12:0,m21:0,m22:sy,tX:bounds.minX-box.minX*sx,tY:bounds.minY-box.minY*sy))
    return path
}

func colored(_ url:URL,_ shadow:Bool)->NSBitmapImageRep {
    let source=render(NSImage(contentsOf:url)!,1024,1024)
    let result=bitmap(1024,1024)
    let input=source.bitmapData!,output=result.bitmapData!
    var background=[(Double,Double,Double)](repeating:(1,0.45,0.15),count:1024*1024)
    func orange(_ y:Int,_ reverse:Bool)->(Int,(Double,Double,Double))? {
        let order=reverse ? Array((0..<1024).reversed()):Array(0..<1024)
        for x in order {
            let i=y*source.bytesPerRow+x*4
            if input[i+3]<245 {continue}
            let a=Double(input[i+3])
            let r=Double(input[i])/a,g=Double(input[i+1])/a,b=Double(input[i+2])/a
            if r>0.8 && r-g>0.15 && g-b>0.03 {return(x,(r,g,b))}
        }
        return nil
    }
    for y in 0..<1024 {
        let left=orange(y,false),right=orange(y,true)
        for x in 0..<1024 {
            let i=y*source.bytesPerRow+x*4,a=Double(input[i+3])/255
            guard a>0 else {continue}
            let color:(Double,Double,Double)
            if let l=left,let r=right {
                let t=max(0,min(1,Double(x-l.0)/Double(max(1,r.0-l.0))))
                color=(l.1.0+(r.1.0-l.1.0)*t,l.1.1+(r.1.1-l.1.1)*t,l.1.2+(r.1.2-l.1.2)*t)
            } else {color=(Double(input[i])/Double(input[i+3]),Double(input[i+1])/Double(input[i+3]),Double(input[i+2])/Double(input[i+3]))}
            background[y*1024+x]=color
            output[i]=UInt8(max(0,min(255,color.0*a*255)))
            output[i+1]=UInt8(max(0,min(255,color.1*a*255)))
            output[i+2]=UInt8(max(0,min(255,color.2*a*255)))
            output[i+3]=input[i+3]
        }
    }
    var shadowColors=[Int:Int]()
    if shadow {
        for y in 0..<1024 {
            for x in 0..<1024 {
                let i=y*source.bytesPerRow+x*4
                if input[i+3]<245 {continue}
                let expected=background[y*1024+x]
                if expected.1-Double(input[i+1])/255>0.07 && input[i]>230 && input[i+1]<110 && input[i+2]<65 {
                    let key=Int(input[i])<<16|Int(input[i+1])<<8|Int(input[i+2])
                    shadowColors[key,default:0]+=1
                }
            }
        }
    }
    let foreground=letter(glyphBounds(source,false),13)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:result)
    if shadow,let key=shadowColors.max(by:{$0.value<$1.value})?.key {
        NSColor(deviceRed:CGFloat((key>>16)&255)/255,green:CGFloat((key>>8)&255)/255,blue:CGFloat(key&255)/255,alpha:1).setFill()
        let shade=foreground.copy() as! NSBezierPath
        shade.transform(using:AffineTransform(translationByX:0,byY:-20))
        shade.fill()
    }
    NSColor.white.setFill();foreground.fill()
    NSGraphicsContext.restoreGraphicsState()
    for y in 0..<1024 {
        for x in 0..<1024 {
            let i=y*result.bytesPerRow+x*4,newAlpha=Int(input[i+3]),oldAlpha=Int(output[i+3])
            if oldAlpha>0 {
                for channel in 0..<3 {output[i+channel]=UInt8(min(255,Int(output[i+channel])*newAlpha/oldAlpha))}
            }
            output[i+3]=input[i+3]
        }
    }
    return result
}

func monochrome(_ url:URL,_ width:Int,_ height:Int)->NSBitmapImageRep {
    let source=render(NSImage(contentsOf:url)!,512,512)
    let input=source.bitmapData!
    var colors=[Int:Int]()
    for y in 0..<512 {for x in 0..<512 {
        let i=y*source.bytesPerRow+x*4
        if input[i+3]>245 {
            let key=Int(input[i])<<16|Int(input[i+1])<<8|Int(input[i+2])
            colors[key,default:0]+=1
        }
    }}
    let ink=colors.max(by:{$0.value<$1.value})!.key
    let filled=bitmap(512,512),data=filled.bitmapData!
    for y in 0..<512 {
        let row=y*source.bytesPerRow
        let occupied=(0..<512).filter{input[row+$0*4+3]>4}
        guard let first=occupied.first,let last=occupied.last else {continue}
        for x in first...last {
            let i=row+x*4
            data[i+3]=(x-first<=1 || last-x<=1) ? input[i+3]:255
        }
    }
    let mask=bitmap(512,512)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:mask)
    NSColor.white.setFill();letter(glyphBounds(source,true),0).fill()
    NSGraphicsContext.restoreGraphicsState()
    let cut=mask.bitmapData!
    for y in 0..<512 {for x in 0..<512 {
        let i=y*filled.bytesPerRow+x*4
        data[i+3]=UInt8(Int(data[i+3])*(255-Int(cut[i+3]))/255)
        data[i]=UInt8(((ink>>16)&255)*Int(data[i+3])/255)
        data[i+1]=UInt8(((ink>>8)&255)*Int(data[i+3])/255)
        data[i+2]=UInt8((ink&255)*Int(data[i+3])/255)
    }}
    return render(image(filled),width,height)
}

func iconset(_ name:String,_ source:NSBitmapImageRep) throws {
    let directory=destination.appendingPathComponent(name+".iconset",isDirectory:true)
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    for size in [16,32,128,256,512] {for scale in [1,2] {
        let filename="icon_\(size)x\(size)"+(scale==2 ? "@2x":"")+".png"
        try save(render(image(source),size*scale,size*scale),directory.appendingPathComponent(filename))
    }}
}

let appIcon=colored(original.appendingPathComponent("Resources/sogou.icns"),true)
let settingsIcon=colored(original.appendingPathComponent("SogouPreference.app/Contents/Resources/sogou.icns"),false)
let alert=colored(original.appendingPathComponent("SogouPreference.app/Contents/Resources/alert_logo@2x.png"),false)
try iconset("HaoGou",appIcon)
try iconset("HaoGouSettings",settingsIcon)
for filename in ["alert_logo.png","alert_logo@2x.png"] {
    let native=NSBitmapImageRep(data:try Data(contentsOf:original.appendingPathComponent("SogouPreference.app/Contents/Resources/"+filename)))!
    try save(render(image(alert),native.pixelsWide,native.pixelsHigh),destination.appendingPathComponent(filename))
}
for (filename,size) in [("statusIconSogouApp.png",16),("statusIconSogouApp@2x.png",32)] {
    let url=original.appendingPathComponent("SogouPreference.app/Contents/Resources/"+filename)
    let native=NSBitmapImageRep(data:try Data(contentsOf:url))!
    try save(monochrome(url,native.pixelsWide,native.pixelsHigh),destination.appendingPathComponent("HaoGouMark\(size).png"))
}

let menuURL=original.appendingPathComponent("Resources/menubarpinyin.pdf")
let menuImage=NSImage(contentsOf:menuURL)!
let menu=monochrome(menuURL,512,512)
final class MenuMark:NSView {
    let mark:NSImage
    init(_ mark:NSImage,_ size:NSSize) {self.mark=mark;super.init(frame:NSRect(origin:.zero,size:size))}
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    override func draw(_ rect:NSRect) {mark.draw(in:bounds,from:.zero,operation:.sourceOver,fraction:1)}
}
let view=MenuMark(image(menu),menuImage.size)
try view.dataWithPDF(inside:view.bounds).write(to:destination.appendingPathComponent("HaoGouMenu.pdf"))
try save(appIcon,destination.appendingPathComponent("HaoGou-color-preview.png"))
try save(settingsIcon,destination.appendingPathComponent("HaoGou-flat-preview.png"))
try save(menu,destination.appendingPathComponent("HaoGou-template-preview.png"))
print("Original icon silhouettes, colors, glyph bounds and native dimensions retained; S replaced with H.")
