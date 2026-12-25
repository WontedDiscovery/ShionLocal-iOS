import Darwin
import Foundation
import UIKit

/// Memory / thermal readings for the diagnostics section and for the
/// engine's safety checks. On an 8GB iPhone a single app gets roughly
/// 4.5GB before iOS jetsams it, so these numbers matter.
enum DeviceDiagnostics {
    /// Bytes this process may still allocate before hitting its limit,
    /// as reported by the kernel. 0 if unavailable.
    static var availableMemoryBytes: UInt64 {
        UInt64(os_proc_available_memory())
    }

    /// Physical memory footprint of this process (what jetsam watches).
    static var footprintBytes: UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return info.phys_footprint
    }

    static var physicalMemoryBytes: UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    static func formatted(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }

    static var thermalState: ProcessInfo.ThermalState {
        ProcessInfo.processInfo.thermalState
    }

    static var thermalDescription: String {
        switch thermalState {
        case .nominal: return "正常"
        case .fair: return "微熱"
        case .serious: return "過熱（已降速）"
        case .critical: return "嚴重過熱"
        @unknown default: return "未知"
        }
    }

    /// Rough headroom check before loading a model of `modelBytes`.
    /// mmap means not every weight byte becomes resident, but on iOS the
    /// safe planning number is: footprint after load must stay well under
    /// the per-app limit. We warn when available memory is clearly below
    /// the model size; the user can still proceed.
    static func loadWarning(modelBytes: Int64) -> String? {
        let available = availableMemoryBytes
        guard available > 0 else { return nil }
        if Int64(available) < modelBytes {
            return "目前可用記憶體約 \(formatted(available))，比模型檔案（\(ByteCountFormatter.string(fromByteCount: modelBytes, countStyle: .file))）還少。載入可能失敗或閃退，建議先關閉其他 App 再試。"
        }
        return nil
    }
}
