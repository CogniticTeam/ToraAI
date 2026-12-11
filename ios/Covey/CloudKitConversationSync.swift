import Foundation
import CloudKit
import CryptoKit

actor CloudKitConversationSync: ConversationSyncing {
    static let shared: CloudKitConversationSync? = {
        // Set the bundle value only for builds signed for this CloudKit container.
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "CoveyCloudKitContainerIdentifier") as? String,
              identifier.hasPrefix("iCloud.") else { return nil }
        return CloudKitConversationSync(containerIdentifier: identifier)
    }()

    private let containerIdentifier: String
    private lazy var container = CKContainer(identifier: containerIdentifier)

    private init(containerIdentifier: String) {
        self.containerIdentifier = containerIdentifier
    }
    private var records: [String:[String:CKRecord]] = [:]
    private var ownersInFlight = Set<String>()
    private let defaults = UserDefaults.standard
    private var database: CKDatabase { container.privateCloudDatabase }
    private func ownerHash(_ owner: String) -> String { ChatPreferences.scope(owner) }
    private func zone(_ owner: String) -> CKRecordZone.ID { CKRecordZone.ID(zoneName: "Covey-" + ownerHash(owner), ownerName: CKCurrentUserDefaultName) }
    private func tokenKey(_ owner: String) -> String { "cloud.token." + ownerHash(owner) }
    private func readToken(_ owner: String) -> CKServerChangeToken? {
        guard let data = defaults.data(forKey: tokenKey(owner)) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }
    private func assetData(_ record: CKRecord, field: String, maximum: Int) throws -> Data {
        guard let asset = record[field] as? CKAsset, let file = asset.fileURL,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximum else { throw ChatError.storage }
        return try Data(contentsOf: file)
    }
    func synchronize(owner: String, conversations local: [Conversation], deletedIDs: [UUID], draft: SyncedDraft,
                     loadAsset: @escaping @Sendable (SyncAssetReference) async throws -> Data) async throws -> ConversationSyncResult {
        guard ownersInFlight.insert(owner).inserted else { throw CancellationError() }
        defer { ownersInFlight.remove(owner) }
        guard try await container.accountStatus() == .available else { throw ChatError.invalidResponse(L10n.text("请先在系统设置中登录 iCloud。")) }
        let markerID = CKRecord.ID(recordName: "erased-" + ownerHash(owner))
        do { if let erased = try await database.record(for: markerID)["erased"] as? NSNumber, erased.boolValue { throw ChatError.invalidResponse(L10n.text("此账号的 iCloud 数据已注销。")) } }
        catch let error as CKError where error.code == .unknownItem { }
        let zoneID = zone(owner)
        _ = try await database.save(CKRecordZone(zoneID: zoneID))
        var token = readToken(owner), remote: [UUID:Conversation] = [:], tombstones = Set(deletedIDs), drafts: [SyncedDraft] = []
        var cache = records[owner] ?? [:]
        var resetOnce = false
        while true {
            do {
                let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: ["owner","revision","updated","deleted","payload","kind","checksum"], resultsLimit: 100)
                for (_,result) in page.modificationResultsByID {
                    let record = try result.get().record
                    guard record["owner"] as? String == ownerHash(owner) else { continue }
                    cache[record.recordID.recordName] = record
                    if record.recordType == "CoveyConversation" {
                        guard let id = UUID(uuidString: record.recordID.recordName) else { continue }
                        if (record["deleted"] as? NSNumber)?.boolValue == true { tombstones.insert(id); continue }
                        let value = try JSONDecoder().decode(Conversation.self, from: assetData(record, field: "payload", maximum: 16*1024*1024))
                        guard value.owner == owner, value.id == id, value.messages.count <= 20000, value.messages.allSatisfy({ $0.role != .tool }), Set(value.messages.map(\.id)).count == value.messages.count else { throw ChatError.credentials }
                        remote[id] = value
                    } else if record.recordType == "CoveyDraft" {
                        let value = try JSONDecoder().decode(SyncedDraft.self, from: assetData(record, field: "payload", maximum: 1_000_000))
                        if value.owner == owner { drafts.append(value) }
                    }
                }
                for deletion in page.deletions {
                    if let id = UUID(uuidString: deletion.recordID.recordName) { tombstones.insert(id) }
                    cache.removeValue(forKey: deletion.recordID.recordName)
                }
                token = page.changeToken
                if !page.moreComing { break }
            } catch let error as CKError where error.code == .changeTokenExpired && !resetOnce {
                token = nil; cache = [:]; resetOnce = true
            }
        }
        records[owner] = cache
        var merged: [Conversation] = []
        let folder = FileManager.default.temporaryDirectory.appending(path: "tora-cloud-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        func payload(_ data: Data, name: String) throws -> CKAsset {
            let file = folder.appending(path: name); try data.write(to: file, options: [.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            return CKAsset(fileURL: file)
        }
        func save(_ record: CKRecord) async throws {
            let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
            guard let outcome = result.saveResults[record.recordID] else { throw ChatError.storage }
            let saved = try outcome.get(); cache[record.recordID.recordName] = saved
        }
        for id in tombstones {
            let name = id.uuidString
            let record = cache[name] ?? CKRecord(recordType: "CoveyConversation", recordID: CKRecord.ID(recordName: name, zoneID: zoneID))
            if (record["deleted"] as? NSNumber)?.boolValue == true { continue }
            record["owner"] = ownerHash(owner); record["deleted"] = NSNumber(value: true); record["payload"] = nil; record["updated"] = Date()
            try await save(record)
        }
        var outgoing = local.filter { !tombstones.contains($0.id) && !$0.messages.contains(where: { $0.status == .streaming }) }
        for index in outgoing.indices {
            if let fetched = remote[outgoing[index].id] { outgoing[index] = try ConversationSyncMerge.merge(outgoing[index], fetched) }
        }
        let knownLocal = Set(local.map(\.id))
        merged = outgoing + remote.values.filter { !knownLocal.contains($0.id) && !tombstones.contains($0.id) }
        var assets: [UUID:SyncAssetReference] = [:]
        for value in outgoing {
            for message in value.messages {
                for id in message.referencedReplyImageIDs { assets[id] = SyncAssetReference(id:id,generated:true,attachment:nil) }
                for item in message.attachments ?? [] { assets[item.id] = SyncAssetReference(id:item.id,generated:false,attachment:item) }
            }
        }
        for item in draft.attachments { assets[item.id] = SyncAssetReference(id:item.id,generated:false,attachment:item) }
        for asset in assets.values {
            try Task.checkCancellation()
            let name = "asset-" + asset.id.uuidString
            if cache[name] != nil { continue }
            let bytes: Data
            do { bytes = try await loadAsset(asset) }
            catch { // A metadata-only conversation on a new device may reference a cloud-only asset.
                do { cache[name] = try await database.record(for: CKRecord.ID(recordName:name,zoneID:zoneID)); continue }
                catch { throw ChatError.invalidResponse(L10n.text("同步附件缺失，请在原设备重试。")) }
            }
            let record = CKRecord(recordType: "CoveyAsset", recordID: CKRecord.ID(recordName:name,zoneID:zoneID))
            record["owner"] = ownerHash(owner); record["kind"] = asset.generated ? "generated" : "attachment"
            record["data"] = try payload(bytes,name:name); record["checksum"] = Data(SHA256.hash(data: bytes))
            try await save(record)
        }
        for value in outgoing {
            try Task.checkCancellation()
            let name = value.id.uuidString
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let body = try encoder.encode(value), checksum = Data(SHA256.hash(data: body))
            if let current = cache[name], current["checksum"] as? Data == checksum { continue }
            let record = cache[name] ?? CKRecord(recordType: "CoveyConversation",recordID:CKRecord.ID(recordName:name,zoneID:zoneID))
            record["owner"] = ownerHash(owner); record["deleted"] = NSNumber(value:false); record["updated"] = value.updatedAt; record["revision"] = NSNumber(value:value.revision)
            record["payload"] = try payload(body,name:name); record["checksum"] = checksum
            try await save(record)
        }
        let draftName = "draft-" + draft.id
        let draftRecord = cache[draftName] ?? CKRecord(recordType:"CoveyDraft",recordID:CKRecord.ID(recordName:draftName,zoneID:zoneID))
        draftRecord["owner"] = ownerHash(owner); draftRecord["updated"] = draft.updatedAt
        draftRecord["payload"] = try payload(JSONEncoder().encode(draft),name:draftName)
        try await save(draftRecord)
        let subscription = CKRecordZoneSubscription(zoneID:zoneID,subscriptionID:"changes-"+ownerHash(owner))
        let notification = CKSubscription.NotificationInfo(); notification.shouldSendContentAvailable = true; subscription.notificationInfo = notification
        _ = try await database.save(subscription)
        records[owner] = cache
        let encoded = try token.map { try NSKeyedArchiver.archivedData(withRootObject:$0,requiringSecureCoding:true) }
        return ConversationSyncResult(conversations:merged,deletedIDs:Array(tombstones),drafts:drafts,token:encoded)
    }
    func acknowledge(owner: String, token: Data?) async { defaults.set(token,forKey:tokenKey(owner)) }
    func fetchAsset(id: UUID, owner: String) async throws -> Data {
        let record = try await database.record(for: CKRecord.ID(recordName:"asset-"+id.uuidString,zoneID:zone(owner)))
        guard record["owner"] as? String == ownerHash(owner) else { throw ChatError.credentials }
        let data = try assetData(record,field:"data",maximum:30_000_000)
        if let checksum = record["checksum"] as? Data, checksum != Data(SHA256.hash(data:data)) { throw ChatError.storage }
        return data
    }
    func queueErasure(owner: String) async {
        let hash = ownerHash(owner)
        var pending = Set(defaults.stringArray(forKey: "cloud.pendingErasure") ?? []); pending.insert(hash)
        defaults.set(Array(pending),forKey:"cloud.pendingErasure")
        try? await erase(owner: owner)
    }
    func erase(owner: String) async throws {
        let marker = CKRecord(recordType:"CoveyOwnerState",recordID:CKRecord.ID(recordName:"erased-"+ownerHash(owner)))
        marker["erased"] = NSNumber(value:true)
        _ = try await database.modifyRecords(saving:[marker],deleting:[],savePolicy:.allKeys,atomically:true)
        do { _ = try await database.deleteRecordZone(withID:zone(owner)) } catch let error as CKError where error.code == .zoneNotFound { }
        defaults.removeObject(forKey:tokenKey(owner)); records.removeValue(forKey:owner)
        let pending = (defaults.stringArray(forKey:"cloud.pendingErasure") ?? []).filter { $0 != ownerHash(owner) }
        defaults.set(pending,forKey:"cloud.pendingErasure")
    }
}
