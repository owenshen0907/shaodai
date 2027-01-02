import CryptoKit
import Foundation
import Security

/// 剪贴板历史的密钥。内容落盘前用它加密，库里只有密文；钥匙串里放的是 `data` 这 32 个字节。
///
/// 防的是库文件被拷走、进了备份或同步盘之后被人打开；防不了以用户身份运行、又拿得到钥匙串的程序。
public struct HistoryKey: Sendable, Equatable {
    public static let byteCount = 32
    /// 大的内容切成这么大一块一块地加密：读的时候可以只解前面几块，也不用一次占两份内存。
    static let chunk = 65536
    /// 每块多出来的：12 字节随机数，16 字节校验。
    static let overhead = 28
    private static let version: UInt8 = 1

    public let data: Data
    private let content: SymmetricKey
    private let marks: SymmetricKey

    /// 长度不对的不认，宁可报错也不拿半截密钥去加密。
    public init?(_ data: Data) {
        guard data.count == Self.byteCount else { return nil }
        self.data = data
        // 加密和做记号各用各的密钥，都从同一把推出来。
        let root = SymmetricKey(data: data)
        content = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, info: Data("shaodai.history.content.v1".utf8), outputByteCount: 32)
        marks = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, info: Data("shaodai.history.marks.v1".utf8), outputByteCount: 32)
    }

    public static func random() -> HistoryKey {
        HistoryKey(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })!
    }

    public static func == (a: HistoryKey, b: HistoryKey) -> Bool { a.data == b.data }

    // MARK: 记号

    /// 去重用的记号。库里不放内容本身的哈希：拿到库文件的人可以用它验证猜的对不对，短的内容（验证码、手机号）一试就出来。
    /// 带上密钥之后，同样的内容记号还是一样，没有密钥的人什么都比不出来。
    func mark(_ value: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(("mark|" + value).utf8), using: marks))
    }

    /// 存在库里，用来认这把密钥是不是这份历史的。看不出密钥本身。
    var check: Data { Data(HMAC<SHA256>.authenticationCode(for: Data("check".utf8), using: marks)) }

    // MARK: 加密

    /// 加密后有多长。明文多长是看得出来的，这一点挡不住。
    static func sealedCount(_ plain: Int) -> Int { 1 + plain + max(1, (plain + chunk - 1) / chunk) * overhead }

    /// 这么长的密文一共几块、明文多长。长度对不上的是坏的。
    static func layout(_ sealed: Int) -> (chunks: Int, plain: Int)? {
        let body = sealed - 1, whole = chunk + overhead
        guard body >= overhead else { return nil }
        let full = body / whole, rest = body % whole
        if rest == 0 { return (full, full * chunk) }
        guard rest > overhead || full == 0 else { return nil }
        return (full + 1, full * chunk + rest - overhead)
    }

    /// 每一块都记着自己属于谁、是第几块、是不是最后一块：换到别的条目上、调换次序、截掉后面，都解不开。
    private static func label(_ context: String, _ index: Int, isLast: Bool) -> Data {
        var label = Data([version]) + Data(context.utf8) + Data([0])
        withUnsafeBytes(of: UInt32(index).bigEndian) { label.append(contentsOf: $0) }
        label.append(isLast ? 1 : 0)
        return label
    }

    /// `context` 写明这是哪一条的哪一项，解的时候要一字不差。
    func seal(_ plain: Data, context: String) throws -> Data {
        let chunks = max(1, (plain.count + Self.chunk - 1) / Self.chunk)
        return try Pages.make(count: Self.sealedCount(plain.count)) { output in
            output[0] = Self.version
            var offset = 1
            for index in 0..<chunks {
                let start = plain.startIndex + index * Self.chunk, end = min(start + Self.chunk, plain.endIndex)
                guard let box = try AES.GCM.seal(plain[start..<end], using: content, authenticating: Self.label(context, index, isLast: index == chunks - 1)).combined else { throw Self.unreadable }
                box.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: output[offset..<offset + box.count]))
                offset += box.count
            }
        }
    }

    func open(_ sealed: Data, context: String) throws -> Data {
        // 只有一块的（绝大多数条目）直接解，省掉先要一块地方再抄一遍。搜索时每一条都要走这里。
        guard sealed.count > 1 + Self.chunk + Self.overhead else {
            guard sealed.count >= 1 + Self.overhead, sealed.first == Self.version else { throw Self.unreadable }
            return try open(chunk: sealed.dropFirst(), index: 0, of: 1, context: context)
        }
        return try open(sealed, total: sealed.count, context: context)
    }

    /// `sealed` 可以只是密文开头的一段，`total` 是整段密文多长。只解完整的那几块，返回它们的明文。
    func open(_ sealed: Data, total: Int, context: String) throws -> Data {
        guard sealed.count <= total else { throw Self.unreadable }
        return try open(total: total, available: sealed.count, context: context) { sealed[sealed.startIndex + $0.lowerBound..<sealed.startIndex + $0.upperBound] }
    }

    /// 密文不用整个在手上：要哪一段，问 `read` 要。大的内容这样一块块解，内存里只多一块。
    func open(total: Int, available: Int? = nil, context: String, read: (Range<Int>) throws -> Data) throws -> Data {
        let available = available ?? total, whole = Self.chunk + Self.overhead
        guard available >= 1, try read(0..<1).first == Self.version, let layout = Self.layout(total) else { throw Self.unreadable }
        let present = available == total ? layout.chunks : (available - 1) / whole
        let count = present == layout.chunks ? layout.plain : present * Self.chunk
        return try Pages.make(count: count) { output in
            var offset = 0
            for index in 0..<present {
                let piece = try open(chunk: read(Self.range(ofChunk: index, total: total)), index: index, of: layout.chunks, context: context)
                guard offset + piece.count <= count else { throw Self.unreadable }
                piece.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: output[offset..<offset + piece.count]))
                offset += piece.count
            }
            guard offset == count else { throw Self.unreadable }
        }
    }

    /// 解其中一块。`bytes` 是这一块的密文，连随机数和校验。
    func open(chunk bytes: Data, index: Int, of chunks: Int, context: String) throws -> Data {
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: content, authenticating: Self.label(context, index, isLast: index == chunks - 1))
        } catch { throw Self.unreadable }
    }

    /// 第几块在密文里的位置。
    static func range(ofChunk index: Int, total: Int) -> Range<Int> {
        let start = 1 + index * (chunk + overhead)
        return start..<min(start + chunk + overhead, total)
    }

    /// 不说是哪一条、里面是什么。
    static let unreadable = StoreError(description: "这一条解不开：密钥不对，或者库里的内容被改过")
}

