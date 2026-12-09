import Foundation

/// android.os.Binder and android.os.Messenger for in-process objects (ported from apk-browser-lab, src/system-services-host.js).
/// The VM is one process with no Binder driver: every Binder an app sees is local. attachInterface / queryLocalInterface work
/// (AIDL Stub.asInterface gets the implementation back), transact runs the object's own onTransact, and a Messenger made from a
/// Handler delivers send(Message) to that Handler. A Messenger over a binder of another process cannot exist and fails explicitly.
enum Binders {
    static let BINDER = "Landroid/os/Binder;", IBINDER = "Landroid/os/IBinder;", IINTERFACE = "Landroid/os/IInterface;",
        MESSENGER = "Landroid/os/Messenger;", MESSAGE = "Landroid/os/Message;", HANDLER = "Landroid/os/Handler;",
        PARCEL = "Landroid/os/Parcel;", S = "Ljava/lang/String;"

    final class BinderPeer { var owner: JObject?; var descriptor: String?; var handler: JObject? }
    final class MessengerPeer { var handler: JObject? }

    static func register(_ fw: Framework) {
        fw.define(BINDER, "Ljava/lang/Object;", interfaces: [IBINDER]) { d in
            d.peer = { BinderPeer() }
            func p(_ v: Value) -> BinderPeer? { v.obj?.peer as? BinderPeer }
            d.noop("<init>()V")
            d.m("<init>(\(S))V") { vm, a in p(a[0])?.descriptor = vm.str(a[1]); return .void }
            d.m("attachInterface(\(IINTERFACE)\(S))V") { vm, a in
                p(a[0])?.owner = a[1].obj; p(a[0])?.descriptor = vm.str(a[2]); return .void
            }
            d.m("queryLocalInterface(\(S))\(IINTERFACE)") { vm, a in
                guard let b = p(a[0]), let mine = b.descriptor, mine == vm.str(a[1]) else { return .null }
                return .ref(b.owner)
            }
            d.m("getInterfaceDescriptor()\(S)") { vm, a in vm.jstr(p(a[0])?.descriptor) }
            d.m("pingBinder()Z") { _, _ in .z(true) }
            d.m("isBinderAlive()Z") { _, _ in .z(true) }
            d.m("linkToDeath(Landroid/os/IBinder$DeathRecipient;I)V") { _, _ in .void }
            d.m("unlinkToDeath(Landroid/os/IBinder$DeathRecipient;I)Z") { _, _ in .z(true) }
            d.m("dump(Ljava/io/FileDescriptor;[\(S))V") { _, _ in .void }
            // INTERFACE_TRANSACTION ('_NTF') answers the descriptor, as Binder.onTransact does; other codes are the subclass's
            d.m("onTransact(I\(PARCEL)\(PARCEL)I)Z") { vm, a in
                if a[1].int == 0x5f4e5446, let reply = a[3].obj {
                    try vm.callVirtual(reply, "writeString", "(\(S))V", [vm.jstr(p(a[0])?.descriptor)]); return .z(true)
                }
                return .z(false)
            }
            d.m("transact(I\(PARCEL)\(PARCEL)I)Z") { vm, a in
                if let data = a[2].obj { try vm.callVirtual(data, "setDataPosition", "(I)V", [.i(0)]) }
                let r = try vm.callVirtual(a[0].obj!, "onTransact", "(I\(PARCEL)\(PARCEL)I)Z", [a[1], a[2], a[3], a[4]])
                if let reply = a[3].obj { try vm.callVirtual(reply, "setDataPosition", "(I)V", [.i(0)]) }
                return r
            }
            // one process, one caller: the app itself
            d.s("getCallingUid()I") { vm, _ in try vm.callStatic(vm.cls("Landroid/os/Process;"), "myUid", "()I") }
            d.s("getCallingUidOrThrow()I") { vm, _ in try vm.callStatic(vm.cls("Landroid/os/Process;"), "myUid", "()I") }
            d.s("getCallingPid()I") { _, _ in .i(Int32(getpid())) }
            d.s("getCallingUserHandle()Landroid/os/UserHandle;") { vm, _ in
                try vm.callStatic(vm.cls("Landroid/os/Process;"), "myUserHandle", "()Landroid/os/UserHandle;")
            }
            d.s("clearCallingIdentity()J") { _, _ in .j(0) }
            d.s("restoreCallingIdentity(J)V") { _, _ in .void }
            d.s("flushPendingCommands()V") { _, _ in .void }
            d.s("joinThreadPool()V") { _, _ in .void }
            d.s("isProxy(\(IINTERFACE))Z") { _, _ in .z(false) }
        }
        // Handler.MessengerImpl: the IMessenger binder of a local Messenger (getBinder); Messenger(IBinder) recognises it
        fw.define("Lapknative/MessengerBinder;", BINDER) { d in
            d.m("getInterfaceDescriptor()\(S)") { vm, _ in vm.jstr("android.os.IMessenger") }
        }

        fw.define(MESSENGER, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.peer = { MessengerPeer() }
            func target(_ vm: VM, _ v: Value) throws -> JObject {
                guard let h = (v.obj?.peer as? MessengerPeer)?.handler else {
                    throw try vm.javaException("Ljava/lang/IllegalStateException;", "Messenger used before construction")
                }
                return h
            }
            func binder(_ vm: VM, _ handler: JObject) throws -> JObject {
                let key = "messengerBinder:\(ObjectIdentifier(handler).hashValue)"
                if let b = vm.singletons[key] { return b }
                let b = try vm.new("Lapknative/MessengerBinder;")
                (b.peer as? BinderPeer)?.handler = handler
                (b.peer as? BinderPeer)?.descriptor = "android.os.IMessenger"
                vm.singletons[key] = b
                return b
            }
            d.m("<init>(\(HANDLER))V") { vm, a in
                guard let h = a[1].obj else { throw try vm.npe("handler") }
                (a[0].obj?.peer as? MessengerPeer)?.handler = h; return .void
            }
            d.m("<init>(\(IBINDER))V") { vm, a in
                guard let b = a[1].obj else { throw try vm.npe("target") }
                guard let h = (b.peer as? BinderPeer)?.handler else {
                    throw VMFailure.unimplemented("android.os.Messenger(IBinder) de outro processo (não há driver de Binder)")
                }
                (a[0].obj?.peer as? MessengerPeer)?.handler = h; return .void
            }
            d.m("send(\(MESSAGE))V") { vm, a in
                guard let m = a[1].obj else { throw try vm.npe("message") }
                m.setInt("sendingUid", try vm.callStatic(vm.cls("Landroid/os/Process;"), "myUid", "()I").int)
                _ = try vm.callVirtual(try target(vm, a[0]), "sendMessage", "(\(MESSAGE))Z", [.ref(m)])
                return .void
            }
            d.m("getBinder()\(IBINDER)") { vm, a in .ref(try binder(vm, try target(vm, a[0]))) }
            d.m("describeContents()I") { _, _ in .i(0) }
            d.m("writeToParcel(\(PARCEL)I)V") { vm, a in
                try vm.callVirtual(a[1].obj!, "writeStrongBinder", "(\(IBINDER))V", [.ref(try binder(vm, try target(vm, a[0])))]); return .void
            }
            d.m("equals(Ljava/lang/Object;)Z") { vm, a in
                guard let o = a[1].obj, o.peer is MessengerPeer else { return .z(false) }
                return .z(try target(vm, a[0]) === (try target(vm, a[1])))
            }
            d.m("hashCode()I") { vm, a in .i(Int32(truncatingIfNeeded: ObjectIdentifier(try target(vm, a[0])).hashValue)) }
        }
    }
}

