// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Whether the account can write to persistent cloud storage. `unknown`: no answer (offline, timeout, server error);
/// nothing may be cleared or handed back on it.
enum CloudWritable: CaseIterable, Sendable { case yes, no, unknown }

/// Where an original went when it could not be redirected itself: the project and the copy that carries it there.
struct FiledCopy: Codable, Equatable, Sendable {
    var project: RelayProject
    let copyId: UUID
}

/// What the camera page and the watermark call the chosen project.
func captureProjectName(_ project: RelayProject?) -> String { project?.name ?? tr("library.unknownProject") }

/// The capture project a cold start begins with, before any request. The scratch project needs a signed-in account.
func startupProject(_ saved: RelayProject, signedIn: Bool) -> RelayProject? { saved.isScratch && !signedIn ? nil : saved }

/// What a project picker is for.
enum PickerPurpose: Sendable { case capture, assign, relocate }
enum PickerFirstRow: Sendable { case scratch, unassigned }

/// The row above the projects, or nil for none. 临时项目 needs cloud storage, and filing always goes to a real project.
func pickerFirstRow(_ purpose: PickerPurpose, cloud: CloudWritable, current: RelayProject?) -> PickerFirstRow? {
    switch purpose {
    case .assign: nil
    case .relocate: cloud == .yes ? .scratch : nil
    case .capture: cloud == .yes || (cloud == .unknown && current?.isScratch == true) ? .scratch : .unassigned
    }
}

/// What a project picker shows under its first row.
enum PickerContent: Equatable { case empty, noMatch, projects }

/// 临时项目 is never in the list, so an account with nothing else has no project yet: guidance and a reload, not "no match".
func pickerContent(_ projects: [RelayProject], matches: [RelayProject]) -> PickerContent {
    projects.allSatisfy(\.isScratch) ? .empty : matches.isEmpty ? .noMatch : .projects
}

/// The red or amber dot on the camera page's queue button: something is on its way.
func hasActiveUploads(_ items: [CaptureItem]) -> Bool {
    items.contains { !$0.restsOnPhone && ($0.state == .uploading || $0.state == .waiting) }
}

/// The status lines on a capture's detail page.
func queueDetailLines(_ item: CaptureItem, hold: UploadHold? = nil) -> [String] {
    let moving = item.archiveMove != nil && item.archiveMove?.status != .done
    if !moving && item.restsOnPhone { return [item.queueCaption, item.unassignedHint].compactMap { $0 } }
    if !moving && isHeld(item, hold) { return [item.state.whereItIs] }
    return [moving ? item.queueCaption : item.state.detail, item.state.whereItIs]
}

/// The first line of a capture's row on the queue page.
func queueTitle(_ item: CaptureItem, hold: UploadHold?) -> String {
    let moving = item.archiveMove != nil && item.archiveMove?.status != .done
    return !moving && isHeld(item, hold) ? item.state.whereItIs : item.queueCaption
}

/// Waiting for the account, not for its turn: "uploading" would be untrue. The reason is shown next to it.
func isHeld(_ item: CaptureItem, _ hold: UploadHold?) -> Bool { hold != nil && item.state == .waiting }

/// The status line in the viewer's details.
func viewerStatus(_ item: CaptureItem, hold: UploadHold?) -> String {
    if item.restsOnPhone { return item.queueCaption }
    return isHeld(item, hold) ? item.state.whereItIs : item.state.detail + " · " + item.state.whereItIs
}

/// "File to project" is offered for this capture.
func offersFiling(_ item: CaptureItem) -> Bool { item.isUnassignedWaiting && !item.moveBlocksMutation }

/// "Copy to project" is not offered for an original that already went to a project as a copy.
func offersCopy(_ item: CaptureItem) -> Bool { item.filedTo == nil }

/// The capture the queue page has open after `item` was copied or filed; `carrier` is the one that goes to the project.
/// A copy opens itself; filing follows the capture only on its own open page, and never opens a page from the list.
func queueSelection(_ selected: UUID?, after item: UUID, carrier: UUID, copied: Bool) -> UUID? {
    copied || selected == item ? carrier : selected
}

/// The queue page's six sections; `held` waits for its account and is not uploading (dev-board#2949). A capture that was filed as a copy is in none of them: its copy is.
struct QueueSections {
    var failed: [CaptureItem] = [], unassigned: [CaptureItem] = [], held: [CaptureItem] = [], active: [CaptureItem] = []
    var staged: [CaptureItem] = [], landed: [CaptureItem] = []

    static func of(_ items: [CaptureItem], hold: (CaptureItem) -> UploadHold? = { _ in nil }) -> QueueSections {
        var s = QueueSections()
        for i in items {
            if i.archiveMove?.status == .failed { s.failed.append(i) }
            else if i.moveBlocksMutation { s.active.append(i) }
            else if i.isUnassignedWaiting { s.unassigned.append(i) }
            else if i.restsOnPhone { continue }
            else if isHeld(i, hold(i)) { s.held.append(i) }
            else {
                switch i.state {
                case .failed: s.failed.append(i)
                case .waiting, .uploading: s.active.append(i)
                case .uploaded: s.staged.append(i)
                case .arrived: s.landed.append(i)
                }
            }
        }
        return s
    }
}