/// 大块数据直接向系统要内存页，用完当场归还；走普通分配的话，释放后分配器还留着，看几张截图就多占几十兆。
enum Pages {
    static let threshold = 256 * 1024

    static func make(count: Int, _ fill: (UnsafeMutableRawBufferPointer) throws -> Void) throws -> Data {
        guard count >= threshold else {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { try fill($0) }
            return data
        }
        guard let pages = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), pages != MAP_FAILED else { throw StoreError(description: "内存不够，读不出这条内容") }
        do { try fill(UnsafeMutableRawBufferPointer(start: pages, count: count)) } catch {
            munmap(pages, count)
            throw error
        }
        return Data(bytesNoCopy: pages, count: count, deallocator: .unmap)
    }
}

/// 密钥从哪里来。正式用的在钥匙串里；测试、预览和示例数据各给各的，不碰真实的钥匙串。
public struct HistoryKeySource: Sendable {
    /// 现成的那一把。没有就是 nil；有但拿不到（被拒绝、钥匙串锁着、存的东西坏了）要抛错，不能当成没有。
    public var read: @Sendable () throws -> HistoryKey?
    /// 存一把新的，只在确实没有时调用。不覆盖已有的。
    public var create: @Sendable () throws -> HistoryKey

    public init(read: @escaping @Sendable () throws -> HistoryKey?, create: @escaping @Sendable () throws -> HistoryKey) {
        self.read = read
        self.create = create
    }