/// android.net.TrafficStats (ported from apk-browser-lab, src/device-state-host.js): per-thread tags are kept (apps set them around
/// network calls); kernel byte counters and socket tagging do not exist, so counters report UNSUPPORTED (-1) as on a kernel without them.
enum TrafficStatsBridge {
    static func register(_ fw: Framework) {
        let T = "Landroid/net/TrafficStats;"
        func slot(_ key: String) -> Int32 { (Thread.current.threadDictionary[key] as? Int32) ?? -1 }
        func set(_ key: String, _ v: Int32) { Thread.current.threadDictionary[key] = v }
        fw.define(T, "Ljava/lang/Object;") { d in
            d.statics = [("UNSUPPORTED", "I")]
            d.staticInit = { _, c in if let f = c.staticFields["UNSUPPORTED"] { c.staticPrims[f.slot] = -1 } }
            d.s("setThreadStatsTag(I)V") { _, a in set("trafficTag", a[0].int); return .void }
            d.s("getThreadStatsTag()I") { _, _ in .i(slot("trafficTag")) }
            d.s("clearThreadStatsTag()V") { _, _ in set("trafficTag", -1); return .void }
            d.s("getAndSetThreadStatsTag(I)I") { _, a in let o = slot("trafficTag"); set("trafficTag", a[0].int); return .i(o) }
            d.s("setThreadStatsUid(I)V") { _, a in set("trafficUid", a[0].int); return .void }
            d.s("getThreadStatsUid()I") { _, _ in .i(slot("trafficUid")) }
            d.s("clearThreadStatsUid()V") { _, _ in set("trafficUid", -1); return .void }
            d.s("incrementOperationCount(I)V") { _, _ in .void }
            d.s("incrementOperationCount(II)V") { _, _ in .void }
            for (n, t) in [("tagSocket", "Ljava/net/Socket;"), ("untagSocket", "Ljava/net/Socket;"), ("tagDatagramSocket", "Ljava/net/DatagramSocket;"),
                           ("untagDatagramSocket", "Ljava/net/DatagramSocket;"), ("tagFileDescriptor", "Ljava/io/FileDescriptor;"),
                           ("untagFileDescriptor", "Ljava/io/FileDescriptor;")] {
                d.s("\(n)(\(t))V") { vm, a in if a[0].obj == nil { throw try vm.npe(n) }; return .void }
            }
            for n in ["getMobileTxPackets", "getMobileRxPackets", "getMobileTxBytes", "getMobileRxBytes", "getMobileTcpRxPackets",
                      "getMobileTcpTxPackets", "getTotalTxPackets", "getTotalRxPackets", "getTotalTxBytes", "getTotalRxBytes"] {
                d.s("\(n)()J") { _, _ in .j(-1) }
            }
            for n in ["getUidTxBytes", "getUidRxBytes", "getUidTxPackets", "getUidRxPackets"] { d.s("\(n)(I)J") { _, _ in .j(-1) } }
            for n in ["getTxBytes", "getRxBytes", "getTxPackets", "getRxPackets"] { d.s("\(n)(Ljava/lang/String;)J") { _, _ in .j(-1) } }
        }
    }
}
