import Darwin
import Foundation

/// Confirms that the lock pathname is the regular file opened for writing by the Git child.
/// A pathname check alone is not authority to release input to an index transaction.
enum GitIndexLockOwnership {
    enum Inspection: Equatable {
        case absent
        case owned
        case notOwned
        case unavailable
    }

    static func inspect(processID: pid_t, lockURL: URL) -> Inspection {
        var lock = stat()
        guard lstat(lockURL.path, &lock) == 0 else {
            return errno == ENOENT ? .absent : .unavailable
        }
        guard lock.st_mode & S_IFMT == S_IFREG, lock.st_nlink == 1 else { return .unavailable }

        let descriptorLimit = 256
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: descriptorLimit)
        let descriptorBytes = descriptors.withUnsafeMutableBytes { buffer in
            proc_pidinfo(
                processID, PROC_PIDLISTFDS, 0, buffer.baseAddress,
                Int32(buffer.count))
        }
        let descriptorSize = MemoryLayout<proc_fdinfo>.stride
        let descriptorCount = Int(descriptorBytes)
        guard descriptorCount > 0, descriptorCount < descriptors.count * descriptorSize,
            descriptorCount % descriptorSize == 0
        else { return .unavailable }

        for descriptor in descriptors.prefix(descriptorCount / descriptorSize)
        where descriptor.proc_fdtype == PROX_FDTYPE_VNODE {
            var vnode = vnode_fdinfo()
            let infoBytes = proc_pidfdinfo(
                processID, descriptor.proc_fd, PROC_PIDFDVNODEINFO, &vnode,
                Int32(MemoryLayout<vnode_fdinfo>.size))
            guard infoBytes == MemoryLayout<vnode_fdinfo>.size else { return .unavailable }
            guard vnode.pfi.fi_openflags & UInt32(FWRITE) != 0 else { continue }
            if vnode.pvi.vi_stat.vst_dev == UInt32(lock.st_dev),
                vnode.pvi.vi_stat.vst_ino == UInt64(lock.st_ino)
            {
                return .owned
            }
        }
        return .notOwned
    }
}
