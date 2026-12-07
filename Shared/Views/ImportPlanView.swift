import SwiftUI

/// A quick look at what Import will do, shown before anything happens.
struct ImportPlanView: View {
    let plan: ImportPlan
    let confirm: () -> Void

    @Environment(\.dismiss) private var dismiss
    #if TEST_MODE
    @AppStorage(TestCleaner.keepsKey) private var keepsTestFiles = false
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            // With large text, the summary can be taller than the screen.
            ScrollView { summary }
                .scrollBounceBehavior(.basedOnSize)
            #else
            summary
            #endif
            buttons
        }
        // Grows to fit the details rather than cutting them off.
        .frame(width: 440)
        .frame(minHeight: 470)
    }

    private var summary: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(systemName: "sdcard.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                    .padding(.bottom, 4)
                Text(plan.shots == 0 ? "Set aside rejects" : "Import \(plan.shots) \(plan.shots == 1 ? "shot" : "shots")")
                    .font(.title2.weight(.semibold))
                Text(plan.shots == 0 ? "Nothing is selected to import" : "\(plan.importBytes.formatted(.byteCount(style: .file))) to \(plan.destination.name.isEmpty && plan.destination.kind == .smb ? "your NAS" : plan.destination.phrase)\(plan.destination.throughNote)")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 26)
            .padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 14) {
                if plan.shots > 0 {
                    SummaryRow(icon: "arrow.up.circle.fill", tint: .lake,
                               title: uploadsTo,
                               details: [
                                   plan.destination.layout.summary(example: plan.newestShotDate),
                                   plan.readsCard ? "Uploaded straight from the card and checked" : "Copied to this \(Device.name) and checked first",
                               ])
                    #if TEST_MODE
                    if Sandbox.isTestMode {
                        SummaryRow(icon: "testtube.2", tint: .marigold, title: "Test Mode",
                                   details: [
                                       "Goes to \(plan.destination.testPlace), and nothing else there is touched",
                                       keepsTestFiles ? "Kept until you remove the test files" : "Removed again once it's uploaded and checked",
                                   ] + TestFaults.shared.titles.map { "As set in Settings: \($0.lowercased())" })
                    }
                    #endif
                }
                if PhotosOption.isOn(), plan.shots > 0, plan.photosShots.isEmpty, plan.photosSkipped == 0 {
                    SummaryRow(icon: "photo.badge.plus", tint: .secondary, title: "Nothing marked for Photos", details: [Self.photosHow])
                }
                if !plan.photosShots.isEmpty || plan.photosSkipped > 0 {
                    SummaryRow(icon: "photo.badge.plus", tint: .lake,
                               title: plan.photosShots.isEmpty ? "Nothing added to Photos" : "\(plan.photosShots.count) \(plan.photosShots.count == 1 ? "shot" : "shots") also added to Photos",
                               details: photosDetails)
                }
                if !plan.skipped.isEmpty {
                    SummaryRow(icon: "checkmark.circle.fill", tint: .fern,
                               title: "\(plan.skipped.count) \(plan.skipped.count == 1 ? "file is" : "files are") already \(plan.destination.located)",
                               details: ["Skipped, so nothing is stored twice"])
                }
                if plan.rejectedShots > 0 {
                    SummaryRow(icon: "xmark.bin.fill", tint: .secondary,
                               title: "\(plan.rejectedShots) rejected \(plan.rejectedShots == 1 ? "shot" : "shots") \(plan.readsCard ? "left on the card" : "set aside")",
                               details: rejectDetails)
                }
                if plan.readsCard, plan.hasRoomOnMac, plan.shots > 0 {
                    SummaryRow(icon: "sdcard.fill", tint: .marigold,
                               title: "Keep the card in until it's uploaded",
                               details: cardReadingDetails)
                }
                if !plan.hasRoomOnMac {
                    SummaryRow(icon: "exclamationmark.triangle.fill", tint: .marigold,
                               title: "Not enough space on this \(Device.name)",
                               details: spaceDetails)
                }
                if let problem = plan.destinationProblem {
                    SummaryRow(icon: "xmark.octagon.fill", tint: .red, title: "Can't import to \(plan.destination.phrase)", details: [problem])
                }
                ForEach(warnings, id: \.self) { warning in
                    SummaryRow(icon: "exclamationmark.triangle.fill", tint: .marigold, title: warning)
                }
            }
            .padding(.horizontal, 28)

            Spacer(minLength: 20)

            EraseModePicker(destination: plan.destination, allowsNow: !plan.readsCard)
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
        }
    }

    private var buttons: some View {
        HStack {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(plan.shots == 0 ? "Set Aside" : "Import") {
                dismiss()
                confirm()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.onAccent)
            .disabled(!plan.hasRoomOnMac || plan.destinationProblem != nil || plan.shots == 0 && (plan.rejectedShots == 0 || plan.readsCard))
        }
        .controlSize(.large)
        .padding(20)
        .background(.bar)
    }

    private var uploadsTo: String {
        let destination = plan.destination
        guard destination.kind == .smb else { return "Copies to \(destination.folder?.place ?? destination.phrase)" }
        return destination.importFolder.isEmpty ? "Uploads to the “\(destination.smb.share(testMode: Sandbox.isTestMode))” share" : "Uploads to the “\(destination.importFolder)” folder"
    }

    #if os(macOS)
    static let photosHow = "Press P on a shot in the grid or in full screen to add it to Photos"
    #else
    static let photosHow = "In Select mode, pick shots and tap Add to Photos"
    #endif

    private var photosDetails: [String] {
        var details: [String] = []
        if !plan.photosShots.isEmpty {
            details.append("Once \(plan.photosShots.count == 1 ? "it's" : "they're") \(plan.destination.located)\(plan.photosIncludesRaw ? ", with RAW files paired" : "")")
        }
        #if TEST_MODE
        if Sandbox.isTestMode, !plan.photosShots.isEmpty {
            details.append(TestPhotos.shared.usesRealLibrary ? "Test Mode: to your real Photos library" : "Test Mode: copied to its own folder instead of Photos")
        }
        #endif
        if plan.photosSkipped > 0 {
            details.append("\(plan.photosSkipped) marked \(plan.photosSkipped == 1 ? "shot is" : "shots are") already \(plan.destination.located), so \(plan.photosSkipped == 1 ? "isn't" : "aren't") added")
        }
        return details
    }

    private var rejectDetails: [String] {
        if plan.readsCard {
            return ["There's no room to set them aside on this \(Device.name). They're still marked as rejects when you put the card in again, and erasing the card leaves them on it."]
        }
        var details = ["Kept on this \(Device.name) for \(RejectedBin.keepDays) days in case you change your mind"]
        if plan.rejectsKeptEarlier > 0 {
            details.append("\(plan.rejectsKeptEarlier) of them were already set aside by an earlier import and stay with it")
        }
        return details
    }

    private var cardReadingDetails: [String] {
        let required = plan.macBytesRequired.formatted(.byteCount(style: .file))
        let free = (plan.macFreeBytes ?? 0).formatted(.byteCount(style: .file))
        return [
            "This \(Device.name) has \(free) free, not the \(required) it takes to copy the import here first, so shots are uploaded straight from the card.",
            "Leave the card in until uploading finishes. If it's removed, uploading waits until it's back. The card can only be erased once its shots are uploaded and checked.",
        ]
    }

    private var spaceDetails: [String] {
        let required = (plan.readsCard ? plan.cardReadingBytesRequired : plan.macBytesRequired).formatted(.byteCount(style: .file))
        let free = (plan.macFreeBytes ?? 0).formatted(.byteCount(style: .file))
        if plan.readsCard {
            return ["Copying \(plan.destination.phrase) needs \(required) free on this \(Device.name), including 1 GB to spare. It has \(free)."]
        }
        return [
            "Everything is copied here before it uploads. This import needs \(required) free, including 5 GB to spare. This \(Device.name) has \(free).",
            "Import part of the card at a time: open one of its folders instead of the whole card.",
        ]
    }

    private var warnings: [String] {
        var warnings: [String] = []
        let destination = plan.destination
        if !plan.nasMounted {
            if plan.shots > 0 {
                warnings.append(destination.kind == .smb
                    ? "\(destination.sentenceStart) isn't connected right now. Uploads will start once it is."
                    : "\(destination.sentenceStart) can't be found right now. Copying will start once it's back.")
            }
        } else if !plan.conflicts.isEmpty {
            warnings.append("\(plan.conflicts.count) file names are already used \(destination.located) by other files. These will be saved with a number added.")
        }
        if !plan.hasRoomAtDestination, let free = plan.destinationFreeBytes {
            warnings.append("\(destination.sentenceStart) has only \(free.formatted(.byteCount(style: .file))) free. Uploading stops when it's full, and carries on once there's room.")
        }
        return warnings
    }
}

private struct SummaryRow: View {
    let icon: String
    let tint: Color
    let title: String
    var details: [String] = []

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(details, id: \.self) { detail in
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
