// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AMSMB2
import Foundation

extension SMBNAS {
    /// See `WriteCheck`. `folder` is relative to the share.
    func checkWritable(folder: String) async throws {
        let probe = WriteCheck.Probe()
        let path = NASPath.join(folder, probe.name)
        do {
            try await perform { try await $0.write(data: probe.contents, toPath: path, progress: nil) }
        } catch let error as UploadProblem.NotConnected {
            throw error
        } catch {
            throw WriteCheck.Failed(step: .write, underlying: error)
        }
        let readBack: Data
        do {
            readBack = try await perform { try await $0.contents(atPath: path, range: Range<UInt64>?.none, progress: nil) }
        } catch {
            try? await perform { try await $0.removeFile(atPath: path) }
            throw WriteCheck.Failed(step: .readBack, underlying: error)
        }
        do {
            try await perform { try await $0.removeFile(atPath: path) }
        } catch {
            throw WriteCheck.Failed(step: .delete, underlying: error)
        }
        guard readBack == probe.contents else { throw WriteCheck.Failed(step: .readBack, underlying: nil) }
        ActivityLog.note("nas", "Checked that \(folder.isEmpty ? share : "\(share)/\(folder)") can be written to")
    }
}
