import FlutterMacOS
import Foundation
import IOKit
import IOKit.usb

/// 通过 IOKit 直接与 USB 连接的安卓设备（adbd / fastboot）收发数据。
///
/// Mac App Store 版不打包 adb / fastboot 可执行文件，ADB 与 fastboot 协议由 Dart 在进程内实现
/// （lib/adb、lib/fastboot），这里只负责 USB 传输层：
///   - `list`：列出 ADB（protocol 1）或 fastboot（protocol 3）接口
///   - `open`：独占打开接口，开始在后台读取，读到的数据通过事件通道发给 Dart
///   - `write`：同步写入一段数据（写完后才返回，便于 Dart 控制大文件的内存占用）
///   - `close`：关闭接口
/// 使用 IOUSBLib 的 IOUSBInterfaceInterface（与 adb 自身的 macOS 实现相同）：App 沙盒的
/// com.apple.security.device.usb 只允许打开 IOUSBInterfaceUserClientV3，不允许 IOUSBHost 框架的接口。
/// 与 lib/usb/usb_transport.dart 对应。
final class UsbTransport: NSObject, FlutterStreamHandler {
  private static let interfaceClass = 0xff
  private static let interfaceSubclass = 0x42
  static let adbProtocol = 0x01
  static let fastbootProtocol = 0x03

  private var eventSink: FlutterEventSink?
  private var connections: [Int: UsbConnection] = [:]
  private var nextHandle = 1

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    let methods = FlutterMethodChannel(name: "wearbox/usb", binaryMessenger: messenger)
    methods.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    let events = FlutterEventChannel(name: "wearbox/usb/events", binaryMessenger: messenger)
    events.setStreamHandler(self)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  private func emit(_ event: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?(event)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "list":
      let proto = args["protocol"] as? Int ?? Self.adbProtocol
      result(Self.listInterfaces(protocol: proto))
    case "open":
      guard let id = (args["id"] as? NSNumber)?.uint64Value else {
        result(FlutterError(code: "args", message: "missing id", details: nil))
        return
      }
      let proto = args["protocol"] as? Int ?? Self.adbProtocol
      let handle = nextHandle
      nextHandle += 1
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let connection = try UsbConnection(
            registryID: id, protocol: proto, handle: handle,
            onData: { [weak self] data in
              self?.emit(["handle": handle, "data": FlutterStandardTypedData(bytes: data)])
            },
            onClosed: { [weak self] error in
              DispatchQueue.main.async {
                self?.connections.removeValue(forKey: handle)
                self?.eventSink?(["handle": handle, "closed": true, "error": error ?? ""])
              }
            })
          DispatchQueue.main.async {
            self.connections[handle] = connection
            connection.startReading()
            result(handle)
          }
        } catch let error as UsbError {
          NSLog("WearBoxUSB open failed: %@ %@", error.code, error.message)
          DispatchQueue.main.async {
            result(FlutterError(code: error.code, message: error.message, details: nil))
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "open", message: error.localizedDescription, details: nil))
          }
        }
      }
    case "write":
      guard let handle = args["handle"] as? Int, let connection = connections[handle],
        let data = args["data"] as? FlutterStandardTypedData
      else {
        result(FlutterError(code: "closed", message: "USB connection is closed", details: nil))
        return
      }
      connection.write(data.data) { error in
        DispatchQueue.main.async {
          if let error = error {
            result(FlutterError(code: "write", message: error, details: nil))
          } else {
            result(nil)
          }
        }
      }
    case "close":
      if let handle = args["handle"] as? Int, let connection = connections.removeValue(forKey: handle)
      {
        connection.close()
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// 应用退出时释放所有接口
  func closeAll() {
    for connection in connections.values {
      connection.close()
    }
    connections.removeAll()
  }

  private static func intProperty(_ service: io_service_t, _ key: String) -> Int {
    (IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue()
      as? NSNumber)?.intValue ?? -1
  }

  /// 遍历所有 USB 接口，按接口类 / 子类 / 协议筛选。
  /// 厂商自定义类（0xff）的接口不能只用类、子类、协议做 IOKit 匹配（USB 匹配规则要求同时指定 idVendor），
  /// 所以这里手动筛选
  private static func forEachInterface(
    protocol proto: Int, _ body: (io_service_t, UInt64) -> Bool
  ) {
    var iterator: io_iterator_t = 0
    guard
      IOServiceGetMatchingServices(
        kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &iterator) == KERN_SUCCESS
    else { return }
    defer { IOObjectRelease(iterator) }
    while case let service = IOIteratorNext(iterator), service != 0 {
      defer { IOObjectRelease(service) }
      guard intProperty(service, "bInterfaceClass") == interfaceClass,
        intProperty(service, "bInterfaceSubClass") == interfaceSubclass,
        intProperty(service, "bInterfaceProtocol") == proto
      else { continue }
      var id: UInt64 = 0
      IORegistryEntryGetRegistryEntryID(service, &id)
      if !body(service, id) {
        return
      }
    }
  }

  private static func listInterfaces(protocol proto: Int) -> [[String: Any]] {
    var devices: [[String: Any]] = []
    forEachInterface(protocol: proto) { service, id in
      devices.append([
        "id": NSNumber(value: id),
        "serial": parentProperty(service, "USB Serial Number") ?? "",
        "product": parentProperty(service, "USB Product Name") ?? "",
      ])
      return true
    }
    return devices
  }

  private static func parentProperty(_ service: io_service_t, _ key: String) -> String? {
    IORegistryEntrySearchCFProperty(
      service, kIOServicePlane, key as CFString, nil,
      IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)) as? String
  }

  /// 返回的 service 需由调用方释放
  fileprivate static func service(registryID: UInt64, protocol proto: Int) -> io_service_t {
    var found: io_service_t = 0
    forEachInterface(protocol: proto) { service, id in
      guard id == registryID else { return true }
      IOObjectRetain(service)
      found = service
      return false
    }
    return found
  }
}

