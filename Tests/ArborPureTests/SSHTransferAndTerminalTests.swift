import AppKit
import Foundation
import Testing
@testable import ArborPure

@Suite("SSH Cross-Location Transfer & Remote Terminal")
struct SSHTransferAndTerminalTests {
    @Test("Classifies transfer routes and HUD verbs accurately")
    func transferRouteClassification() {
        let upload = CrossLocationTransferRoute.classify(
            sourceIsLocal: true,
            destinationIsLocal: false,
            sameVolume: false
        )
        #expect(upload == .localToRemote)
        #expect(upload.isCrossLocation)
        #expect(upload.progressVerb(isCopy: true) == "Uploading")
        #expect(upload.progressVerb(isCopy: false) == "Moving to Remote")

        let download = CrossLocationTransferRoute.classify(
            sourceIsLocal: false,
            destinationIsLocal: true,
            sameVolume: false
        )
        #expect(download == .remoteToLocal)
        #expect(download.isCrossLocation)
        #expect(download.progressVerb(isCopy: true) == "Downloading")
        #expect(download.progressVerb(isCopy: false) == "Moving to Local")

        let crossRemote = CrossLocationTransferRoute.classify(
            sourceIsLocal: false,
            destinationIsLocal: false,
            sameVolume: false
        )
        #expect(crossRemote == .remoteToRemote(sameVolume: false))
        #expect(crossRemote.isCrossLocation)

        let sameRemote = CrossLocationTransferRoute.classify(
            sourceIsLocal: false,
            destinationIsLocal: false,
            sameVolume: true
        )
        #expect(sameRemote == .remoteToRemote(sameVolume: true))
        #expect(!sameRemote.isCrossLocation)

        let sameLocal = CrossLocationTransferRoute.classify(
            sourceIsLocal: true,
            destinationIsLocal: true,
            sameVolume: true
        )
        #expect(sameLocal == .sameVolume)
        #expect(!sameLocal.isCrossLocation)
        #expect(sameLocal.progressVerb(isCopy: false) == "Moving")
    }

    @Test("Cross-location drags default to Copy and move only when Command is held")
    func crossLocationDragPolicy() {
        // Same location: Move by default, Copy with Option
        #expect(!CrossLocationOperationPolicy.shouldCopyOnDrag(isCrossLocation: false, optionPressed: false, commandPressed: false))
        #expect(CrossLocationOperationPolicy.shouldCopyOnDrag(isCrossLocation: false, optionPressed: true, commandPressed: false))

        // Cross location: Copy by default, Move with Command, Copy if Option is also held
        #expect(CrossLocationOperationPolicy.shouldCopyOnDrag(isCrossLocation: true, optionPressed: false, commandPressed: false))
        #expect(!CrossLocationOperationPolicy.shouldCopyOnDrag(isCrossLocation: true, optionPressed: false, commandPressed: true))
        #expect(CrossLocationOperationPolicy.shouldCopyOnDrag(isCrossLocation: true, optionPressed: true, commandPressed: true))
    }

    @Test("Roundtrips remote ArborDragItemRecord through pasteboard and item provider")
    func dragItemRecordCodec() {
        let record = ArborDragItemRecord(
            volumeID: "ssh:volume:prod-1",
            path: "/srv/data/José's Report (2026).pdf"
        )
        let encoded = ArborDragItemRecord.encode(record)
        #expect(encoded != nil)
        #expect(encoded.flatMap(ArborDragItemRecord.decode) == record)

        let pbItem = FileDragPayload.pasteboardItem(forRemoteRecord: record)
        let pbData = pbItem.data(forType: FileDragPayload.arborItemPasteboardType)
        #expect(pbData.flatMap(ArborDragItemRecord.decode) == record)

        let provider = FileDragPayload.provider(forRemoteRecord: record, name: "José's Report (2026).pdf")
        #expect(provider.suggestedName == "José's Report (2026).pdf")
        #expect(provider.registeredTypeIdentifiers.contains(ArborDragItemRecord.typeIdentifier))
    }

    @Test("Builds safe SSH interactive arguments for OpenSSH alias and direct endpoints")
    func sshCommandBuilderArguments() {
        let aliasArgs = SSHCommandBuilder.interactiveSSHArguments(
            endpoint: .alias("build-box"),
            identityFile: nil,
            remotePath: "/srv/my app/it's here/"
        )
        #expect(aliasArgs.contains("-tt"))
        #expect(aliasArgs.contains("StrictHostKeyChecking=yes"))
        #expect(aliasArgs[aliasArgs.count - 2] == "build-box")
        #expect(aliasArgs.last == "cd -- '/srv/my app/it'\\''s here' && exec ${SHELL:-/bin/sh} -l")

        let directArgs = SSHCommandBuilder.interactiveSSHArguments(
            endpoint: .direct(host: "10.0.0.5", user: "deploy", port: 2222),
            identityFile: "/Users/me/.ssh/id_ed25519",
            remotePath: "/"
        )
        #expect(directArgs.contains("-l"))
        #expect(directArgs.contains("deploy"))
        #expect(directArgs.contains("-p"))
        #expect(directArgs.contains("2222"))
        #expect(directArgs.contains("-i"))
        #expect(directArgs.contains("/Users/me/.ssh/id_ed25519"))
        #expect(directArgs.contains("IdentitiesOnly=yes"))
        #expect(directArgs[directArgs.count - 2] == "10.0.0.5")
        #expect(directArgs.last == "cd -- '/' && exec ${SHELL:-/bin/sh} -l")

        // Default port 22 is omitted cleanly
        let defaultPortArgs = SSHCommandBuilder.interactiveSSHArguments(
            endpoint: .direct(host: "example.com", user: nil, port: 22),
            identityFile: nil,
            remotePath: ""
        )
        #expect(!defaultPortArgs.contains("-p"))
        #expect(defaultPortArgs.last == "cd -- '/' && exec ${SHELL:-/bin/sh} -l")
    }

    @Test("Formats safe remote cd command and external Terminal command line")
    func remoteCdAndExternalTerminal() {
        let cd = SSHCommandBuilder.remoteCdCommand(path: "/var/log/$HOME/`uname`/it's")
        #expect(cd == "cd -- '/var/log/$HOME/`uname`/it'\\''s'\n")

        let cmd = SSHCommandBuilder.externalTerminalCommand(
            endpoint: .alias("prod"),
            identityFile: nil,
            remotePath: "/srv/app"
        )
        #expect(cmd.hasPrefix("'/usr/bin/ssh' '-tt'"))
        #expect(cmd.contains("'prod'"))
        #expect(cmd.contains("/srv/app"))
    }
}
