import Foundation
#if os(Windows)
import WinSDK
#endif

/// Reads a whole file that another program may hold open for writing, such as
/// a database a running app keeps. On Windows the file is opened with every
/// share flag, so the owner's write handle doesn't refuse us (and ours never
/// stands in its way); it takes no locks anywhere.
public enum SharedFileRead {
    public static func data(at url: URL, maxSize: Int = 512 << 20) -> Data? {
        #if os(Windows)
        guard let path = try? Win32.path(url) else { return nil }
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, Win32.genericRead, Win32.shareAll, nil, Win32.openExisting,
                        DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != HANDLE(bitPattern: -1) else { return nil }
        defer { _ = CloseHandle(handle) }
        var size = LARGE_INTEGER()
        guard GetFileSizeEx(handle, &size), size.QuadPart >= 0, size.QuadPart <= Int64(maxSize) else { return nil }
        var data = Data(count: Int(size.QuadPart))
        var total = 0
        let complete = data.withUnsafeMutableBytes { buffer -> Bool in
            while total < buffer.count {
                var read: DWORD = 0
                let chunk = DWORD(min(buffer.count - total, 8 << 20))
                guard ReadFile(handle, buffer.baseAddress! + total, chunk, &read, nil) else { return false }
                if read == 0 { break } // shrank while we read: keep what is there
                total += Int(read)
            }
            return true
        }
        guard complete else { return nil }
        return total == data.count ? data : data.prefix(total)
        #else
        // Read, never mapped: a mapping of a file its owner truncates faults.
        guard let data = try? Data(contentsOf: url), data.count <= maxSize else { return nil }
        return data
        #endif
    }
}