struct UsbError: Error {
  let code: String
  let message: String
}

/// 一个已打开的 ADB / fastboot 接口：一对 bulk 端点
private final class UsbConnection {
  private typealias Interface = IOUSBInterfaceInterface942
  private typealias InterfaceRef = UnsafeMutablePointer<UnsafeMutablePointer<Interface>?>

  /// kIOUSBInterfaceUserClientTypeID / kIOCFPlugInInterfaceID / kIOUSBInterfaceInterfaceID942
  /// （C 宏，Swift 中无法直接使用）
  private static let userClientTypeID = CFUUIDGetConstantUUIDWithBytes(
    nil, 0x2d, 0x97, 0x86, 0xc6, 0x9e, 0xf3, 0x11, 0xd4,
    0xad, 0x51, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)
  private static let plugInInterfaceID = CFUUIDGetConstantUUIDWithBytes(
    nil, 0xc2, 0x44, 0xe8, 0x58, 0x10, 0x9c, 0x11, 0xd4,
    0x91, 0xd4, 0x00, 0x50, 0xe4, 0xc6, 0x42, 0x6f)
  private static let interfaceID = CFUUIDGetConstantUUIDWithBytes(
    nil, 0x87, 0x52, 0x66, 0x3b, 0xc0, 0x7b, 0x4b, 0xae,
    0x95, 0x84, 0x22, 0x03, 0x2f, 0xab, 0x9c, 0x5a)

  private let ref: InterfaceRef
  private let inPipe: UInt8
  private let outPipe: UInt8
  private let outMaxPacketSize: Int
  private let isAdb: Bool
  private let writeQueue: DispatchQueue
  private let readQueue: DispatchQueue
  private let onData: (Data) -> Void
  private let onClosed: (String?) -> Void
  private let lock = NSLock()
  private var closed = false

  private var api: Interface { ref.pointee!.pointee }

  init(
    registryID: UInt64, protocol proto: Int, handle: Int,
    onData: @escaping (Data) -> Void, onClosed: @escaping (String?) -> Void
  ) throws {
    let service = UsbTransport.service(registryID: registryID, protocol: proto)
    guard service != 0 else {
      throw UsbError(code: "gone", message: "USB device is no longer connected")
    }
    defer { IOObjectRelease(service) }

    var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
    var score: Int32 = 0
    let kr = IOCreatePlugInInterfaceForService(
      service, Self.userClientTypeID, Self.plugInInterfaceID, &plugIn, &score)
    guard kr == KERN_SUCCESS, let plugIn = plugIn, let plugInApi = plugIn.pointee?.pointee else {
      throw UsbError(code: "open", message: String(format: "IOCreatePlugInInterfaceForService failed (0x%x)", kr))
    }
    var interfaceRef: InterfaceRef?
    let hr = withUnsafeMutablePointer(to: &interfaceRef) {
      $0.withMemoryRebound(to: Optional<LPVOID>.self, capacity: 1) {
        plugInApi.QueryInterface(plugIn, CFUUIDGetUUIDBytes(Self.interfaceID), $0)
      }
    }
    _ = plugInApi.Release(plugIn)
    guard hr == S_OK, let ref = interfaceRef, let api = ref.pointee?.pointee else {
      throw UsbError(code: "open", message: "QueryInterface failed")
    }

    let openResult = api.USBInterfaceOpen(ref)
    if openResult != kIOReturnSuccess {
      _ = api.Release(ref)
      // kIOReturnExclusiveAccess：已被其他程序（Android File Transfer、adb 等）占用
      if openResult == kIOReturnExclusiveAccess {
        throw UsbError(code: "busy", message: "USB device is in use by another program")
      }
      throw UsbError(code: "open", message: String(format: "USBInterfaceOpen failed (0x%x)", openResult))
    }

    var endpoints: UInt8 = 0
    _ = api.GetNumEndpoints(ref, &endpoints)
    var inPipe: UInt8 = 0
    var outPipe: UInt8 = 0
    var outMaxPacketSize = 512
    if endpoints > 0 {
      for pipe in 1...endpoints {
        var direction: UInt8 = 0
        var number: UInt8 = 0
        var transferType: UInt8 = 0
        var maxPacketSize: UInt16 = 0
        var interval: UInt8 = 0
        guard
          api.GetPipeProperties(
            ref, pipe, &direction, &number, &transferType, &maxPacketSize, &interval)
            == kIOReturnSuccess, transferType == UInt8(kUSBBulk)
        else { continue }
        if direction == UInt8(kUSBIn), inPipe == 0 {
          inPipe = pipe
        } else if direction == UInt8(kUSBOut), outPipe == 0 {
          outPipe = pipe
          outMaxPacketSize = Int(maxPacketSize)
        }
      }
    }
    guard inPipe != 0, outPipe != 0 else {
      _ = api.USBInterfaceClose(ref)
      _ = api.Release(ref)
      throw UsbError(code: "open", message: "USB bulk endpoints not found")
    }

    self.ref = ref
    self.inPipe = inPipe
    self.outPipe = outPipe
    self.outMaxPacketSize = max(outMaxPacketSize, 64)
    self.isAdb = proto == UsbTransport.adbProtocol
    self.writeQueue = DispatchQueue(label: "wearbox.usb.write.\(handle)")
    self.readQueue = DispatchQueue(label: "wearbox.usb.read.\(handle)")
    self.onData = onData
    self.onClosed = onClosed
  }