    /// 只读：有就用，没有也不新建。给命令行用，它不该有办法自己弄出一把密钥。
    public var readOnly: HistoryKeySource {
        HistoryKeySource(read: read) { throw StoreError(description: "这里不能新建历史的密钥") }
    }

    public static func fixed(_ key: HistoryKey) -> HistoryKeySource { HistoryKeySource(read: { key }, create: { key }) }

    /// 密钥放在一个文件里。只给测试、预览和示例数据用：钥匙和锁放在一起，什么都防不住。
    public static func file(_ url: URL) -> HistoryKeySource {
        HistoryKeySource(read: {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            guard let key = HistoryKey(try Data(contentsOf: url)) else { throw StoreError(description: "示例密钥的文件坏了") }
            return key
        }, create: {
            let key = HistoryKey.random()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 已经有了就不覆盖。
            try key.data.write(to: url, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return key
        })
    }

    /// 示例数据的密钥就放在数据旁边。
    public static func sample(in directory: URL) -> HistoryKeySource { file(directory.appendingPathComponent("sample.key")) }
}

/// 钥匙串里的两条。应用用第一条；第二条是同一把密钥的另一份，只在用户打开「给别的软件看」时才有，命令行只认它。
/// 开关关着时第二条不存在：别的程序就算把设置里的开关改了，命令行也没有密钥可用。
public enum HistoryKeychain {
    public static let service = "com.owen.shaodai.history", shareService = "com.owen.shaodai.history.share", account = "key"

    /// 应用自己用的。
    public static let app = HistoryKeySource(read: { try read(service) }, create: {
        let key = HistoryKey.random()
        try add(key, service, label: "捎带：剪贴板历史的密钥")
        return key
    })

    /// 命令行用的，只读。第一次读时系统可能会问用户要不要允许。
    public static let shared = HistoryKeySource(read: { try read(shareService) }, create: { throw StoreError(description: "这里不能新建历史的密钥") })

    /// 给命令行一份。已经有的换成这一把。
    public static func share(_ key: HistoryKey) throws {
        let status = SecItemUpdate(query(shareService) as CFDictionary, [kSecValueData: key.data] as CFDictionary)
        if status == errSecItemNotFound { return try add(key, shareService, label: "捎带：给别的软件看剪贴板历史") }
        guard status == errSecSuccess else { throw failure(status) }
    }

    /// 收回给命令行的那一份。本来就没有也算成功。
    @discardableResult
    public static func unshare() -> Bool { [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(shareService) as CFDictionary)) }

    /// 给命令行的那一份在不在。只看有没有，不取内容，系统不会弹窗问。
    public static var isShared: Bool {
        var search = query(shareService), result: CFTypeRef?
        search[kSecReturnAttributes] = true
        return SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess
    }

    private static func query(_ service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    private static func read(_ service: String) throws -> HistoryKey? {
        var search = query(service), result: CFTypeRef?
        search[kSecReturnData] = true
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw failure(status) }
        // 条目在，但里面不是一把完整的密钥：不能当成没有，否则会另建一把，把原来的盖掉。
        guard let data = result as? Data, let key = HistoryKey(data) else { throw StoreError(description: "钥匙串里历史的密钥坏了") }
        return key
    }

    private static func add(_ key: HistoryKey, _ service: String, label: String) throws {
        var item = query(service)
        item[kSecValueData] = key.data
        item[kSecAttrLabel] = label
        // 不写「仅限本机」：密钥要能跟着钥匙串一起进备份、搬到新电脑，否则备份里的历史恢复出来也解不开。不同步到 iCloud。
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status) }
    }

    /// 只带系统给的状态码。
    private static func failure(_ status: OSStatus) -> StoreError {
        StoreError(description: "钥匙串没有给出历史的密钥（\(status)）。可能是钥匙串锁着，或者系统询问时点了拒绝")
    }
}
