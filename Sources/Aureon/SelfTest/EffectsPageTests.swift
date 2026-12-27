import Foundation

struct EffectsPageTests {
    private func on(_ kind: EffectKind) -> EffectsSettings {
        var s = EffectsSettings()
        s[kind].on = true
        return s
    }

    func albums() {
        var b = EffectsBook()
        let reverb = on(.reverb), tube = on(.tube), echo = on(.echo)
        b.record(reverb, album: "a")
        expect(b.general == reverb && b.albums.isEmpty, "an album with no setup of its own edits the general one")
        b.setOnly(true, album: "a", current: reverb, before: tube)
        expect(b.setup(for: "a") == reverb && b.setup(for: "b") == tube && b.setup(for: nil) == tube, "the rest goes back")
        b.record(echo, album: "a")
        expect(b.setup(for: "a") == echo && b.general == tube, "edits land on the album")
        b.record(reverb, album: "b")
        expect(b.general == reverb && b.setup(for: "a") == echo, "edits elsewhere leave it")
        b.setOnly(false, album: "a", current: echo, before: tube)
        expect(b.setup(for: "a") == reverb && b.slot(for: "a") == nil, "off again")

        expect(EffectsBook.albumKey(releaseID: "7", artist: "x", album: "y") == "id:7")
        expect(EffectsBook.albumKey(releaseID: nil, artist: "Ada", album: "One") == EffectsBook.albumKey(releaseID: nil, artist: "ADA", album: "one"))
        expect(EffectsBook.albumKey(releaseID: nil, artist: "Ada", album: "") == nil, "no album")
    }

    func store() {
        MainActor.assumeIsolated {
            let suite = "aureon.test.effects"
            guard let d = UserDefaults(suiteName: suite) else { expect(false, "no test defaults"); return }
            d.removePersistentDomain(forName: suite)
            defer { d.removePersistentDomain(forName: suite) }
            let a = EffectsModel(defaults: d)
            expect(a.follow(nil) == EffectsSettings() && a.follow(nil) == nil, "applied once")
            a.record(on(.tape))
            a.savePreset("Mine", on(.bass))
            a.savePreset("Mine", on(.night))
            expect(a.follow("x") == on(.tape))
            expect(a.setOnly(true, current: on(.lofi)) == on(.lofi) && a.onlyThisAlbum)
            let b = EffectsModel(defaults: d)
            expect(b.book == a.book && b.book.presets == [EffectsPreset(name: "Mine", setup: on(.night))], "round trip")
            expect(b.follow("x") == on(.lofi) && b.follow("y") == on(.tape), "each album gets its setup")
            b.deletePreset("Mine")
            expect(EffectsModel(defaults: d).book.presets.isEmpty)
        }
    }

    func builtInPresets() {
        expect(Set(EffectsPreset.builtIn.map(\.name)).count == EffectsPreset.builtIn.count, "names are unique")
        for p in EffectsPreset.builtIn {
            expect(p.setup.anyLive || !p.setup.speed.isNormal, "\(p.name) does nothing")
            for s in p.setup.items {
                for (id, v) in s.values {
                    let c = s.kind.controls.first { $0.id == id }
                    expect(c?.range.contains(v) == true, "\(p.name): \(s.kind) \(id) \(v)")
                }
            }
        }
    }

    func changes() {
        var s = EffectsSettings()
        s.adjust(.echo, "amount", 50)
        expect(s[.echo].on && s[.echo]["amount"] == 50, "a changed control switches the effect on")
        s.allOff()
        expect(!s.anyLive && s.speed.isNormal && s[.echo]["amount"] == 50, "off keeps the values")
        let order = s.items.map(\.kind)
        s.shift(order[0], by: 1)
        expect(s.items[1].kind == order[0], "down")
        s.shift(order[0], by: -1)
        expect(s.items.map(\.kind) == order, "up")
        s.shift(order[0], by: -1)
        s.drag(order[0], over: .speed)
        expect(s.items.map(\.kind) == order, "speed stays last")
    }
}

func effectsPageTests() -> [(String, TestFn)] {
    let t = EffectsPageTests()
    return [("effectsPage.albums", t.albums), ("effectsPage.store", t.store), ("effectsPage.presets", t.builtInPresets), ("effectsPage.changes", t.changes)]
}