  private var isClosed: Bool {
    lock.lock()
    defer { lock.unlock() }
    return closed
  }

  func startReading() {
    readQueue.async { [self] in
      do {
        if isAdb {
          try readAdbMessages()
        } else {
          try readPackets()
        }
      } catch {
        finish(error: isClosed ? nil : "\(error)")
      }
    }
  }

  private func read(_ length: Int) throws -> Data {
    guard length > 0 else { return Data() }
    var data = Data(count: length)
    var size = UInt32(length)
    let result = data.withUnsafeMutableBytes {
      api.ReadPipe(ref, inPipe, $0.baseAddress, &size)
    }
    guard result == kIOReturnSuccess else {
      throw UsbError(code: "read", message: String(format: "ReadPipe failed (0x%x)", result))
    }
    return data.prefix(Int(size))
  }

  private func writePipe(_ data: Data) throws {
    let result = data.withUnsafeBytes {
      api.WritePipe(ref, outPipe, UnsafeMutableRawPointer(mutating: $0.baseAddress), UInt32(data.count))
    }
    guard result == kIOReturnSuccess else {
      throw UsbError(code: "write", message: String(format: "WritePipe failed (0x%x)", result))
    }
  }

  /// 与 adb 自身的 USB 实现一致：先读 24 字节消息头，再按头部中的长度精确读取负载
  private func readAdbMessages() throws {
    while !isClosed {
      var message = try read(24)
      if message.isEmpty {
        continue
      }
      guard message.count == 24 else {
        throw UsbError(code: "protocol", message: "short ADB header")
      }
      let length = message.withUnsafeBytes {
        Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)))
      }
      var remaining = length
      while remaining > 0 {
        let chunk = try read(remaining)
        message.append(chunk)
        remaining -= chunk.count
      }
      onData(message)
    }
  }

  /// fastboot：每个应答都是一个独立的 USB 传输
  private func readPackets() throws {
    while !isClosed {
      let packet = try read(64 * 1024)
      if !packet.isEmpty {
        onData(packet)
      }
    }
  }

  func write(_ data: Data, completion: @escaping (String?) -> Void) {
    writeQueue.async { [self] in
      if isClosed {
        completion("USB connection is closed")
        return
      }
      do {
        try writePipe(data)
        // ADB：长度恰为最大包长整数倍时补发零长度包，标记传输结束（与 adb 的 macOS 实现一致）
        if isAdb && !data.isEmpty && data.count % outMaxPacketSize == 0 {
          try writePipe(Data())
        }
        completion(nil)
      } catch {
        let message = "\(error)"
        completion(message)
        finish(error: message)
      }
    }
  }

  func close() {
    finish(error: nil)
  }

  private func finish(error: String?) {
    lock.lock()
    if closed {
      lock.unlock()
      return
    }
    closed = true
    lock.unlock()
    // 中止阻塞中的 ReadPipe，读线程退出后再关闭接口
    _ = api.AbortPipe(ref, inPipe)
    _ = api.AbortPipe(ref, outPipe)
    readQueue.async { [ref, api] in
      _ = api.USBInterfaceClose(ref)
      _ = api.Release(ref)
    }
    onClosed(error)
  }
}
