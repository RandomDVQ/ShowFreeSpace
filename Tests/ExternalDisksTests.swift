import Foundation

@main
struct ExternalDisksTests {
    static func main() {
        let external: [ExternalDisks.Record] = [
            ["DeviceIdentifier":"disk10","Partitions":[["DeviceIdentifier":"disk10s1","VolumeName":"Photo","MountPoint":"/Volumes/Photo"]]],
            ["DeviceIdentifier":"disk2","Partitions":[["DeviceIdentifier":"disk2s1","Content":"EFI","VolumeName":"EFI"],["DeviceIdentifier":"disk2s2","Content":"Apple_APFS"]]],
            ["DeviceIdentifier":"disk4","Partitions":[["DeviceIdentifier":"disk4s1","VolumeName":"Archive","MountPoint":"/Volumes/Archive"]]],
            ["DeviceIdentifier":"disk3","Partitions":[]],
            ["DeviceIdentifier":"disk3s1"]
        ]
        let all: [ExternalDisks.Record] = [
            ["DeviceIdentifier":"disk12","APFSPhysicalStores":[["DeviceIdentifier":"disk2s2"]],"APFSVolumes":[
                ["VolumeName":"Work","MountPoint":"/Volumes/Work"],["VolumeName":"Backup","MountPoint":"/Volumes/Backup"]]],
            ["DeviceIdentifier":"disk9","APFSPhysicalStores":[["DeviceIdentifier":"disk0s2"]],"APFSVolumes":[["VolumeName":"Macintosh HD","MountPoint":"/"]]],
            ["DeviceIdentifier":"disk13","APFSPhysicalStores":[["DeviceIdentifier":"disk2s2"],["DeviceIdentifier":"disk0s2"]],"APFSVolumes":[["VolumeName":"Mixed","MountPoint":"/Volumes/Mixed"]]]
        ]
        let disks = ExternalDisks.parse(external:external, all:all) { id in
            guard id != "disk3", let n = ExternalDisks.wholeNumber(id) else { return nil }
            return (UInt64(n+100), "Media")
        }
        precondition(disks.map(\.identifier) == ["disk2","disk4","disk10"])
        precondition(disks[0].mountPoints == ["/Volumes/Work","/Volumes/Backup"])
        precondition(disks.map(\.name) == ["Work / Backup","Archive","Photo"])
        precondition(ExternalDisks.parse(external: [], all: all, media: { _ in (1,"x") }).isEmpty)
        var state = ExternalDiskMenuState()
        state.update(disks)
        precondition(state.title(for: disks[0]) == "Отключить диск Work / Backup")
        precondition(state.begin(disks[0]))
        precondition(!state.begin(disks[0]))
        precondition(state.ejecting[disks[0].registryID] != nil)
        state.update(Array(disks.dropFirst()))
        precondition(state.rows.count == 3)
        state.finish(disks[0], success:true)
        precondition(state.rows == Array(disks.dropFirst()))
        precondition(state.begin(disks[1]))
        state.finish(disks[1], success:false)
        precondition(state.rows.contains(disks[1]) && state.ejecting.isEmpty)
        let (pid,name) = ExternalDisks.blocker("Volume Photo on disk10s1 failed to unmount: dissented by PID 789 (/Applications/Yandex Disk.app/Contents/MacOS/Yandex Disk)")
        precondition(pid == 789 && name?.hasSuffix("Yandex Disk") == true)
        precondition(ExternalDisks.blocker("Disk could not be ejected").0 == nil)
        let holders = ExternalDisks.parseHolders("p12\ncFinder\np23\ncYandex Disk\n")
        precondition(holders.map(\.pid) == [12,23] && holders.map(\.name) == ["Finder","Yandex Disk"])
        precondition(ExternalDisks.wholeNumber("disk0s2") == nil)
        let first = EjectionTiming.updatedAverage(previous: nil, duration: 60)
        let second = EjectionTiming.updatedAverage(previous: first, duration: 40)
        let third = EjectionTiming.updatedAverage(previous: second, duration: 20)
        precondition(first == 60 && second == 50 && third == 35)
        precondition(EjectionTiming.updatedAverage(previous: second, duration: -1) == 50)
        precondition(EjectionTiming.valid(Double.infinity) == nil)
        var timed = ExternalDiskMenuState()
        timed.update(disks)
        precondition(timed.toolTip(for: disks[0]) == "Безопасно извлечь накопитель «Work / Backup».")
        precondition(timed.begin(disks[0], now: 100, estimate: nil))
        precondition(timed.toolTip(for: disks[0]).hasPrefix("Идёт безопасное извлечение"))
        precondition(timed.title(for: disks[0], now: 104) == "Отключение Work / Backup (первый замер)")
        precondition(timed.finish(disks[0], success: true, now: 160) == 60)
        precondition(timed.rows == Array(disks.dropFirst()))
        precondition(timed.begin(disks[1], now: 200, estimate: first))
        precondition(timed.title(for: disks[1], now: 205) == "Отключение Archive (осталось ~55 с)")
        precondition(timed.title(for: disks[1], now: 210) == "Отключение Archive (осталось ~50 с)")
        precondition(timed.title(for: disks[1], now: 211) == "Отключение Archive (осталось ~49 с)")
        precondition(timed.title(for: disks[1], now: 260) == "Отключение Archive (дольше обычного)")
        precondition(timed.begin(disks[2], now: 210, estimate: second))
        precondition(timed.title(for: disks[2], now: 211) == "Отключение Photo (осталось ~49 с)")
        precondition(timed.finish(disks[1], success: false, now: 270) == nil)
        precondition(timed.title(for: disks[1]) == "Отключить диск Archive")
        precondition(timed.finish(disks[2], success: true, now: 250) == 40)
        print("OK: 60 + 40 → 50; live countdown, no history, no failure samples, independent timers")
        var visibility = ExternalDiskMenuState()
        let mounted = disks[2]
        var afterEject = mounted
        afterEject.mountPoints = []
        visibility.update([mounted])
        precondition(visibility.rows == [mounted])
        precondition(visibility.begin(mounted, now: 100))
        visibility.update([afterEject]) // unmount event arrives during eject
        precondition(visibility.rows == [mounted])
        visibility.finish(mounted, success: true, now: 101)
        visibility.update([afterEject]) // USB bridge still listed by diskutil
        precondition(visibility.rows.isEmpty && !visibility.begin(afterEject))
        var freshLaunch = ExternalDiskMenuState()
        freshLaunch.update([afterEject])
        precondition(freshLaunch.rows.isEmpty)
        visibility.update([mounted]) // remount/reconnect
        precondition(visibility.rows == [mounted])
        precondition(visibility.begin(mounted, now: 200))
        visibility.update([afterEject])
        visibility.finish(mounted, success: false, now: 201)
        visibility.update([afterEject])
        precondition(visibility.rows == [mounted]) // partial unmount; retry allowed
        precondition(visibility.begin(mounted, now: 202))
        visibility.finish(mounted, success: true, now: 203)
        visibility.update([afterEject])
        precondition(visibility.rows.isEmpty)
        print("OK: ejected USB bridge hidden, restart/remount behavior, failed partial unmount retriable")
        print("OK: physical disk order, APFS mapping, busy PID, independent pending/success/failure")
    }
}
