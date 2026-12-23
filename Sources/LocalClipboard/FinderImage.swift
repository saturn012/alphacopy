import Foundation
import Darwin
import ImageIO
import ClipboardCore

extension Array where Element == URL {
    var onlyFile: URL? { count == 1 ? first : nil }
}

// Synchronous read of the one file explicitly placed on the pasteboard. Never enumerate a directory.
enum FinderImage {
    static let ext: [String:RasterType] = ["png":.png,"jpg":.jpeg,"jpeg":.jpeg,"tiff":.tiff,"tif":.tiff,"heic":.heic,"webp":.webp]
    static func localMount(_ path: String) -> Bool {
        var table: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&table, MNT_NOWAIT)
        guard n > 0, let table else { return false }
        var match = "", allowed = false
        for var row in UnsafeBufferPointer(start:table,count:Int(n)) {
            let mount = withUnsafeBytes(of:&row.f_mntonname) { String(cString:$0.baseAddress!.assumingMemoryBound(to:CChar.self)) }
            let fs = withUnsafeBytes(of:&row.f_fstypename) { String(cString:$0.baseAddress!.assumingMemoryBound(to:CChar.self)) }
            guard (mount == "/" || path == mount || path.hasPrefix(mount+"/")), mount.count > match.count else { continue }
            match = mount
            allowed = (row.f_flags & UInt32(MNT_LOCAL)) != 0 && ["apfs","hfs","exfat","msdos"].contains(fs)
        }
        return allowed
    }
    static func eligible(_ url: URL) -> Bool {
        guard url.isFileURL, let c=URLComponents(url:url,resolvingAgainstBaseURL:false),
              (c.host ?? "").isEmpty || c.host == "localhost", c.user == nil, c.password == nil, c.port == nil,
              c.query == nil, c.fragment == nil, ext[url.pathExtension.lowercased()] != nil else {return false}
        let path=url.path
        guard path.hasPrefix("/"), !path.utf8.contains(0), !path.split(separator:"/").contains(where:{$0.hasPrefix(".")}),
              !path.hasPrefix("/net/"), !path.hasPrefix("/Network/"), !path.hasPrefix("/automount/"),
              !path.hasPrefix("/private/var/automount/"), localMount(path) else {return false}
        return true
    }
    static func stamp(_ s: stat) -> String {
        "\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec)"
    }
    static func snapshot(_ fd: Int32) -> stat? {
        var s=stat(), fs=statfs()
        guard fstat(fd,&s)==0, (s.st_mode & S_IFMT) == S_IFREG,
              (s.st_flags & UInt32(SF_DATALESS)) == 0, fstatfs(fd,&fs)==0,
              (fs.f_flags & UInt32(MNT_LOCAL)) != 0 else {return nil}
        return s
    }
    static func info(_ url:URL) -> stat? {
        guard eligible(url) else { return nil }
        let fd=open(url.path,O_EVTONLY|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK)
        guard fd >= 0 else {return nil}; defer { close(fd) }
        return snapshot(fd)
    }
    static func current(_ file:LocalFileClip)->Bool {
        info(file.url).map { stamp($0)==file.version } ?? false
    }
    static func capture(_ url:URL)->BoardRead {
        guard let type=ext[url.pathExtension.lowercased()] else {return .skip}
        guard let s=info(url) else {return .imageSkipped(.fileUnavailable)}
        guard s.st_size>0, s.st_size<=History.historyBudget else {return .imageSkipped(.bytes)}
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK)
        guard fd>=0 else {return .imageSkipped(.fileUnavailable)}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        guard let before=snapshot(fd), stamp(before)==stamp(s),
              let data=try? handle.read(upToCount:Int(s.st_size)), data.count==Int(s.st_size),
              let after=snapshot(fd), stamp(after)==stamp(s) else {return .imageSkipped(.fileUnavailable)}
        guard let src=CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetType(src) as String? == type.rawValue, CGImageSourceGetStatus(src) == .statusComplete, CGImageSourceGetCount(src)==1,
              let meta=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let w=meta[kCGImagePropertyPixelWidth] as? Int, let h=meta[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(w), (1...8192).contains(h), w*h<=25_000_000,
              let bitmap=RasterThumbnail.make(data) else {return .imageSkipped(.formatOrDimensions)}
        let bytes=NSMutableData()
        guard let dst=CGImageDestinationCreateWithData(bytes,"public.png" as CFString,1,nil) else {return .imageSkipped(.formatOrDimensions)}
        CGImageDestinationAddImage(dst,bitmap,nil)
        guard CGImageDestinationFinalize(dst) else {return .imageSkipped(.formatOrDimensions)}
        return .file(.init(url:url,version:stamp(s),preview:.init(type:.png,data:bytes as Data,width:w,height:h)))
    }
}
